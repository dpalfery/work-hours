import Darwin
import Foundation

func freeLocalPort() throws -> Int {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw NSError(domain: "test", code: 1) }
    defer { close(fd) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = 0
    address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    let bound = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sock in
            bind(fd, sock, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    guard bound == 0 else { throw NSError(domain: "test", code: 2) }
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let named = withUnsafeMutablePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sock in
            getsockname(fd, sock, &length)
        }
    }
    guard named == 0 else { throw NSError(domain: "test", code: 3) }
    return Int(UInt16(bigEndian: address.sin_port))
}

final class RunningServer {
    struct PythonInvocation {
        let executableURL: URL
        let arguments: [String]
    }

    let process: Process
    let port: Int
    let dbPath: String
    let tokenPath: String
    let token: String

    var url: URL { URL(string: "http://127.0.0.1:\(port)")! }

    init(port: Int, token: String, tempDir: URL, name: String) throws {
        self.port = port
        self.token = token
        let dbPath = tempDir.appendingPathComponent("\(name).db").path
        let tokenPath = tempDir.appendingPathComponent("\(name).token").path
        self.dbPath = dbPath
        self.tokenPath = tokenPath
        try Data(token.utf8).write(to: URL(fileURLWithPath: tokenPath))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenPath)

        let testsDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let serverPath = testsDir.appendingPathComponent("server/hours_server.py").path
        let process = Process()
        // Run the server under the uv-managed Python (pinned in
        // .python-version), not the macOS Command Line Tools Python 3.9.6,
        // which is end of life. Prefer a synced environment that matches the
        // pin so every test does not pay uv's launch cost; otherwise let uv
        // re-sync the environment.
        process.currentDirectoryURL = testsDir
        let serverArguments = [serverPath, "--db", dbPath,
                               "--host", "127.0.0.1", "--port", String(port),
                               "--token-file", tokenPath]
        let python = Self.pythonInvocation(testsDir: testsDir, serverArguments: serverArguments)
        process.executableURL = python.executableURL
        process.arguments = python.arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        self.process = process
    }

    static func pythonInvocation(testsDir: URL, serverArguments: [String]) -> PythonInvocation {
        let venvPython = testsDir.appendingPathComponent(".venv/bin/python")
        if FileManager.default.isExecutableFile(atPath: venvPython.path),
           let pinnedVersion = pinnedPythonVersion(in: testsDir),
           pythonVersion(at: venvPython) == pinnedVersion {
            return PythonInvocation(executableURL: venvPython, arguments: serverArguments)
        }
        return PythonInvocation(executableURL: URL(fileURLWithPath: "/usr/bin/env"),
                                arguments: ["uv", "run", "python"] + serverArguments)
    }

    private static func pinnedPythonVersion(in testsDir: URL) -> String? {
        let url = testsDir.appendingPathComponent(".python-version")
        guard let contents = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let version = contents.trimmingCharacters(in: .whitespacesAndNewlines)
        return version.isEmpty ? nil : version
    }

    private static func pythonVersion(at executable: URL) -> String? {
        let process = Process()
        let output = Pipe()
        process.executableURL = executable
        process.arguments = ["--version"]
        process.standardOutput = output
        process.standardError = output
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        let text = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("Python ") else { return nil }
        return String(text.dropFirst("Python ".count))
    }

    func waitUntilReady() async throws {
        let request = URLRequest(url: url.appendingPathComponent("v1/health"), timeoutInterval: 1)
        // 15 seconds: the first `uv run` on a cold checkout may build the venv.
        for _ in 0..<750 {
            if !process.isRunning, process.terminationStatus != 0 {
                throw NSError(domain: "test", code: Int(process.terminationStatus),
                              userInfo: [NSLocalizedDescriptionKey: "server exited early"])
            }
            if let (data, response) = try? await URLSession.shared.data(for: request),
               let http = response as? HTTPURLResponse, http.statusCode == 200,
               String(decoding: data, as: UTF8.self).contains("true") {
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw NSError(domain: "test", code: 4, userInfo: [NSLocalizedDescriptionKey: "server not ready"])
    }

    func stop() {
        guard process.isRunning else { return }
        process.terminate()
        process.waitUntilExit()
    }

    deinit {
        stop()
    }
}

final class RecordingState: @unchecked Sendable {
    static let shared = RecordingState()
    private let lock = NSLock()
    private var bodies: [Data] = []

    func record(_ body: Data) {
        lock.lock(); bodies.append(body); lock.unlock()
    }

    var recordedBodies: [Data] {
        lock.lock(); defer { lock.unlock() }; return bodies
    }

    func clear() {
        lock.lock(); bodies.removeAll(); lock.unlock()
    }
}

private final class RecordingProtocolBox: @unchecked Sendable {
    weak var value: RecordingURLProtocol?
}

/// Records request bodies, then forwards the request to the real local service.
final class RecordingURLProtocol: URLProtocol, @unchecked Sendable {
    private let loadQueue = DispatchQueue(label: "work-hours.recording-url-protocol")
    private let stateLock = NSLock()
    private var stopped = false
    private var forwardTask: URLSessionDataTask?
    /// Test seam invoked once the forwarded request has started.
    var onForwardStarted: (@Sendable () -> Void)?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let request = request
        loadQueue.async { [self] in
            let body = RequestBody.read(request)
            guard !isStopped else { return }
            RecordingState.shared.record(body)
            var forward = request
            forward.httpBody = body
            let box = RecordingProtocolBox()
            box.value = self
            let task = URLSession.shared.dataTask(with: forward) { data, response, error in
                guard let self = box.value else { return }
                self.deliver(data: data, response: response, error: error)
            }
            stateLock.lock()
            let shouldStart = !stopped
            if shouldStart { forwardTask = task }
            stateLock.unlock()
            if shouldStart {
                task.resume()
                onForwardStarted?()
            }
        }
    }

    private func deliver(data: Data?, response: URLResponse?, error: Error?) {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !stopped, let client else { return }
        if let error {
            client.urlProtocol(self, didFailWithError: error)
            return
        }
        guard let response else {
            client.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if let data { client.urlProtocol(self, didLoad: data) }
        client.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        stateLock.lock()
        stopped = true
        let task = forwardTask
        forwardTask = nil
        stateLock.unlock()
        task?.cancel()
    }

    private var isStopped: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return stopped
    }
}

func recordingSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [RecordingURLProtocol.self]
    return URLSession(configuration: configuration)
}
