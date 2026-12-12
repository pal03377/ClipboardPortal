import Foundation
import SwiftUI

// Settings model
struct SettingsData: Codable {
    var receiverId: String
    var notificationsEnabled: Bool
    var errorSoundEnabled = true
    var sendSoundEnabled: Bool
    var receiveSoundEnabled: Bool
    var mediaControlsEnabled: Bool
    var alwaysOnTopEnabled: Bool
    var sentItemsCount: Int
    var receivedItemsCount: Int
    var totalTransferredBytes: Int

    enum CodingKeys: String, CodingKey {
        case receiverId
        case notificationsEnabled
        case errorSoundEnabled
        case sendSoundEnabled
        case receiveSoundEnabled
        case mediaControlsEnabled
        case alwaysOnTopEnabled
        case sentItemsCount
        case receivedItemsCount
        case totalTransferredBytes
    }

    init(
        receiverId: String,
        notificationsEnabled: Bool,
        sendSoundEnabled: Bool,
        receiveSoundEnabled: Bool,
        mediaControlsEnabled: Bool = false,
        alwaysOnTopEnabled: Bool = false,
        sentItemsCount: Int = 0,
        receivedItemsCount: Int = 0,
        totalTransferredBytes: Int = 0
    ) {
        self.receiverId = receiverId
        self.notificationsEnabled = notificationsEnabled
        self.sendSoundEnabled = sendSoundEnabled
        self.receiveSoundEnabled = receiveSoundEnabled
        self.mediaControlsEnabled = mediaControlsEnabled
        self.alwaysOnTopEnabled = alwaysOnTopEnabled
        self.sentItemsCount = sentItemsCount
        self.receivedItemsCount = receivedItemsCount
        self.totalTransferredBytes = totalTransferredBytes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.receiverId = try container.decode(String.self, forKey: .receiverId)
        self.notificationsEnabled = try container.decode(Bool.self, forKey: .notificationsEnabled)
        errorSoundEnabled = try container.decodeIfPresent(Bool.self, forKey: .errorSoundEnabled) ?? true
        self.sendSoundEnabled = try container.decode(Bool.self, forKey: .sendSoundEnabled)
        self.receiveSoundEnabled = try container.decode(Bool.self, forKey: .receiveSoundEnabled)
        self.mediaControlsEnabled = try container.decodeIfPresent(Bool.self, forKey: .mediaControlsEnabled) ?? false
        self.alwaysOnTopEnabled = try container.decodeIfPresent(Bool.self, forKey: .alwaysOnTopEnabled) ?? false
        self.sentItemsCount = try container.decodeIfPresent(Int.self, forKey: .sentItemsCount) ?? 0
        self.receivedItemsCount = try container.decodeIfPresent(Int.self, forKey: .receivedItemsCount) ?? 0
        self.totalTransferredBytes = try container.decodeIfPresent(Int.self, forKey: .totalTransferredBytes) ?? 0
    }
}

// Store the settings locally
@MainActor
class SettingsStore: ObservableObject {
    static let shared = SettingsStore()

    static let defaultSettingsData = SettingsData(receiverId: "", notificationsEnabled: false, sendSoundEnabled: false, receiveSoundEnabled: false)
    @Published var settingsData = defaultSettingsData

    // Helper function to get the file path for the user data
    private static func fileURL() throws -> URL { // e.g. file:///Users/paul/Library/Containers/de.pschwind.ClipboardPortal/Data/Library/Application%20Support/settings.data
        try FileManager.default.url(for: .applicationSupportDirectory, // Store data in file:///Users/paul/Library/Containers/de.pschwind.ClipboardPortal/Data/Library/Application%20Support
                                    in: .userDomainMask,
                                    appropriateFor: nil,
                                    create: false)
            .appendingPathComponent("settings.data")
    }

    // Load settings from storage
    func load() async {
        do {
            let fileURL = try Self.fileURL()
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                TransferDiagnostics.record("settings file missing")
                return
            }
            let data = try Data(contentsOf: fileURL)
            self.settingsData = try JSONDecoder().decode(SettingsData.self, from: data)
            TransferDiagnostics.record("settings loaded receiverConfigured=\(!settingsData.receiverId.isEmpty)")
        } catch {
            TransferDiagnostics.record("settings load failed: \(error)")
        }
    }

    // Helper function to save the receiver ID locally
    func save() async throws {
        let data = try JSONEncoder().encode(settingsData) // JSON-encode user data
        let outfile = try Self.fileURL() // Get filepath e.g. file:///Users/paul/Library/Containers/de.pschwind.ClipboardPortal/Data/Library/Application%20Support/settings.data
        try data.write(to: outfile) // Write user data to file
    }

    func registerSentTransfer(byteCount: Int) {
        settingsData.sentItemsCount += 1
        settingsData.totalTransferredBytes += max(0, byteCount)
        Task {
            do { try await self.save() }
            catch { print("Failed to save counters: \(error)") }
        }
    }

    func registerReceivedTransfer(byteCount: Int) {
        settingsData.receivedItemsCount += 1
        settingsData.totalTransferredBytes += max(0, byteCount)
        Task {
            do { try await self.save() }
            catch { print("Failed to save counters: \(error)") }
        }
    }
}
