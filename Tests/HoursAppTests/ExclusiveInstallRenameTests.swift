import Darwin
import Foundation
import Testing
@testable import hoursctl

final class ExclusiveInstallRenameTests {
    private let appName = "Work Hours.app"

    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ExclusiveInstallRename-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeStagedBundle(in root: URL) throws -> (staging: URL, source: URL, destination: URL) {
        let staging = root.appendingPathComponent(".stage-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: staging.path)
        let source = staging.appendingPathComponent(appName, isDirectory: true)
        let executableFolder = source.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: executableFolder, withIntermediateDirectories: true)
        try Data([0x00, 0x01, 0x7f, 0xff]).write(to: executableFolder.appendingPathComponent("WorkHoursApp"))
        let destination = root.appendingPathComponent(appName, isDirectory: true)
        return (staging, source, destination)
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    private func entryExists(_ url: URL) -> Bool {
        var info = stat()
        return url.path.withCString { lstat($0, &info) } == 0
    }

    @Test func publishesBundleWhenAbsent() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let staged = try makeStagedBundle(in: root)
        let marker = Data([0x00, 0x01, 0x7f, 0xff])
        let markerURL = staged.source.appendingPathComponent("Contents/MacOS/WorkHoursApp")
        try marker.write(to: markerURL)

        let code = ExclusiveInstallRename.run([staged.source.path, staged.destination.path])

        #expect(code == 0)
        #expect(!exists(staged.source))
        #expect(exists(staged.destination))
        let published = staged.destination.appendingPathComponent("Contents/MacOS/WorkHoursApp")
        #expect(try Data(contentsOf: published) == marker)
        #expect(!exists(staged.destination.appendingPathComponent(appName)))
        #expect(exists(staged.staging))
    }

    @Test func refusesNonDirectorySourceLeaf() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let staged = try makeStagedBundle(in: root)
        let leaf = staged.source
        let destination = staged.destination

        try FileManager.default.removeItem(at: leaf)
        try Data("not a bundle".utf8).write(to: leaf)
        #expect(ExclusiveInstallRename.run([leaf.path, destination.path]) == 2)
        #expect(exists(leaf))
        #expect(!exists(destination))

        try FileManager.default.removeItem(at: leaf)
        try FileManager.default.createSymbolicLink(
            at: leaf, withDestinationURL: root.appendingPathComponent("elsewhere.app"))
        #expect(ExclusiveInstallRename.run([leaf.path, destination.path]) == 2)
        #expect(entryExists(leaf))
        #expect(!exists(destination))
    }

    @Test func refusesExistingBundleAndDanglingSymlink() throws {
        let root = try makeTemporaryDirectory()
        let linkRoot = try makeTemporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: linkRoot)
        }

        let existing = root.appendingPathComponent(appName, isDirectory: true)
        let existingMarker = existing.appendingPathComponent("Contents/existing.txt")
        try FileManager.default.createDirectory(at: existingMarker.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let marker = Data("byte-for-byte existing bundle".utf8)
        try marker.write(to: existingMarker)
        let staged = try makeStagedBundle(in: root)
        let sourceMarkerURL = staged.source.appendingPathComponent("Contents/MacOS/WorkHoursApp")
        let sourceMarker = Data([0x10, 0x20, 0x30, 0x40])
        try sourceMarker.write(to: sourceMarkerURL)

        #expect(ExclusiveInstallRename.run([staged.source.path, staged.destination.path]) == 3)
        #expect(exists(staged.source))
        #expect(try Data(contentsOf: sourceMarkerURL) == sourceMarker)
        #expect(try Data(contentsOf: existingMarker) == marker)
        #expect(!exists(existing.appendingPathComponent(appName)))
        #expect(!exists(existing.appendingPathComponent("Contents/MacOS/WorkHoursApp")))

        let linkDestination = linkRoot.appendingPathComponent(appName)
        let linkTarget = linkRoot.appendingPathComponent("missing-target")
        try FileManager.default.createSymbolicLink(at: linkDestination, withDestinationURL: linkTarget)
        let stagedForLink = try makeStagedBundle(in: linkRoot)
        let stagedLinkSourceMarker = stagedForLink.source.appendingPathComponent("Contents/MacOS/WorkHoursApp")
        try sourceMarker.write(to: stagedLinkSourceMarker)

        #expect(ExclusiveInstallRename.run([stagedForLink.source.path, stagedForLink.destination.path]) == 3)
        #expect(exists(stagedForLink.source))
        #expect(try Data(contentsOf: stagedLinkSourceMarker) == sourceMarker)
        #expect(entryExists(linkDestination))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: linkDestination.path) == linkTarget.path)
        #expect(!entryExists(linkTarget))
        #expect(!exists(stagedForLink.destination.appendingPathComponent(appName)))
    }

    @Test func rejectsInvalidOperandsAndMissingSource() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let staged = try makeStagedBundle(in: root)

        #expect(ExclusiveInstallRename.run([]) == 2)
        #expect(ExclusiveInstallRename.run([staged.source.path]) == 2)
        #expect(ExclusiveInstallRename.run([staged.source.path, staged.destination.path, "extra"]) == 2)
        #expect(ExclusiveInstallRename.run(["relative/Work Hours.app", staged.destination.path]) == 2)
        #expect(ExclusiveInstallRename.run([staged.source.path, "Work Hours.app"]) == 2)

        let otherSource = staged.staging.appendingPathComponent("Other.app", isDirectory: true)
        try FileManager.default.createDirectory(at: otherSource, withIntermediateDirectories: true)
        #expect(ExclusiveInstallRename.run([otherSource.path, staged.destination.path]) == 2)
        #expect(ExclusiveInstallRename.run([staged.source.path,
                                           root.appendingPathComponent("Other.app").path]) == 2)

        let nestedFolder = staged.staging.appendingPathComponent("nested", isDirectory: true)
        let nestedSource = nestedFolder.appendingPathComponent(appName, isDirectory: true)
        try FileManager.default.createDirectory(at: nestedSource, withIntermediateDirectories: true)
        #expect(ExclusiveInstallRename.run([nestedSource.path, staged.destination.path]) == 2)

        let otherRoot = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: otherRoot) }
        let otherRootStaging = otherRoot.appendingPathComponent(".stage-other", isDirectory: true)
        try FileManager.default.createDirectory(at: otherRootStaging, withIntermediateDirectories: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: otherRootStaging.path)
        let elsewhereSource = otherRootStaging.appendingPathComponent(appName, isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhereSource, withIntermediateDirectories: true)
        #expect(ExclusiveInstallRename.run([elsewhereSource.path, staged.destination.path]) == 2)

        let publicStaging = root.appendingPathComponent(".public-stage", isDirectory: true)
        try FileManager.default.createDirectory(at: publicStaging, withIntermediateDirectories: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: publicStaging.path)
        let publicSource = publicStaging.appendingPathComponent(appName, isDirectory: true)
        try FileManager.default.createDirectory(at: publicSource, withIntermediateDirectories: true)
        #expect(ExclusiveInstallRename.run([publicSource.path, staged.destination.path]) == 2)

        let emptyStaging = root.appendingPathComponent(".empty-stage", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyStaging, withIntermediateDirectories: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: emptyStaging.path)
        let missingSource = emptyStaging.appendingPathComponent(appName)
        #expect(ExclusiveInstallRename.run([missingSource.path, staged.destination.path]) == 1)
        let missingStagingSource = root.appendingPathComponent(".absent-stage-\(UUID().uuidString)")
            .appendingPathComponent(appName)
        #expect(ExclusiveInstallRename.run([missingStagingSource.path, staged.destination.path]) == 1)
        #expect(!exists(staged.destination))
        #expect(!entryExists(missingSource))
    }
}
