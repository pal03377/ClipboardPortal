// swiftc ClipboardPortal/ui/StatusView.swift tests/StatusTests.swift -o /tmp/cp-status && /tmp/cp-status
@main
struct StatusTests {
    static func main() {
        func status(_ presence: Presence? = nil, network: Bool = true, failure: PortalStatus? = nil,
                    userError: Bool = false, connected: Bool = true, receiver: Bool = true) -> PortalStatus {
            PortalStatus.resolve(networkAvailable: network, failure: failure, userError: userError,
                                 connected: connected, hasReceiver: receiver, presence: presence)
        }
        assert(status(.offline).label == "Freund offline")
        assert(status(.offline, network: false, failure: .serverOffline).label == "Offline")
        assert(status(.online, failure: .serverOffline, connected: false).label == "Server offline")
        assert(status(failure: .error).label == "Verbindungsfehler")
        assert(status(userError: true) == .error)
        assert(status(receiver: false) == .missingFriend)
        assert(status(.unavailable) == .unconfirmed)
        assert(status(connected: false) == .checking)
        assert(status() == .checking)
        assert(status(.online).label == nil)
        print("Status tests passed")
    }
}
