import Foundation
import AppKit

import Starscream // For WebSockets
import ZIPFoundation

enum ClipboardManagerError {
    case encryptedMetadataEncoding
    case contentsFromStranger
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
    func copyToClipboard() {
        // Prepare clipboard
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents() // Clear clipboard to only have the new content in there, even if before there was e.g. an image in there as well
        // Write to clipboard
        pasteboard.clearContents() // Clear old contents
        switch self {
        case .text(let text):
            pasteboard.setString(text, forType: .string) // Copy as text
            if let _ = URL(string: text) { // Text looks like URL? -> Copy as URL
                pasteboard.setString(text, forType: .URL) // Copy as URL
            }
        case .file(let fileURL):
            pasteboard.setString(fileURL.absoluteString, forType: .fileURL) // Copy as file URL e.g. for pasting in Finder or an image into an image editing app
        case .fileCollection(let fileURL, _, _):
            pasteboard.setString(fileURL.absoluteString, forType: .fileURL)
        case .confetti: break // Cannot copy confetti event. This will never be executed anyway.
        case .mediaCommand: break // Commands are executed directly on receive and never copied.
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
        static func fromEncryptedMetadataBase64(_ encryptedBase64: String, senderId: String) throws -> Self {
            guard let friend = UserStore.shared.getFriend(userId: senderId) else { throw ClipboardManagerError.contentsFromStranger }
            guard let encryptedData = Data(base64Encoded: encryptedBase64) else { throw ClipboardManagerError.encryptedMetadataEncoding }
            do {
                let metadataJson = try decrypt(encryptedData: encryptedData, friendPublicKey: friend.publicKey)
                return try JSONDecoder().decode(Self.self, from: metadataJson)
            } catch {
                print(error)
                throw ClipboardManagerError.encryptedMetadataEncoding
            }
        }
        
        @MainActor
        func toEncryptedMetadatabase64(receiverId: String) throws -> String {
            guard let friend = UserStore.shared.getFriend(userId: receiverId) else { fatalError("Trying to encrypt metadata for a stranger. The user ID should already have been added before sending.") }
            let metadataJson = try JSONEncoder().encode(self)
            return try encrypt(data: metadataJson, friendPublicKey: friend.publicKey).base64EncodedString()
        }
    }
    /// Decrypt the metadata about the content
    @MainActor
    func getContentMeta() throws -> ContentMetadata {
        return try .fromEncryptedMetadataBase64(self.encryptedContentMetadataBase64, senderId: self.senderId)
    }

    /// Create a metadata object with encrypted type and file metadata from a ClipboardContent object
    @MainActor
    static func fromClipboardContent(_ content: ClipboardContent, receiverId: String) throws -> Self {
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
            ).toEncryptedMetadatabase64(receiverId: receiverId)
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
class ClipboardManager: ObservableObject, WebSocketDelegate { // WebSocketDelegate to be able to receive WebSocket events from the server
    static let shared = ClipboardManager()
    
    @Published var state = ClipboardManagerState()
    
    @Published var connecting: Bool = false // Whether the app is connecting to the server
    @Published var connected: Bool  = false // Whether the manager is connected to the server
    @Published var sending: Bool    = false // Whether clipboard contents are being sent right now
    @Published var sendErrorMessage: String? = nil {
        didSet {
            if let sendErrorMessage { TransferDiagnostics.record("send failed: \(sendErrorMessage)") }
        }
    }
    @Published var receiveErrorMessage: String? = nil // Error message when receiving the clipboard fails
    @Published var clipboardHistory: [ClipboardHistoryEntry] = [] // History of clipboard entries for the UI
    private var socket: WebSocket? // WebSocket connection to the server
    private var pingTimer: Timer? // Periodic timer to ping server to keep connection alive
    private var pongReceived = false // Whether the last pong (ping answer) was received to check if the connection is still alive and maybe reconnect

    // ### Send ###
    /// Send specific clipboard content to the friend. Used with a parameter to enable re-sending clipboard contents from the history.
    struct ClipboardSendResponse: Decodable {} // Empty response from the server on send success
    @MainActor
    func sendClipboardContent(_ content: ClipboardContent) async { // data -> to send, textForm -> to display in history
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
        guard let contentData = content.data else {
            self.sendErrorMessage = "Could not read data from clipboard." // Show error if reading data from clipboard failed, e.g. because of missing file. Update UI in main thread.
            return
        }
        let payloadByteCount = contentData.count
        TransferDiagnostics.record("file/content read bytes=\(payloadByteCount)")
        guard let friend = try? await UserStore.shared.getOrAddFriend(userId: receiverId) else { // Automatically add people that we send our clipboard to as friends
            self.sendErrorMessage = "Could not find friend. Is the user ID in the settings correct?" // Show error if friend does not exist, e.g. if the user ID is wrong and therefore the public key was not found
            return
        }
        guard let _ = UserStore.shared.getFriend(userId: receiverId) else { fatalError("?") }
        // Encode clipboard metadata for sending
        guard let meta = try? ClipboardContentSendMetadata.fromClipboardContent(content, receiverId: SettingsStore.shared.settingsData.receiverId),
              let metaJson = try? JSONEncoder().encode(meta) else {
            self.sendErrorMessage = "Could not encode metadata for sending." // Show error. Update UI in main thread.
            return
        }
        // Show sending status in UI
        self.sending = true; self.sendErrorMessage = nil // Show loading spinner in UI. Update UI in main thread.
        defer { self.sending = false } // Hide loading spinner when done. Update UI in main thread.
        // Encrypt data
        guard let encryptedData = try? encrypt(data: contentData, friendPublicKey: friend.publicKey) else {
            self.sendErrorMessage = "Clipboard contents could not be encrypted." // Show error if encrypting fails
            return
        }
        // Send data to server
        let sendUrl = serverUrl.appendingPathComponent("send").appendingPathComponent(receiverId) // Send URL for clipboard content, e.g. https://clipboardportal.pschwind.de/send/87654321
        var request = URLRequest(url: sendUrl); request.httpMethod = "POST" // Create POST request
        let boundary = UUID().uuidString; request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type") // Create boundary for file upload
        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"meta\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: application/json\r\n\r\n".data(using: .utf8)!)
        body.append(metaJson) // Send metadata JSON string
        body.append("\r\n".data(using: .utf8)!)
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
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
            if httpResponse.statusCode != 200 {
                self.sendErrorMessage = (ServerRequestError.fromStatusCode(httpResponse.statusCode)).localizedDescription
                return // Failed uploads must not appear in the sent history or counters.
            }
            let responseString = String(data: responseData, encoding: .utf8)!
            print("Response: \(responseString)")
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
            let (archiveURL, modificationDates) = try self.createTransferArchive(for: urls)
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

    private func createTransferArchive(for urls: [URL]) throws -> (URL, [String: Date]) {
        let fileManager = FileManager.default
        if urls.count == 1, let directoryURL = urls.first {
            let archiveName = directoryURL.lastPathComponent + ".zip"
            let archiveURL = self.makeUniqueURL(in: fileManager.temporaryDirectory, preferredFilename: archiveName)
            let dates = try TransferModificationDates.capture(at: directoryURL)
            try fileManager.zipItem(at: directoryURL, to: archiveURL, shouldKeepParent: true)
            return (archiveURL, dates)
        }

        let stagingDirectory = fileManager.temporaryDirectory.appendingPathComponent("ClipboardPortal-Bundle-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: stagingDirectory) }

        var dates: [String: Date] = [:]
        for sourceURL in urls {
            var targetURL = stagingDirectory.appendingPathComponent(sourceURL.lastPathComponent)
            var counter = 2
            while fileManager.fileExists(atPath: targetURL.path) {
                let base = sourceURL.deletingPathExtension().lastPathComponent
                let ext = sourceURL.pathExtension
                let candidate = ext.isEmpty ? "\(base)-\(counter)" : "\(base)-\(counter).\(ext)"
                targetURL = stagingDirectory.appendingPathComponent(candidate)
                counter += 1
            }
            // Capture before copying: creating children can change staged directory dates.
            dates.merge(try TransferModificationDates.capture(at: sourceURL, rootName: targetURL.lastPathComponent)) { _, new in new }
            try fileManager.copyItem(at: sourceURL, to: targetURL)
        }

        let archiveURL = self.makeUniqueURL(in: fileManager.temporaryDirectory, preferredFilename: "ClipboardPortal-Bundle.zip")
        try fileManager.zipItem(at: stagingDirectory, to: archiveURL, shouldKeepParent: false)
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
    /// Start websocket connection to server to get updates for new clipboard contents
    @MainActor
    func connectForUpdates() {
        guard let _ = UserStore.shared.user else { return } // Only start connections when a user exists because before that it won't work
        self.connecting = true; self.receiveErrorMessage = nil // Reset last receive error message and mark as connecting
        var request = URLRequest(url: wsServerUrl)
        request.timeoutInterval = 10 * 365 * 24 * 60 * 60 // Wait as long as possible until clipboard content arrives
        if !self.connected {
            socket = WebSocket(request: request)
            socket!.delegate = self
            socket!.connect()
        }
    }
    private func retryConnectForUpdatesAfterDelay() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { // Retry connecting after Xs
            self.connectForUpdates()
        }
    }
    private struct UserInitialMessageDTO: Encodable { var id: String }
    // Receive WebSocket events
    struct WebsocketServerMessage: Codable {
        var event: String // Event type, e.g. "new" or "forbidden"
        var meta: ClipboardContentSendMetadata? // Clipboard content metadata or None
    }
    func didReceive(event: Starscream.WebSocketEvent, client: Starscream.WebSocketClient) { // Event listener callback for all WebSocket events
        DispatchQueue.main.async { self.connecting = false } // Not connecting any more when event was received. Update in UI thread.
        switch event {
        case .connected(let headers): // Connection established
            DispatchQueue.main.async { // Execute in main thread to have access to user
                self.connected = true
                print("websocket is connected: \(headers)")
                // Send user ID to receive events for new clipboard contents
                guard let user = UserStore.shared.user else { print("Cannot connect to WebSocket without user"); return } // Require user to register for events
                do {
                    try client.write(string: String(data: JSONEncoder().encode(UserInitialMessageDTO(id: user.id)), encoding: .utf8)!) // Send initial greeting message to server with user ID to get updates for that ID
                    // Automatically reconnect when the connection is lost (broken ping)
                    self.pongReceived = true // Mark ping as received to only reconnect when the connection is lost
                    self.pingTimer?.invalidate() // Cancel previous ping task to restart it
                    self.pingTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { timer in // Ping every Xs to keep the server connection alive
                        // Force reconnect when connection is broken (detected by no pong answer) to fix connection issues after laptop sleep phase
                        if !self.pongReceived { // Connection is broken (no pong answer received to ping)
                            print("Reconnect because of broken connection")
                            client.disconnect(); self.socket?.disconnect(); self.connected = false // Disconnect to force re-connect
                            DispatchQueue.main.async { self.connectForUpdates() } // Reconnect
                        } else {
                            self.pongReceived = false // Mark pong as not received before pinging
                            client.write(ping: Data()) // Ping the server to check the connection and keep it alive
                        }
                    }
                } catch { // Error while sending greeting message?
                    self.receiveErrorMessage = "User does not exist"; self.connected = false // Update connection status. Update in UI thread.
                    self.retryConnectForUpdatesAfterDelay() // Retry later
                }
            }
        case .disconnected(let reason, let code): // Disconnected
            print("Websocket is disconnected: \(reason) with code: \(code)")
            DispatchQueue.main.async { // Update in UI thread
                self.receiveErrorMessage = self.receiveErrorMessage ?? "Disconnected from the server" // Keep current error message or just say "Disconnected" if no detail is known
                self.connected = false
            }
            self.retryConnectForUpdatesAfterDelay() // Retry later
        case .text(let message): // Received text event from server
            print("Received message")
            guard let messageData = message.data(using: .utf8), let serverMessage = try? JSONDecoder().decode(WebsocketServerMessage.self, from: messageData) else {
                print("Unknown text from server")
                DispatchQueue.main.async { self.receiveErrorMessage = "Server sent unknown event: \(message) Please update the app." } // Show error. Update in UI thread.
                return
            }
            switch serverMessage.event {
            case "new": // Event "New clipboard contents available"
                Task { await self.downloadAndReceiveClipboardContent(serverMessage: serverMessage) } // Download the new received clipboard content from server
                break
            case "forbidden": // Event "Authentication failed"
                DispatchQueue.main.async { self.receiveErrorMessage = "Could not authenticate with server. Use File > Reset User to fix this." } // Show message to resolve error. Update in UI thread.
                break
            default:
                print("Unknown event from server: \(serverMessage.event)")
                DispatchQueue.main.async { self.receiveErrorMessage = "Server sent unknown event: \(serverMessage.event). Please update the app." } // Show error. Update in UI thread.
            }
        case .binary:
            print("Unsupported binary data from server")
            DispatchQueue.main.async { self.receiveErrorMessage = "Server sent unsupported binary data" } // Show error. Update in UI thread.
        case .ping: break // Ignore ping events
        case .pong: self.pongReceived = true; break // Remember pong events for the reconnection mechanism
        case .viabilityChanged(let connected): // Connection status changed?
            DispatchQueue.main.async { self.connected = connected } // Show new connection status in status view on the bottom right
            break
        case .reconnectSuggested: // Connection should be restarted?
            self.socket?.disconnect(); self.connected = false; self.retryConnectForUpdatesAfterDelay() // Restart connection after delay
            break
        case .cancelled: // Connection cancelled
            DispatchQueue.main.async { self.connected = false } // Update connection status
            self.retryConnectForUpdatesAfterDelay() // Retry after delay
        case .error(let error): // Connection error?
            DispatchQueue.main.async { // Show connection error. Update in UI thread.
                if let error, case HTTPUpgradeError.notAnUpgrade(let code, _) = error { // Detected server error? e.g. 502
                    let serverRequestErr = ServerRequestError.fromStatusCode(code)
                    self.receiveErrorMessage = serverRequestErr.localizedDescription // Show user-friendly server error message
                } else {
                    self.receiveErrorMessage = error?.localizedDescription
                }
                self.connected = false
            }
            self.retryConnectForUpdatesAfterDelay() // Retry after delay
        case .peerClosed: // Server closed connection? e.g. server is restarting
            DispatchQueue.main.async { self.connected = false } // Update connection status
            self.retryConnectForUpdatesAfterDelay() // Retry after delay
        }
    }
    
    /// Download the current clipboard content from server (and paste to text clipboard or save in Downloads)
    @MainActor
    func downloadAndReceiveClipboardContent(serverMessage: WebsocketServerMessage) async {
        guard let user = UserStore.shared.user else {
            self.receiveErrorMessage = "No user found when downloading clipboard content" // Update UI in main thread
            return
        }
        guard let meta = serverMessage.meta else {
            self.receiveErrorMessage = "Server response misses metadata. Update the app." // Update UI in main thread
            return
        }
        guard let senderId = serverMessage.meta?.senderId else {
            self.sendErrorMessage = "Could not find the person that sent the clipboard contents." // Show error if friend does not exist
            return
        }
        guard let friend = UserStore.shared.getFriend(userId: senderId) else {
            // Show friend request from sender and continue copying the contents when accepted
            FriendRequest.shared.showRequest(userId: senderId) {
                Task { await self.downloadAndReceiveClipboardContent(serverMessage: serverMessage) }
            }
            return
        }
        FriendRequest.shared.reset() // Reset pending friend requests when successfully receiving content. Update UI in main thread.
        self.receiveErrorMessage = nil // Reset last receive error message
        var contentMeta: ClipboardContentSendMetadata.ContentMetadata?
        do { contentMeta = try meta.getContentMeta() }
        catch {
            self.receiveErrorMessage = error.localizedDescription // Update UI in main thread
            return
        }
        guard let contentMeta = contentMeta else { return } // Make Swift happy my declaring contentMeta as a constant
        let contentUrl = serverUrl.appendingPathComponent(user.id) // Download URL for clipboard content, e.g. https://clipboardportal.pschwind.de/12345678
        do {
            let (location, _) = try await URLSession.shared.download(from: contentUrl)
            do {
                let encryptedData = try Data(contentsOf: location)
                let data = try decrypt(encryptedData: encryptedData, friendPublicKey: friend.publicKey) // Decrypt encrypted clipboard contents
                // Check if the file is a text or a file
                if contentMeta.type == .text, let text = String(data: data, encoding: .utf8) { // Text clipboard contents?
                    print("Got text \(text)")
                    SettingsStore.shared.registerReceivedTransfer(byteCount: data.count)
                    await self.onReceivedClipboardContent(.text(text))
                } else if contentMeta.type == .file { // File clipboard contents?
                    print("Got file \(location)")
                    try data.write(to: location) // Write decrypted contents into file
                    do {
                        // Move the temporary file into the Downloads folder
                        let downloadFolderFileURL = try moveFileToDownloadsFolder(fileURL: location, preferredFilename: contentMeta.filename!)
                        if let date = contentMeta.modificationDate {
                            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: downloadFolderFileURL.path)
                        }
                        SettingsStore.shared.registerReceivedTransfer(byteCount: data.count)
                        // Copy the file to the clipboard, update the history and send a notification
                        await self.onReceivedClipboardContent(.file(downloadFolderFileURL))
                    } catch {
                        print(error)
                        DispatchQueue.main.async { self.receiveErrorMessage = "Saving download failed: " + error.localizedDescription }
                    }
                } else if contentMeta.type == .fileCollection {
                    print("Got file collection \(location)")
                    try data.write(to: location)
                    do {
                        let archiveName = contentMeta.filename ?? "ClipboardPortal-Bundle.zip"
                        let movedArchiveURL = try moveFileToDownloadsFolder(fileURL: location, preferredFilename: archiveName)
                        let representativeURL = try self.extractTransferredCollectionToDownloads(at: movedArchiveURL, modificationDates: contentMeta.modificationDates ?? [:])
                        SettingsStore.shared.registerReceivedTransfer(byteCount: data.count)
                        await self.onReceivedClipboardContent(.fileCollection(representativeURL, contentMeta.filenames ?? []))
                    } catch {
                        print(error)
                        DispatchQueue.main.async { self.receiveErrorMessage = "Unpacking download failed: " + error.localizedDescription }
                    }
                } else if contentMeta.type == .confetti {
                    print("Got confetti")
                    await self.onReceivedClipboardContent(.confetti)
                } else if contentMeta.type == .mediaCommand, let mediaCommand = contentMeta.mediaCommand {
                    print("Got media command \(mediaCommand)")
                    guard mediaCommand.sendToOperatingSystem() else {
                        self.receiveErrorMessage = "Allow Clipboard Portal in System Settings > Privacy & Security > Accessibility to use Media Controls."
                        return
                    }
                    self.clipboardHistory.append(ClipboardHistoryEntry(content: .mediaCommand(mediaCommand), received: true))
                } else {
                    print("Unexpected server message meta type")
                    DispatchQueue.main.async { self.receiveErrorMessage = "Unexpected server message meta type. Please update the app." }
                }
            } catch {
                print("File handling or decryption error: \(error)")
                DispatchQueue.main.async { self.receiveErrorMessage = error.localizedDescription }
            }
        } catch {
            print("Download error: \(String(describing: error))")
            self.receiveErrorMessage = error.localizedDescription
            return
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
        // Copy to clipboard
        content.copyToClipboard()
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

    private func extractTransferredCollectionToDownloads(at archiveURL: URL, modificationDates: [String: Date]) throws -> URL {
        let fileManager = FileManager.default
        let downloadsDirectory = fileManager.urls(for: .downloadsDirectory, in: .userDomainMask).first!
        let extractionDirectory = fileManager.temporaryDirectory.appendingPathComponent("ClipboardPortal-Extract-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: extractionDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: extractionDirectory) }

        try fileManager.unzipItem(at: archiveURL, to: extractionDirectory)
        let extractedEntries = try fileManager.contentsOfDirectory(at: extractionDirectory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        guard !extractedEntries.isEmpty else { throw ClipboardManagerError.archiveExtractionFailed }

        var movedEntries: [URL] = []
        for entry in extractedEntries {
            let destination = self.makeUniqueURL(in: downloadsDirectory, preferredFilename: entry.lastPathComponent)
            try fileManager.moveItem(at: entry, to: destination)
            // Restore after moving, using the archive name even if Downloads renamed the item.
            try TransferModificationDates.restore(modificationDates, at: destination, rootName: entry.lastPathComponent)
            movedEntries.append(destination)
        }
        try? fileManager.removeItem(at: archiveURL)
        guard let representativeURL = movedEntries.first else { throw ClipboardManagerError.archiveExtractionFailed }
        return representativeURL
    }


    // Attempt to fix ClipboardPortal crashing on Johannes's M2 Ultra MacBook Pro
    func disconnect(closeCode: UInt16 = CloseCode.normal.rawValue) {
        guard self.socket != nil else { return }
        self.socket?.disconnect(closeCode: closeCode) // Disconnect normally
        self.socket?.delegate = nil // Remove delegate reference because it might have crashed the app
        self.socket = nil // Free socket reference to recreate it the next time there is a connection
    }
    deinit {
        self.disconnect(closeCode: CloseCode.normal.rawValue) // Disconnect on deinit of the class
    }
    
    @MainActor
    public func recoverLastReceivedClipboardItem(matching regexString: String) async {
        // Recover last received clipboard item by regex
        guard let regex = try? NSRegularExpression(pattern: regexString, options: []) else { return } // Create regex
        let lastReceivedItemMatchingRegex = self.clipboardHistory.filter { $0.received && regex.firstMatch(in: $0.content.description, options: [], range: NSRange(location: 0, length: $0.content.description.count)) != nil }
        guard let lastReceivedItem = lastReceivedItemMatchingRegex.first else { return } // Get first matching item
        // Copy to clipboard
        await self.onReceivedClipboardContent(lastReceivedItem.content) // Copy to clipboard (and maybe open URL)
    }
}
