import Foundation

/// Moves a prepared file into Downloads without overwriting an existing item.
func moveFileToDownloadsFolder(fileURL: URL, preferredFilename: String, downloadsDirectory: URL = .downloadsDirectory) throws -> URL {
    guard !preferredFilename.isEmpty, preferredFilename != ".", preferredFilename != "..",
          !preferredFilename.contains("/"), !preferredFilename.contains("\0") else {
        throw CocoaError(.fileWriteInvalidFileName)
    }

    let fileManager = FileManager.default
    let destination = downloadsDirectory.appendingPathComponent(preferredFilename)
    let base = destination.deletingPathExtension().lastPathComponent
    let ext = destination.pathExtension
    var candidate = destination
    var suffix = 2
    while true {
        do {
            try fileManager.moveItem(at: fileURL, to: candidate)
            return candidate
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            // Handle collisions at move time, including files created by other processes.
            let filename = ext.isEmpty ? "\(base)-\(suffix)" : "\(base)-\(suffix).\(ext)"
            candidate = downloadsDirectory.appendingPathComponent(filename)
            suffix += 1
        }
    }
}

/// Timestamps travel in encrypted metadata because ZIP timestamps have limited precision.
/// Walk real entries rather than resolving received paths, and never follow symbolic links.
enum TransferModificationDates {
    static func capture(at url: URL, rootName: String? = nil) throws -> [String: Date] {
        var dates: [String: Date] = [:]
        try visit(at: url, relativePath: rootName ?? url.lastPathComponent) { item, path in
            dates[path] = try item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }
        return dates
    }

    static func restore(_ dates: [String: Date], at url: URL, rootName: String) throws {
        guard !dates.isEmpty else { return } // Transfers from older clients have no timestamps.
        try visit(at: url, relativePath: rootName) { item, path in
            if let date = dates[path] {
                try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: item.path)
            }
        }
    }

    private static func visit(at url: URL, relativePath: String, action: (URL, String) throws -> Void) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType != .typeSymbolicLink else { return }
        if attributes[.type] as? FileAttributeType == .typeDirectory {
            let children = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
            for child in children {
                try visit(at: child, relativePath: relativePath + "/" + child.lastPathComponent, action: action)
            }
        }
        // Children first, so directory timestamps are restored last.
        try action(url, relativePath)
    }
}
