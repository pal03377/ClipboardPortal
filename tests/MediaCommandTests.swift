// swiftc ClipboardPortal/MediaCommand.swift tests/MediaCommandTests.swift -o /tmp/cp-media && /tmp/cp-media
import AppKit

@main
struct MediaCommandTests {
    static func main() {
        for command in MediaCommand.allCases {
            var events = [CGEvent]()
            let volume = command == .volumeUp || command == .volumeDown
            let blocked = command.sendToOperatingSystem(
                adjustVolume: { _ in assert(volume); return false },
                canPost: { false },
                post: { events.append($0) }
            )
            assert(blocked == (volume ? .volume : .permission))
            assert(events.isEmpty)

            if volume {
                var adjustment: Float32 = 0
                let direct = command.sendToOperatingSystem(
                    adjustVolume: { adjustment = $0; return true },
                    canPost: { fatalError("Direct volume adjustment needs no event access") },
                    post: { events.append($0) }
                )
                assert(direct == .ok && events.isEmpty)
                assert(adjustment == (command == .volumeUp ? 0.0625 : -0.0625))
            }

            let allowed = command.sendToOperatingSystem(
                adjustVolume: { _ in false },
                canPost: { true },
                post: { events.append($0) }
            )
            assert(allowed == .ok && events.count == 2)
            assert(events.map { (NSEvent(cgEvent: $0)!.data1 >> 8) & 0xff } == [10, 11])
        }
        print("Media command tests passed")
    }
}
