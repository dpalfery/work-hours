import Darwin
import Foundation
import HoursStore
@testable import SyncClient
import Testing

final class RunningServer {
    struct PythonInvocation: Sendable {
        let executableURL: URL
        let arguments: [String]
    }

    private let process: Process
    private let exited: DispatchSemaphore
    private let port: Int
    let initialDatabasePath: String
    private let replacementFile: URL

    var url: URL { URL(string: "http://127.0.0.1:\(port)")! }

    private static let repositoryRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    // Share the version probe across parallel fixtures so they do not each block a test worker.
    private static let fixturePython = Task.detached {
        RunningServer.pythonInvocation(testsDir: RunningServer.repositoryRoot, serverArguments: [])
    }

    init(token: String, tempDir: URL, name: String, redirectRequestLog: URL? = nil) async throws {
        let dbPath = tempDir.appendingPathComponent("\(name).db").path
        let tokenFile = tempDir.appendingPathComponent("\(name).token")
        let readyFile = tempDir.appendingPathComponent("\(name).port")
        let replacementFile = tempDir.appendingPathComponent("\(name).replacement")
        let stagingFile = readyFile.deletingPathExtension().appendingPathExtension("tmp")
        for file in [readyFile, stagingFile, replacementFile] {
            do {
                try FileManager.default.removeItem(at: file)
            } catch CocoaError.fileNoSuchFile {
                // The first launch has no stale files.
            }
        }
        try Data(token.utf8).write(to: tokenFile)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenFile.path)

        let python = await Self.fixturePython.value
        let process = Process()
        let exited = Self.observeExit(of: process)
        process.currentDirectoryURL = Self.repositoryRoot
        let arguments = ["-c", Self.serverScript, dbPath, tokenFile.path, readyFile.path,
                         replacementFile.path, redirectRequestLog?.path ?? ""]
        process.executableURL = python.executableURL
        process.arguments = python.arguments + arguments
        process.standardOutput = FileHandle.nullDevice
        try process.run()

        do {
            self.port = try await Self.waitForPort(of: process, in: readyFile)
        } catch {
            Self.stop(process, exited: exited)
            throw error
        }
        self.process = process
        self.exited = exited
        self.initialDatabasePath = dbPath
        self.replacementFile = replacementFile
    }

    /// Request a fresh store before the next connection at the same address.
    func replaceDatabase(at path: URL) throws {
        try path.path.write(to: replacementFile, atomically: true, encoding: .utf8)
    }

    // Let the OS bind a unique port before publishing it. Checking for an
    // available port in Swift and then releasing it would race other tests.
    private static let serverScript = """
        import signal
        import sys
        from http.server import BaseHTTPRequestHandler, HTTPServer
        from pathlib import Path

        from server.hours_server import HoursHandler, Store, make_server, resolve_token

        class RedirectHandler(BaseHTTPRequestHandler):
            def log_message(self, format, *args):
                pass

            def do_GET(self):
                with open(redirect_log, "a", encoding="utf-8") as requests:
                    print(self.path, file=requests)
                if self.path == "/v1/health":
                    self.send_response(200)
                    self.end_headers()
                    self.wfile.write(b'{"ok":true}')
                else:
                    self.send_response(302)
                    self.send_header("Location", f"http://localhost:{self.server.server_port}/v1/health")
                    self.end_headers()

        def stop(signum, frame):
            raise KeyboardInterrupt

        class ReplacementAwareHandler(HoursHandler):
            def _dispatch(self, method):
                if self.server.replacement_error is not None:
                    self._respond(500, {"error": self.server.replacement_error}, self.path)
                    return
                super()._dispatch(method)

        def check_for_replacement(request, client_address):
            # The test publishes this file between syncs, when no client is using the store.
            if replacement.exists():
                try:
                    path = replacement.read_text(encoding="utf-8")
                    replacement.unlink(missing_ok=True)
                    fresh_store = Store(path)
                    try:
                        server.store.close()
                    except Exception:
                        fresh_store.close()
                        raise
                    server.store = fresh_store
                    server.replacement_error = None
                except Exception as error:
                    server.replacement_error = f"Test database replacement failed: {error}"
            return True

        db_path, token_file, ready_file, replacement_file, redirect_log = sys.argv[1:]
        host = "127.0.0.1"
        if redirect_log:
            server = HTTPServer((host, 0), RedirectHandler)
        else:
            server = make_server(host, 0, db_path, resolve_token(token_file=token_file), log_stream=sys.stdout)
            replacement = Path(replacement_file)
            server.RequestHandlerClass = ReplacementAwareHandler
            server.replacement_error = None
            server.verify_request = check_for_replacement
        signal.signal(signal.SIGTERM, stop)
        with server:
            ready = Path(ready_file)
            staging = ready.with_suffix(".tmp")
            staging.write_text(str(server.server_port), encoding="utf-8")
            staging.replace(ready)
            try:
                server.serve_forever()
            except KeyboardInterrupt:
                pass
        """

    static func pythonInvocation(testsDir: URL, serverArguments: [String],
                                 probeTimeout: DispatchTimeInterval = .seconds(5)) -> PythonInvocation {
        let venvPython = testsDir.appendingPathComponent(".venv/bin/python")
        if FileManager.default.isExecutableFile(atPath: venvPython.path),
           let pinnedVersion = pinnedPythonVersion(in: testsDir),
           pythonVersion(at: venvPython, timeout: probeTimeout) == pinnedVersion {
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

    private static func pythonVersion(at executable: URL, timeout: DispatchTimeInterval) -> String? {
        let process = Process()
        let exited = observeExit(of: process)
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
        guard exited.wait(timeout: .now() + timeout) == .success else {
            stop(process, exited: exited)
            return nil
        }
        guard process.terminationStatus == 0 else { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let text = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("Python ") else { return nil }
        return String(text.dropFirst("Python ".count))
    }

    static func waitForPort(of process: Process, in readyFile: URL,
                            timeout: Duration = .seconds(30)) async throws -> Int {
        // Allow for runner load or a first `uv run` building the venv on a cold checkout.
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while true {
            try Task.checkCancellation()
            if !process.isRunning {
                throw NSError(domain: "test", code: Int(process.terminationStatus),
                              userInfo: [NSLocalizedDescriptionKey: "\(readyFile.lastPathComponent) server exited before binding"])
            }
            if let text = try? String(contentsOf: readyFile, encoding: .utf8), let port = Int(text) {
                return port
            }
            // A suspended test may resume after the deadline with a port already published.
            guard clock.now < deadline else {
                throw NSError(domain: "test", code: 4,
                              userInfo: [NSLocalizedDescriptionKey: "\(readyFile.lastPathComponent) server did not publish a port within \(timeout)"])
            }
            try await Task.sleep(until: min(clock.now + .milliseconds(20), deadline), clock: clock)
        }
    }

    // Foundation's waitUntilExit spins a thread's run loop and can get stuck
    // when several Swift Testing tasks reap their subprocesses concurrently.
    private static func observeExit(of process: Process) -> DispatchSemaphore {
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        return exited
    }

    @discardableResult
    private static func stop(_ process: Process, exited: DispatchSemaphore) -> Bool {
        guard process.isRunning else { return true }
        process.terminate()
        guard exited.wait(timeout: .now() + .seconds(2)) == .timedOut, process.isRunning else { return true }
        kill(process.processIdentifier, SIGKILL)
        return exited.wait(timeout: .now() + .seconds(2)) == .success || !process.isRunning
    }

    func stop() {
        if !Self.stop(process, exited: exited) {
            Issue.record("Sync test subprocess \(process.processIdentifier) did not exit after SIGKILL")
        }
    }

    deinit {
        stop()
    }
}

/// Captures outgoing bytes before URLSession takes ownership of the body.
final class RecordingTransport: @unchecked Sendable {
    private let lock = NSLock()
    private var bodies: [Data] = []

    func client(store: HoursStore, server: URL, token: String) -> SyncClient {
        SyncClient(store: store, server: server, token: token) { request, delegate in
            if let body = request.httpBody { self.record(body) }
            return try await URLSession.shared.data(for: request, delegate: delegate)
        }
    }

    private func record(_ body: Data) {
        lock.lock(); bodies.append(body); lock.unlock()
    }

    var recordedBodies: [Data] {
        lock.lock(); defer { lock.unlock() }; return bodies
    }

    func clear() {
        lock.lock(); bodies.removeAll(); lock.unlock()
    }
}
