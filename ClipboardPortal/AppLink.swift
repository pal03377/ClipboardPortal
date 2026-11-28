import Foundation

/// Operational diagnostics only: no clipboard contents, recipient IDs or keys.
enum TransferDiagnostics {
    private static let lock = NSLock()

    static var logURL: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/ClipboardPortal/transfers.log")
    }

    static func record(_ event: String) {
        lock.lock()
        defer { lock.unlock() }
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(event)\n"
        print(line, terminator: "")
        do {
            let url = logURL
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(line.utf8))
        } catch {
            print("Could not write transfer diagnostics: \(error.localizedDescription)")
        }
    }
}

enum AppLinkError: LocalizedError {
    case invalid(String)

    var errorDescription: String? {
        switch self { case .invalid(let message): return message }
    }
}

enum AppLinkAction: Equatable {
    case pasteText(String)
    case pasteFile(URL, isCollection: Bool)
    case recover(String)

    init(url: URL) throws {
        guard url.scheme?.lowercased() == "clipboardportal",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw AppLinkError.invalid("Invalid Clipboard Portal link.")
        }
        let items = components.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        switch url.host?.lowercased() {
        case "paste":
            guard let content = value("content") else {
                throw AppLinkError.invalid("Clipboard Portal link is missing content.")
            }
            switch value("type") ?? "text" {
            case "text": self = .pasteText(content)
            case "file", "fileCollection":
                let fileURL = content.hasPrefix("/") ? URL(fileURLWithPath: content) : URL(string: content)
                guard let fileURL, fileURL.isFileURL,
                      fileURL.host == nil || fileURL.host == "" || fileURL.host == "localhost" else {
                    throw AppLinkError.invalid("The link must contain a local file URL or an absolute file path.")
                }
                self = .pasteFile(fileURL, isCollection: value("type") == "fileCollection")
            default: throw AppLinkError.invalid("Unsupported content type in Clipboard Portal link.")
            }
        case "recover": self = .recover(value("regex") ?? "")
        default: throw AppLinkError.invalid("Unknown Clipboard Portal link action.")
        }
    }
}

/// Shared by launch and URL handling, so neither depends on window creation.
@MainActor
final class AppStartup {
    private let load: () async -> Void
    private var task: Task<Void, Never>?

    init(load: @escaping () async -> Void) { self.load = load }

    func waitUntilReady() async {
        if task == nil { task = Task { await load() } }
        await task?.value
    }
}
