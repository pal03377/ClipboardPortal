import Foundation

// Run: swiftc ClipboardPortal/TransferTemporaryFiles.swift ClipboardPortal/MoveFileToDownloads.swift tests/TransferFileTests.swift -o /tmp/clipboardportal-transfer-tests && /tmp/clipboardportal-transfer-tests
@main
struct TransferFileTests {
    @MainActor
    static func main() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let bundleIdentifier = "local.clipboardportal.tests"
        let temporaryDirectory = root.appendingPathComponent("Library/Containers/\(bundleIdentifier)/Data/tmp", isDirectory: true)
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        try fileManager.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }
        try fileManager.createDirectory(at: downloads, withIntermediateDirectories: false)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let cutoff = now.addingTimeInterval(-3 * 24 * 60 * 60)
        let payload = Data("fixture".utf8)
        func write(_ name: String, modified: Date, created: Date? = nil) throws -> URL {
            let url = temporaryDirectory.appendingPathComponent(name)
            try payload.write(to: url)
            // On macOS, setting an older modification date also lowers the creation date.
            try fileManager.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
            try fileManager.setAttributes([.creationDate: created ?? modified], ofItemAtPath: url.path)
            return url
        }
        func exists(_ url: URL) -> Bool {
            fileManager.fileExists(atPath: url.path)
        }

        let oldDownload = try write("CFNetworkDownload_old.tmp", modified: cutoff)
        let oldOtherTemporaryFile = try write("another.tmp", modified: cutoff)
        let oldArchive = try write("Bilder-2.zip", modified: cutoff)
        let recent = try write("recent.tmp", modified: cutoff.addingTimeInterval(1))
        let newlyCreated = try write("newly-created.zip", modified: cutoff, created: now)
        let unrelated = try write("document.pdf", modified: cutoff)
        let link = temporaryDirectory.appendingPathComponent("linked.tmp")
        try fileManager.createSymbolicLink(at: link, withDestinationURL: unrelated)
        let beforeRestart = TransferTemporaryFiles(directory: temporaryDirectory, bundleIdentifier: bundleIdentifier)
        let abandoned = try beforeRestart.createWorkspace()
        try fileManager.setAttributes([.creationDate: cutoff, .modificationDate: cutoff], ofItemAtPath: abandoned.directory.path)

        // Simulate a fresh process that has no record of the abandoned workspace.
        let cleanup = TransferTemporaryFiles(directory: temporaryDirectory, bundleIdentifier: bundleIdentifier)
        cleanup.clean(retaining: [], now: now)
        assert(!exists(oldDownload) && !exists(oldOtherTemporaryFile) && !exists(oldArchive))
        assert(!exists(abandoned.directory))
        assert(exists(recent) && exists(newlyCreated) && exists(link) && exists(unrelated))

        let outsideContainer = TransferTemporaryFiles(directory: temporaryDirectory, bundleIdentifier: "other.app")
        outsideContainer.clean(retaining: [], now: now.addingTimeInterval(2))
        assert(exists(recent))

        let workspace = try cleanup.createWorkspace()
        let readOnlyDirectory = workspace.directory.appendingPathComponent("read-only", isDirectory: true)
        try fileManager.createDirectory(at: readOnlyDirectory, withIntermediateDirectories: false)
        let archive = readOnlyDirectory.appendingPathComponent("folder.zip")
        try payload.write(to: archive)
        let untouchedDirectory = root.appendingPathComponent("outside-link-target", isDirectory: true)
        try fileManager.createDirectory(at: untouchedDirectory, withIntermediateDirectories: false)
        try fileManager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: untouchedDirectory.path)
        try fileManager.createSymbolicLink(at: readOnlyDirectory.appendingPathComponent("link"), withDestinationURL: untouchedDirectory)
        try fileManager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnlyDirectory.path)
        try fileManager.setAttributes([.creationDate: cutoff, .modificationDate: cutoff], ofItemAtPath: workspace.directory.path)
        cleanup.clean(retaining: [], now: now)
        assert(exists(archive), "An active workspace is protected even when old")

        guard let resend = cleanup.retainWorkspace(containing: archive) else { fatalError("Missing workspace") }
        let stillInUse = !cleanup.endAccess(workspace)
        assert(stillInUse)
        cleanup.clean(retaining: [], now: now)
        assert(exists(archive), "Another transfer is still using this workspace")
        let released = cleanup.endAccess(resend)
        assert(released)
        cleanup.clean(retaining: [archive], now: now)
        assert(exists(archive), "The sent history still references the archive")
        cleanup.clean(retaining: [], now: now)
        assert(!exists(workspace.directory), "Clearing the history deletes its released workspace immediately")
        let untouchedAttributes = try fileManager.attributesOfItem(atPath: untouchedDirectory.path)
        assert(untouchedAttributes[.posixPermissions] as? Int == 0o555)

        let input = try cleanup.createWorkspace()
        let source = input.directory.appendingPathComponent("received-file")
        try payload.write(to: source)
        let original = downloads.appendingPathComponent("file")
        let originalContents = Data("original".utf8)
        try originalContents.write(to: original)
        let moved = try moveFileToDownloadsFolder(fileURL: source, preferredFilename: "file", downloadsDirectory: downloads)
        assert(moved.lastPathComponent == "file-2")
        let publishedContents = try Data(contentsOf: moved)
        let untouchedContents = try Data(contentsOf: original)
        assert(publishedContents == payload && untouchedContents == originalContents)

        try payload.write(to: source)
        do {
            let missing = root.appendingPathComponent("Missing", isDirectory: true)
            _ = try moveFileToDownloadsFolder(fileURL: source, preferredFilename: "file", downloadsDirectory: missing)
            fatalError("A failed move must throw")
        } catch {
            assert(exists(source))
        }
        do {
            _ = try moveFileToDownloadsFolder(fileURL: source, preferredFilename: "../outside", downloadsDirectory: downloads)
            fatalError("A received filename must be a single path component")
        } catch let error as CocoaError {
            assert(error.code == .fileWriteInvalidFileName)
        }
        let finished = cleanup.endAccess(input)
        assert(finished)
        cleanup.clean(retaining: [], now: now.addingTimeInterval(2))
        assert(!exists(input.directory) && !exists(recent) && exists(moved))
        print("Transfer cleanup and Downloads tests passed")
    }
}
