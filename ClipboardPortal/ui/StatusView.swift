import SwiftUI

enum Presence: String, Decodable {
    case online, offline, unavailable
}

enum PortalStatus: Equatable {
    case online, checking, friendOffline, serverOffline, offline, unconfirmed, missingFriend, error

    static func resolve(networkAvailable: Bool, failure: PortalStatus?, userError: Bool,
                        connected: Bool, hasReceiver: Bool, presence: Presence?) -> Self {
        guard networkAvailable else { return .offline }
        if let failure { return failure }
        if userError { return .error }
        guard connected else { return .checking }
        guard hasReceiver else { return .missingFriend }
        switch presence {
        case .online: return .online
        case .offline: return .friendOffline
        case .unavailable: return .unconfirmed
        case nil: return .checking
        }
    }

    var label: String? {
        switch self {
        case .online, .checking: nil
        case .friendOffline: "Freund offline"
        case .serverOffline: "Server offline"
        case .offline: "Offline"
        case .unconfirmed: "Nicht bestätigt"
        case .missingFriend: "Kein Empfänger"
        case .error: "Verbindungsfehler"
        }
    }
}

struct StatusView: View {
    let status: PortalStatus
    var detail: String?

    private var statusText: String {
        status.label ?? (status == .checking ? "Verbinde …" : "Freund online")
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "circlebadge.fill")
            if let label = status.label {
                Text(label)
                    .font(.caption)
                    .lineLimit(1)
            }
        }
        .foregroundStyle(status.label != nil ? Color.red : (status == .checking ? .blue : .green))
        .padding(8)
        .help(detail ?? statusText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(statusText)
    }
}

#Preview {
    VStack(alignment: .leading) {
        StatusView(status: .online)
        StatusView(status: .checking)
        StatusView(status: .offline)
        StatusView(status: .serverOffline)
        StatusView(status: .friendOffline)
        StatusView(status: .error)
    }
}
