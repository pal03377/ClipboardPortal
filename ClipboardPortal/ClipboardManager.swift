import Foundation
import AppKit

import ZIPFoundation

enum ClipboardManagerError {
    case encryptedMetadataEncoding
    case contentsFromStranger
    case invalidReceivedContent
    case archiveCreationFailed
    case archiveExtractionFailed
}

enum MediaCommand: String, Codable, CaseIterable, Equatable, Hashable, CustomStringConvertible {
    case volumeDown = "volumeDown"
    case previousTrack = "previousTrack"
    case playPause = "playPause"
    case nextTrack = "nextTrack"
    case volumeUp = "volumeUp"

    var description: String {
        switch self {
        case .volumeDown: return "Volume Down"
        case .previousTrack: return "Previous Track"
        case .playPause: return "Play/Pause"
        case .nextTrack: return "Next Track"
        case .volumeUp: return "Volume Up"
        }
    }

    var systemImageName: String {
        switch self {
        case .volumeDown: return "speaker.minus.fill"
        case .previousTrack: return "backward.end.fill"
        case .playPause: return "playpause.fill"
        case .nextTrack: return "forward.end.fill"
        case .volumeUp: return "speaker.plus.fill"
        }
    }

    private var mediaKeyCode: Int {
        switch self {
        case .volumeDown: return 1
        case .previousTrack: return 20
        case .playPause: return 16
        case .nextTrack: return 19
        case .volumeUp: return 0
        }
    }

    func sendToOperatingSystem() -> Bool {
        guard CGPreflightPostEventAccess() || CGRequestPostEventAccess() else { return false }
        postMediaKey(isKeyDown: true)
        postMediaKey(isKeyDown: false)
        return true
    }

    private func postMediaKey(isKeyDown: Bool) {
        let keyState = isKeyDown ? 0xA : 0xB
        let data1 = (mediaKeyCode << 16) | (keyState << 8)
        guard let event = NSEvent.otherEvent(
            with: .systemDefined,
            location: .zero,
            modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(isKeyDown ? 0xA00 : 0xB00)),
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            subtype: 8,
            data1: data1,
            data2: -1
        ) else { return }
        event.cgEvent?.post(tap: .cghidEventTap)
    }
}
extension ClipboardManagerError: LocalizedError { // Nice error messages
    public var errorDescription: String? {
        switch self {
        case .encryptedMetadataEncoding: "Clipboard metadata broken. Update the app."
        case .contentsFromStranger: "Received clipboard contents from a stranger. Add them as a friend first."
        case .invalidReceivedContent: "The received clipboard contents are incomplete or invalid."
        case .archiveCreationFailed: "Could not package files for sending."
        case .archiveExtractionFailed: "Could not unpack the received files."
        }
    }
}

// Clipboard content for sending and receiving
enum ClipboardContent: Equatable, Hashable, CustomStringConvertible {
    case text(String)
    case file(URL)
    case fileCollection(URL, [String], modificationDates: [String: Date] = [:]) // ZIP used for transferring multiple files/folders
    case confetti // For showing confetti in the Confetti Magic app
    case mediaCommand(MediaCommand)

    var fileURL: URL? {
        switch self {
        case .file(let url), .fileCollection(let url, _, _): url
        default: nil
        }
    }
    
    // String representation of content for UI. Use pattern matching for getting the text or URL.
    var description: String {
        switch self {
        case .text(let text): return text
        case .file(let url):  return url.lastPathComponent // Filename e.g. "myfile.txt"
        case .fileCollection(let url, let names, _):
            if names.isEmpty { return url.lastPathComponent }
            return names.joined(separator: ", ")
        case .confetti:       return "🎉"
        case .mediaCommand(let command): return command.description
        }
    }
    
    // Data representation for sending to the server
    var data: Data? {
        switch self {
        case .text(let text):             return text.data(using: .utf8)
        case .file(let url):              return try? Data(contentsOf: url)
        case .fileCollection(let url, _, _): return try? Data(contentsOf: url)
        case .confetti:                   return Data()
        case .mediaCommand:               return Data()
        }
    }
    
    // String representation of the content type for notifications
    var typeDescription: String {
        switch self {
        case .text: "text"
        case .file: "file"
        case .fileCollection: "files"
        case .confetti: "confetti"
        case .mediaCommand: "command"
        }
    }
    
    // Copy to the computer clipboard
    @discardableResult func copyToClipboard() -> Bool {
        let pasteboard = NSPasteboard.general
        switch self {
        case .text(let text):
            pasteboard.clearContents()
            guard pasteboard.setString(text, forType: .string) else { return false }
            if URL(string: text) != nil { pasteboard.setString(text, forType: .URL) }
            return true
        case .file(let url), .fileCollection(let url, _, _):
            pasteboard.clearContents()
            return pasteboard.setString(url.absoluteString, forType: .fileURL)
        case .confetti, .mediaCommand: return false
        }
    }
}

// Clipboard content metadata for sending
struct ClipboardContentSendMetadata: Codable {
    let senderId: String // ID of sending user e.g. "12345678"
    let encryptedContentMetadataBase64: String // Encrypted metadata including content type and filename to store as few unencrypted information as possible
    
    // Decrypted metadata object
    struct ContentMetadata: Codable {
        enum ClipboardContentType: String, Codable {
            case text = "text"
            case file = "file"
            case fileCollection = "fileCollection"
            case confetti = "confetti"
            case mediaCommand = "mediaCommand"

            init(from decoder: Decoder) throws {
                let container = try decoder.singleValueContainer()
                let value = try container.decode(String.self)
                switch value {
                case "text": self = .text
                case "file": self = .file
                case "fileCollection": self = .fileCollection
                case "confetti": self = .confetti
                case "mediaCommand": self = .mediaCommand
                default:
                    throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown clipboard content type: \(value)")
                }
            }

            func encode(to encoder: Encoder) throws {
                var container = encoder.singleValueContainer()
                try container.encode(self.rawValue)
            }

            static func fromClipboardContent(_ content: ClipboardContent) -> Self {
                switch content {
                case .text: .text
                case .file: .file
                case .fileCollection: .fileCollection
                case .confetti: .confetti
                case .mediaCommand: .mediaCommand
                }
            }
        }
        let type: ClipboardContentType // Type of content
        let filename: String? // Filename for files or nil
        let filenames: [String]? // Multiple names for file collections
        let modificationDate: Date? // Original timestamp for a single file
        let modificationDates: [String: Date]? // Archive-relative paths, including directories
        let mediaCommand: MediaCommand? // Media-key command for compatible receivers
        
        @MainActor
        static func fromEncryptedMetadataBase64(_ encryptedBase64: String, senderId: String, context: String) throws -> Self {
            guard let friend = UserStore.shared.getFriend(userId: senderId) else { throw ClipboardManagerError.contentsFromStranger }
            guard let encryptedData = Data(base64Encoded: encryptedBase64) else { throw ClipboardManagerError.encryptedMetadataEncoding }
            do {
                let metadataJson = try decrypt(encryptedData: encryptedData, friendPublicKey: friend.publicKey, context: context)
                return try JSONDecoder().decode(Self.self, from: metadataJson)
            } catch {
                print(error)
                throw ClipboardManagerError.encryptedMetadataEncoding
            }
        }
        
        @MainActor
        func toEncryptedMetadatabase64(receiverId: String, context: String) throws -> String {
            guard let friend = UserStore.shared.getFriend(userId: receiverId) else { throw ClipboardManagerError.contentsFromStranger }
            let metadataJson = try JSONEncoder().encode(self)
            return try encrypt(data: metadataJson, friendPublicKey: friend.publicKey, context: context).base64EncodedString()
        }
    }
    /// Decrypt the metadata about the content
    @MainActor
    func getContentMeta(context: String) throws -> ContentMetadata {
        return try .fromEncryptedMetadataBase64(self.encryptedContentMetadataBase64, senderId: self.senderId, context: context)
    }

    /// Create a metadata object with encrypted type and file metadata from a ClipboardContent object
    @MainActor
    static func fromClipboardContent(_ content: ClipboardContent, receiverId: String, context: String) throws -> Self {
        let filename: String? = switch content { // Filename for sending
        case .file(let fileURL): fileURL.lastPathComponent // Filename e.g. "myfile.txt"
        case .fileCollection(let fileURL, _, _): fileURL.lastPathComponent
        case .text: nil
        case .confetti: nil
        case .mediaCommand: nil
        }
        let filenames: [String]? = switch content {
        case .fileCollection(_, let names, _): names
        default: nil
        }
        let mediaCommand: MediaCommand? = switch content {
        case .mediaCommand(let command): command
        default: nil
        }
        let modificationDate: Date?
        if case .file(let url) = content {
            modificationDate = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        } else {
            modificationDate = nil
        }
        let modificationDates: [String: Date]?
        if case .fileCollection(_, _, let dates) = content {
            modificationDates = dates
        } else {
            modificationDates = nil
        }
        return try Self(
            senderId: UserStore.shared.user!.id,
            encryptedContentMetadataBase64: ContentMetadata(
                type: .fromClipboardContent(content),
                filename: filename,
                filenames: filenames,
                modificationDate: modificationDate,
                modificationDates: modificationDates,
                mediaCommand: mediaCommand
            ).toEncryptedMetadatabase64(receiverId: receiverId, context: context)
        )
    }
}
// Clipboard content metadata for receiving
struct ClipboardContentReceiveMetadata: Codable {
    let sendMetadata: ClipboardContentSendMetadata // Metadata from the sender
    let senderPublicKeyBase64: String // Base64 of the sender's public key to save one request to get it
}

// History entry to show in the UI
struct ClipboardHistoryEntry: Hashable {
    var receiveDate: Date = Date() // For unique IDs in UI list
    var content: ClipboardContent
    var received: Bool // Whether the content was sent or received
}

// State of the Clipboard Manager so that it is Sendable and can be modified on the main queue
struct ClipboardManagerState: Sendable {
    let connecting: Bool = false // Whether the app is connecting to the server
    let connected: Bool  = false // Whether the manager is connected to the server
    let sending: Bool    = false // Whether clipboard contents are being sent right now
    let sendErrorMessage: String?    = nil // Error message when sending   the clipboard fails
    let receiveErrorMessage: String? = nil // Error message when receiving the clipboard fails
    let clipboardHistory: [ClipboardHistoryEntry] = [] // History of clipboard entries for the UI
}

// Global manager to send and receive clipboard contents
class ClipboardManager: ObservableObject {
    static let offlineError = "Your friend is offline."
    @Published var presence: Presence?
    @Published var networkAvailable = true
    @Published var connectionFailure: PortalStatus?
    @MainActor lazy var connection = PortalConnection(manager: self)
    // Keep rapid sends to the same Mac in order, even when downloads differ in size.
    @MainActor private var sendTails: [String: (id: UUID, task: Task<Void, Never>)] = [:]

    static let shared = ClipboardManager()
    
    @Published var state = ClipboardManagerState()
    
    @Published var connecting: Bool = false // Whether the app is connecting to the server
    @Published var connected: Bool  = false // Whether the manager is connected to the server
    @Published var sending: Bool    = false // Whether clipboard contents are being sent right now
    @Published var sendErrorMessage: String? = nil {
        didSet {
            if let sendErrorMessage {
                TransferDiagnostics.record("send failed: \(sendErrorMessage)")
                Task { await playSoundEffect(.error) }
            }
        }
    }
    @Published var receiveErrorMessage: String? = nil // Error message when receiving the clipboard fails
    @Published private(set) var clipboardHistory: [ClipboardHistoryEntry] = [] // History of clipboard entries for the UI
    @MainActor private lazy var temporaryFiles = TransferTemporaryFiles()
    private let receiveSession = URLSession(configuration: .ephemeral)
    @MainActor
    func createTemporaryWorkspace() throws -> TransferTemporaryFiles.Access {
        try temporaryFiles.createWorkspace()
    }

    @MainActor
    func finishTemporaryWorkspace(_ access: TransferTemporaryFiles.Access) {
        if temporaryFiles.endAccess(access) { cleanTemporaryFiles() }
    }

    @MainActor
    func cleanTemporaryFiles(keepingHistory: Bool = true) {
        let files = keepingHistory ? clipboardHistory.compactMap(\.content.fileURL) : []
        temporaryFiles.clean(retaining: files)
    }

    @MainActor
    func clearHistory() {
        clipboardHistory = []
        cleanTemporaryFiles()
    }

    // ### Send ###
    /// Send specific clipboard content to the friend. Used with a parameter to enable re-sending clipboard contents from the history.
    struct ClipboardSendResponse: Decodable { let receipt: Data }

    @MainActor
    private func readyToSend(to receiver: String) async -> Bool {
        connection.connect()
        connection.subscribe()
        var invited = false
        let start = ContinuousClock.now
        while SettingsStore.shared.settingsData.receiverId == receiver {
            switch presence {
            case .online: return true
            case .offline:
                sendErrorMessage = Self.offlineError
                return false
            case .unavailable:
                if !invited { connection.invite(); invited = true }
                if connection.declined {
                    sendErrorMessage = "Friend request declined."
                    return false
                }
            case nil: break
            }
            if start.duration(to: .now) > .seconds(invited ? 60 : 2) { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
            if Task.isCancelled { return false }
        }
        sendErrorMessage = invited ? "Friend request not confirmed." : "Could not verify the connection."
        return false
    }

    @MainActor
    func sendClipboardContent(_ content: ClipboardContent) async { // data -> to send, textForm -> to display in history
        let access = content.fileURL.flatMap { temporaryFiles.retainWorkspace(containing: $0) }
        defer {
            if let access { finishTemporaryWorkspace(access) }
        }
        TransferDiagnostics.record("send requested type=\(content.typeDescription)")
        if case let .file(fileURL) = content, self.isDirectory(fileURL) {
            await self.sendFileSystemItems([fileURL])
            return
        }
        if case let .fileCollection(fileURL, _, _) = content, self.isDirectory(fileURL) {
            await self.sendFileSystemItems([fileURL])
            return
        }
        let receiverId = SettingsStore.shared.settingsData.receiverId
        guard receiverId != "" else {
            self.sendErrorMessage = "No receiver configured. Go to settings." // Show error if there is no receiver yet. Update UI in main thread.
            return
        }
        connection.subscribe()
        guard presence != .offline else { sendErrorMessage = Self.offlineError; return }
        guard let contentData = content.data else {
            sendErrorMessage = "Could not read data from clipboard."
            return
        }
        let previous = sendTails[receiverId]?.task
        let id = UUID()
        let account = UserStore.shared.user?.id
        let task = Task { @MainActor in
            await previous?.value
            guard account != nil, account == UserStore.shared.user?.id,
                  receiverId == SettingsStore.shared.settingsData.receiverId else {
                sendErrorMessage = "The selected account or friend changed."
                return
            }
            await deliver(content, data: contentData, to: receiverId, id: id.uuidString.lowercased())
        }
        sendTails[receiverId] = (id, task)
        sending = true
        sendErrorMessage = nil
        await task.value
        if sendTails[receiverId]?.id == id { sendTails[receiverId] = nil }
        sending = !sendTails.isEmpty
    }

    @MainActor
    private func deliver(_ content: ClipboardContent, data contentData: Data, to receiverId: String, id: String) async {
        guard let friend = try? await UserStore.shared.getOrAddFriend(userId: receiverId) else {
            sendErrorMessage = "Could not find friend. Check the user ID and your connection."
            return
        }
        guard await readyToSend(to: receiverId) else { return }
        guard let token = connection.token,
              let sender = UserStore.shared.user?.id else {
            sendErrorMessage = "Disconnected from the server."
            return
        }
        let payloadByteCount = contentData.count
        let context = "\(sender):\(receiverId):\(id)"
        guard let meta = try? ClipboardContentSendMetadata.fromClipboardContent(content, receiverId: receiverId, context: "meta:" + context),
              let encryptedData = try? encrypt(data: contentData, friendPublicKey: friend.publicKey, context: "data:" + context) else {
            sendErrorMessage = "Clipboard contents could not be encrypted."
            return
        }
        // Send data to server
        let sendUrl = serverUrl.appendingPathComponent("send").appendingPathComponent(receiverId) // Send URL for clipboard content, e.g. https://clipboardportal.pschwind.de/send/87654321
        var request = URLRequest(url: sendUrl); request.httpMethod = "POST" // Create POST request
        let boundary = UUID().uuidString; request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type") // Create boundary for file upload
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let timeout: Int
        switch content {
        case .text, .confetti: timeout = 5
        case .mediaCommand: timeout = 3
        case .file, .fileCollection: timeout = min(115, 30 + payloadByteCount / 250_000)
        }
        request.timeoutInterval = TimeInterval(timeout + 10)
        var body = Data()
        for (key, value) in [("transferId", id), ("timeout", String(timeout)), ("meta", meta.encryptedContentMetadataBase64)] {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"content\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: application/octet-stream\r\n\r\n".data(using: .utf8)!)
        body.append(encryptedData)
        body.append("\r\n".data(using: .utf8)!)
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)
        request.httpBody = body // Set request body to file upload
        do {
            let (responseData, response) = try await URLSession.shared.data(for: request)
            let httpResponse = response as! HTTPURLResponse
            TransferDiagnostics.record("upload response HTTP=\(httpResponse.statusCode)")
            print("Status Code: \(httpResponse.statusCode)")
            guard httpResponse.statusCode == 200 else {
                switch httpResponse.statusCode {
                case 409: sendErrorMessage = Self.offlineError
                case 410, 504: sendErrorMessage = "Delivery could not be confirmed."
                default: sendErrorMessage = ServerRequestError.fromStatusCode(httpResponse.statusCode).localizedDescription
                }
                return
            }
            guard let reply = try? JSONDecoder().decode(ClipboardSendResponse.self, from: responseData),
                  let data = try? decrypt(encryptedData: reply.receipt, friendPublicKey: friend.publicKey, context: "receipt:" + context),
                  let result = String(data: data, encoding: .utf8) else {
                sendErrorMessage = "Delivery could not be verified."
                return
            }
            guard result == "ok" else {
                switch result {
                case "clipboard": sendErrorMessage = "Your friend couldn't update the clipboard."
                case "permission": sendErrorMessage = "Your friend needs to enable media controls."
                default: sendErrorMessage = "Your friend couldn't receive the content."
                }
                return
            }
            if case .confetti = content { return } // No history entry and no sound for confetti event transfer
            SettingsStore.shared.registerSentTransfer(byteCount: payloadByteCount)
            self.clipboardHistory.append(ClipboardHistoryEntry(content: content, received: false))
            TransferDiagnostics.record("send confirmed historyCount=\(self.clipboardHistory.count)")
            Task { await playSoundEffect(.send) }
        } catch {
            print("Error: \(error.localizedDescription)")
            self.sendErrorMessage = error.localizedDescription
        }
    }
    /// Send the computer clipboard to the friend.
    @MainActor
    func sendClipboardContent() async {
        let fileURLs = (NSPasteboard.general.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]) ?? []
        if !fileURLs.isEmpty {
            await self.sendFileSystemItems(fileURLs)
        } else if var content = NSPasteboard.general.string(forType: .string) { // Text in clipboard?
            if content == "rick" { content = "https://www.youtube.com/watch?v=xvFZjo5PgG0" } // Easter egg
            await self.sendClipboardContent(.text(content)) // Send text
        } else { // No supported clipboard content?
            self.sendErrorMessage = "No sendable clipboard content." // Show error. Update UI in main thread.
        }
    }

    @MainActor
    func sendFileSystemItems(_ fileURLs: [URL]) async {
        connection.subscribe()
        guard presence != .offline else { sendErrorMessage = Self.offlineError; return }
        let urls = fileURLs.filter { $0.isFileURL }
        guard !urls.isEmpty else {
            self.sendErrorMessage = "No files selected to send."
            return
        }
        if urls.count == 1, let singleURL = urls.first, !self.isDirectory(singleURL) {
            await self.sendClipboardContent(.file(singleURL))
            return
        }
        do {
            let workspace = try createTemporaryWorkspace()
            defer { finishTemporaryWorkspace(workspace) }
            let (archiveURL, modificationDates) = try self.createTransferArchive(for: urls, in: workspace.directory)
            let sentNames = urls.map(\.lastPathComponent)
            await self.sendClipboardContent(.fileCollection(archiveURL, sentNames, modificationDates: modificationDates))
        } catch {
            print("Archive creation error: \(error)")
            self.sendErrorMessage = (error as? LocalizedError)?.errorDescription ?? ClipboardManagerError.archiveCreationFailed.localizedDescription
        }
    }

    private func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }

    @MainActor
    private func createTransferArchive(for urls: [URL], in workspace: URL) throws -> (URL, [String: Date]) {
        let fileManager = FileManager.default
        if urls.count == 1, let directoryURL = urls.first {
            let archiveName = directoryURL.lastPathComponent + ".zip"
            let archiveURL = workspace.appendingPathComponent(archiveName)
            let dates = try TransferModificationDates.capture(at: directoryURL)
            try fileManager.zipItem(at: directoryURL, to: archiveURL, shouldKeepParent: true)
            return (archiveURL, dates)
        }

        let staging = try createTemporaryWorkspace()
        defer { finishTemporaryWorkspace(staging) }

        var dates: [String: Date] = [:]
        for sourceURL in urls {
            let targetURL = self.makeUniqueURL(in: staging.directory, preferredFilename: sourceURL.lastPathComponent)
            // Capture before copying: creating children can change staged directory dates.
            dates.merge(try TransferModificationDates.capture(at: sourceURL, rootName: targetURL.lastPathComponent)) { _, new in new }
            try fileManager.copyItem(at: sourceURL, to: targetURL)
        }

        let archiveURL = workspace.appendingPathComponent("ClipboardPortal-Bundle.zip")
        try fileManager.zipItem(at: staging.directory, to: archiveURL, shouldKeepParent: false)
        return (archiveURL, dates)
    }

    private func makeUniqueURL(in directory: URL, preferredFilename: String) -> URL {
        var destinationURL = directory.appendingPathComponent(preferredFilename)
        let ext = destinationURL.pathExtension
        let base = destinationURL.deletingPathExtension().lastPathComponent
        var counter = 2
        while FileManager.default.fileExists(atPath: destinationURL.path) {
            let candidateName = ext.isEmpty ? "\(base)-\(counter)" : "\(base)-\(counter).\(ext)"
            destinationURL = directory.appendingPathComponent(candidateName)
            counter += 1
        }
        return destinationURL
    }
    
    
    // ### Receive ###
    @MainActor
    func downloadAndReceiveClipboardContent(serverMessage: PortalMessage, token: String) async {
        guard let user = UserStore.shared.user, let meta = serverMessage.meta,
              let id = serverMessage.transferId, UUID(uuidString: id) != nil,
              let friend = UserStore.shared.getFriend(userId: meta.senderId),
              token == connection.token else { return }
        let context = "\(meta.senderId):\(user.id):\(id)"
        var result = "failed"
        defer {
            if connection.token == token,
               let receipt = try? encrypt(data: Data(result.utf8), friendPublicKey: friend.publicKey, context: "receipt:" + context) {
                connection.acknowledge(id, receipt: receipt.base64EncodedString())
            }
        }
        receiveErrorMessage = nil
        do {
            let contentMeta = try meta.getContentMeta(context: "meta:" + context)
            let contentUrl = serverUrl.appendingPathComponent("transfers").appendingPathComponent(id)
            var request = URLRequest(url: contentUrl, cachePolicy: .reloadIgnoringLocalCacheData)
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            let (encryptedData, response) = try await receiveSession.data(for: request)
            guard let response = response as? HTTPURLResponse else { throw ServerRequestError.unknown }
            guard (200...299).contains(response.statusCode) else {
                throw ServerRequestError.fromStatusCode(response.statusCode)
            }

            guard token == connection.token else { return }
            let data = try decrypt(encryptedData: encryptedData, friendPublicKey: friend.publicKey, context: "data:" + context)
            let content: ClipboardContent
            switch contentMeta.type {
            case .text:
                guard let text = String(data: data, encoding: .utf8) else { throw ClipboardManagerError.invalidReceivedContent }
                content = .text(text)
            case .file:
                guard let filename = contentMeta.filename else { throw ClipboardManagerError.invalidReceivedContent }
                let url = try saveReceivedFile(data, filename: filename, modificationDate: contentMeta.modificationDate)
                content = .file(url)
            case .fileCollection:
                let url = try extractTransferredCollectionToDownloads(data, modificationDates: contentMeta.modificationDates ?? [:])
                content = .fileCollection(url, contentMeta.filenames ?? [])
            case .confetti:
                result = "ok"
                await onReceivedClipboardContent(.confetti)
                return
            case .mediaCommand:
                guard let mediaCommand = contentMeta.mediaCommand else { throw ClipboardManagerError.invalidReceivedContent }
                guard mediaCommand.sendToOperatingSystem() else {
                    result = "permission"
                    self.receiveErrorMessage = "Allow Clipboard Portal in System Settings > Privacy & Security > Accessibility to use Media Controls."
                    return
                }
                result = "ok"
                clipboardHistory.append(ClipboardHistoryEntry(content: .mediaCommand(mediaCommand), received: true))
                return
            }
            guard content.copyToClipboard() else {
                result = "clipboard"
                receiveErrorMessage = "Could not write to clipboard."
                return
            }
            result = "ok"
            SettingsStore.shared.registerReceivedTransfer(byteCount: data.count)
            Task { await onReceivedClipboardContent(content) }
        } catch {
            receiveErrorMessage = "Receiving clipboard contents failed: " + error.localizedDescription
        }
    }
    
    /// Handle received and downloaded clipboard content (sound effect, notification, UI updates, ...)
    @MainActor
    private func onReceivedClipboardContent(_ content: ClipboardContent) async {
        if case .confetti = content { // Handle confetti events to show confetti in the Confetti Magic app separately
            // Don't actually copy, but instead show confetti in the Confetti Magic app by sending a global notification
            print("Sending confetti fire event to Confetti Magic app")
            DistributedNotificationCenter.default().postNotificationName(Notification.Name("de.pschwind.Confetti.fire"), object: nil, userInfo: nil, deliverImmediately: true)
            return
        }
        // Play sound effect
        Task { await playSoundEffect(.receive) }
        // Add to history
        DispatchQueue.main.async { self.clipboardHistory.append(ClipboardHistoryEntry(content: content, received: true)) } // Update clipboard history. Update UI in main thread.
        // Show notification
        await showClipboardContentNotification(content)
        // Open URLs in browser
        if case let ClipboardContent.text(textContent) = content {
            if (textContent.starts(with: "http:") || textContent.starts(with: "https:")) && !textContent.contains(" "), let url = URL(string: textContent) { // Text content looks like URL?
                NSWorkspace.shared.open(url) // Open URL in browser
            }
        }
    }

    @MainActor
    private func saveReceivedFile(_ data: Data, filename: String, modificationDate: Date?) throws -> URL {
        let workspace = try createTemporaryWorkspace()
        defer { finishTemporaryWorkspace(workspace) }

        let file = workspace.directory.appendingPathComponent("received-file")
        try data.write(to: file)
        if let modificationDate {
            try FileManager.default.setAttributes([.modificationDate: modificationDate], ofItemAtPath: file.path)
        }
        return try moveFileToDownloadsFolder(fileURL: file, preferredFilename: filename)
    }

    @MainActor
    private func extractTransferredCollectionToDownloads(_ data: Data, modificationDates: [String: Date]) throws -> URL {
        let workspace = try createTemporaryWorkspace()
        defer { finishTemporaryWorkspace(workspace) }

        let fileManager = FileManager.default
        let archiveURL = workspace.directory.appendingPathComponent("received.zip")
        let extractionDirectory = workspace.directory.appendingPathComponent("Contents", isDirectory: true)
        try data.write(to: archiveURL)
        try fileManager.createDirectory(at: extractionDirectory, withIntermediateDirectories: false)

        try fileManager.unzipItem(at: archiveURL, to: extractionDirectory)
        let extractedEntries = try fileManager.contentsOfDirectory(at: extractionDirectory, includingPropertiesForKeys: nil)
        guard !extractedEntries.isEmpty else { throw ClipboardManagerError.archiveExtractionFailed }

        for entry in extractedEntries {
            try TransferModificationDates.restore(modificationDates, at: entry, rootName: entry.lastPathComponent)
        }

        var movedEntries: [(source: URL, destination: URL)] = []
        do {
            for entry in extractedEntries {
                let destination = try moveFileToDownloadsFolder(fileURL: entry, preferredFilename: entry.lastPathComponent)
                movedEntries.append((entry, destination))
            }
        } catch {
            for entry in movedEntries.reversed() {
                do {
                    try fileManager.moveItem(at: entry.destination, to: entry.source)
                } catch {
                    print("Could not roll back a partially saved transfer: \(error)")
                }
            }
            throw error
        }
        return movedEntries[0].destination
    }


    @MainActor
    public func recoverLastReceivedClipboardItem(matching regexString: String) async {
        // Recover last received clipboard item by regex
        guard let regex = try? NSRegularExpression(pattern: regexString, options: []) else { return } // Create regex
        let lastReceivedItemMatchingRegex = self.clipboardHistory.filter { $0.received && regex.firstMatch(in: $0.content.description, options: [], range: NSRange(location: 0, length: $0.content.description.count)) != nil }
        guard let lastReceivedItem = lastReceivedItemMatchingRegex.first else { return } // Get first matching item
        // Copy to clipboard
        lastReceivedItem.content.copyToClipboard()
        await self.onReceivedClipboardContent(lastReceivedItem.content) // Copy to clipboard (and maybe open URL)
    }
}
