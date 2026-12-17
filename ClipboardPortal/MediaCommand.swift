import AppKit
import AudioToolbox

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

    enum Outcome: String {
        case ok, permission, volume, failed
    }

    func sendToOperatingSystem(
        adjustVolume: (Float32) -> Bool = OutputVolume.adjust,
        canPost: () -> Bool = { CGPreflightPostEventAccess() },
        post: (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) }
    ) -> Outcome {
        switch self {
        case .volumeUp, .volumeDown:
            let step: Float32 = 1.0 / 16
            if adjustVolume(self == .volumeUp ? step : -step) { return .ok }
            // Keep the key fallback for devices handled by third-party audio utilities.
            guard canPost() else { return .volume }
        case .previousTrack, .playPause, .nextTrack:
            guard canPost() else { return .permission }
        }
        guard let down = mediaKey(isKeyDown: true), let up = mediaKey(isKeyDown: false) else {
            return .failed
        }
        post(down)
        post(up)
        return .ok
    }

    private func mediaKey(isKeyDown: Bool) -> CGEvent? {
        let keyState = isKeyDown ? 0xA : 0xB
        let data1 = (mediaKeyCode << 16) | (keyState << 8)
        return NSEvent.otherEvent(
            with: .systemDefined,
            location: .zero,
            modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(isKeyDown ? 0xA00 : 0xB00)),
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            subtype: 8,
            data1: data1,
            data2: -1
        )?.cgEvent
    }
}

private enum OutputVolume {
    static func adjust(by delta: Float32) -> Bool {
        var output = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout.size(ofValue: device))
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &output,
                                         0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return false }

        var volume = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Float32 = 0
        size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(device, &volume, 0, nil, &size, &value) == noErr,
              value.isFinite else { return false }
        value = min(1, max(0, value + delta))
        return AudioObjectSetPropertyData(device, &volume, 0, nil, size, &value) == noErr
    }
}
