import Foundation

/// Tracks temporary files used by active transfers or referenced from the in-memory history.
@MainActor
final class TransferTemporaryFiles {
    struct Access {
        fileprivate let id = UUID()
        let directory: URL
    }

    private static let workspacePrefix = "ClipboardPortal-Transfer-"
    private static let residueAge: TimeInterval = 3 * 24 * 60 * 60
    private let fileManager = FileManager.default
    private let directory: URL
    private let isAppContainer: Bool
    private var workspaces: Set<URL> = []
    private var active: [UUID: URL] = [:]

    init(directory: URL = FileManager.default.temporaryDirectory, bundleIdentifier: String? = Bundle.main.bundleIdentifier) {
        self.directory = directory.standardizedFileURL
        // Broad legacy names such as *.zip and *.tmp are only ours in the app's private tmp.
        isAppContainer = bundleIdentifier.map {
            directory.standardizedFileURL.pathComponents.suffix(5) == ["Library", "Containers", $0, "Data", "tmp"]
        } ?? false
    }

    func createWorkspace() throws -> Access {
        let workspace = directory.appendingPathComponent(Self.workspacePrefix + UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: workspace, withIntermediateDirectories: false)
        workspaces.insert(workspace)
        return beginAccess(to: workspace)
    }

    func retainWorkspace(containing file: URL) -> Access? {
        guard let workspace = workspace(containing: file) else { return nil }
        return beginAccess(to: workspace)
    }

    private func beginAccess(to workspace: URL) -> Access {
        let access = Access(directory: workspace)
        active[access.id] = workspace
        return access
    }

    func endAccess(_ access: Access) -> Bool {
        active.removeValue(forKey: access.id)
        return !active.values.contains(access.directory)
    }

    func clean(retaining files: [URL], now: Date = Date()) {
        let retained = Set(active.values).union(files.compactMap { workspace(containing: $0) })
        for workspace in workspaces.subtracting(retained) {
            if remove(workspace) { workspaces.remove(workspace) }
        }

        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .creationDateKey, .contentModificationDateKey]
        let cutoff = now.addingTimeInterval(-Self.residueAge)
        do {
            let entries = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
            for entry in entries where !workspaces.contains(entry.standardizedFileURL) {
                guard let values = try? entry.resourceValues(forKeys: keys),
                      values.isSymbolicLink == false,
                      isTransferResidue(entry, values: values),
                      let lastChange = [values.creationDate, values.contentModificationDate].compactMap({ $0 }).max(),
                      lastChange <= cutoff else { continue }
                _ = remove(entry)
            }
        } catch {
            print("Could not enumerate temporary transfers: \(error)")
        }
    }

    private func workspace(containing file: URL) -> URL? {
        let prefix = directory.path + "/"
        let path = file.standardizedFileURL.path
        guard file.isFileURL, path.hasPrefix(prefix),
              let name = path.dropFirst(prefix.count).split(separator: "/").first else { return nil }
        let workspace = directory.appendingPathComponent(String(name), isDirectory: true)
        return workspaces.contains(workspace) ? workspace : nil
    }

    private func isTransferResidue(_ entry: URL, values: URLResourceValues) -> Bool {
        let name = entry.lastPathComponent
        if values.isDirectory == true {
            if hasUUIDSuffix(name, prefix: Self.workspacePrefix) { return true }
            guard isAppContainer else { return false }
            return hasUUIDSuffix(name, prefix: "ClipboardPortal-Bundle-")
                || hasUUIDSuffix(name, prefix: "ClipboardPortal-Extract-")
                || UUID(uuidString: name) != nil // Legacy file promises used a bare UUID.
        }
        return isAppContainer && values.isRegularFile == true && ["tmp", "zip"].contains(entry.pathExtension.lowercased())
    }

    private func hasUUIDSuffix(_ name: String, prefix: String) -> Bool {
        name.hasPrefix(prefix) && UUID(uuidString: String(name.dropFirst(prefix.count))) != nil
    }

    private func remove(_ url: URL) -> Bool {
        do {
            do {
                try fileManager.removeItem(at: url)
            } catch let error as CocoaError where error.code == .fileWriteNoPermission {
                // Copies and ZIP entries can inherit read-only directory permissions.
                try makeDirectoriesRemovable(at: url)
                try fileManager.removeItem(at: url)
            }
            return true
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return true
        } catch {
            print("Could not remove temporary transfer: \(error)")
            return false
        }
    }

    private func makeDirectoriesRemovable(at url: URL) throws {
        let attributes = try fileManager.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else { return }
        if let permissions = attributes[.posixPermissions] as? Int, permissions & 0o700 != 0o700 {
            try fileManager.setAttributes([.posixPermissions: permissions | 0o700], ofItemAtPath: url.path)
        }
        for child in try fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
            try makeDirectoriesRemovable(at: child)
        }
    }
}
