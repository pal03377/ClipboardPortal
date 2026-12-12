import AppKit
import Network
@preconcurrency import Starscream

struct PortalMessage: Decodable {
    let event: String
    let token, challenge, target, senderId, transferId: String?
    let status: Presence?
    let meta: ClipboardContentSendMetadata?
}

@MainActor
final class PortalConnection: WebSocketDelegate {
    private weak var manager: ClipboardManager?
    private let network = NWPathMonitor()
    private var socket: Starscream.WebSocket?
    private var account: String?
    private var lastResponse = Date()
    private var heartbeat: Timer?
    private var retry: Task<Void, Never>?
    private(set) var token: String?
    private(set) var declined = false
    private var target = ""
    private var friends = [String]()

    init(manager: ClipboardManager) {
        self.manager = manager
        network.pathUpdateHandler = { [weak self] path in
            let available = path.status != .unsatisfied
            Task { @MainActor in
                guard let self, self.manager?.networkAvailable != available else { return }
                self.manager?.networkAvailable = available
                self.close()
                if available { self.connect() }
            }
        }
        network.start(queue: .main)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(wake),
            name: NSWorkspace.didWakeNotification, object: nil)
    }

    @objc private func wake() {
        close()
        connect()
    }

    func close() {
        retry?.cancel()
        heartbeat?.invalidate()
        socket?.delegate = nil
        socket?.disconnect()
        socket = nil
        token = nil
        manager?.connected = false
        manager?.connecting = false
        manager?.presence = nil
    }

    func connect() {
        let id = UserStore.shared.user?.id
        if id != account { close() }
        guard let id, socket == nil, manager?.networkAvailable == true else { return }
        account = id
        retry?.cancel()
        manager?.connecting = true
        var request = URLRequest(url: wsServerUrl)
        request.timeoutInterval = 10
        let client = Starscream.WebSocket(request: request)
        socket = client
        client.delegate = self
        client.connect()
        lastResponse = Date()
        heartbeat = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if Date().timeIntervalSince(self.lastResponse) > 12 {
                    self.lost()
                } else if self.token != nil {
                    self.write(["event": "heartbeat"])
                }
            }
        }
    }

    private func lost(_ error: String = "Disconnected from the server.", reason: PortalStatus = .serverOffline) {
        manager?.connectionFailure = reason
        close()
        manager?.receiveErrorMessage = error
        retry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if !Task.isCancelled { self?.connect() }
        }
    }

    private func write(_ message: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        socket?.write(string: String(decoding: data, as: UTF8.self))
    }

    func subscribe(force: Bool = false) {
        let selection = SettingsStore.shared.settingsData.receiverId
        let ids = UserStore.shared.user?.friends.map(\.id) ?? []
        guard force || selection != target || ids != friends else { return }
        if selection != target {
            manager?.presence = nil
            manager?.sendErrorMessage = nil
        }
        target = selection
        friends = ids
        guard token != nil else { return }
        write(["event": "subscribe", "friends": ids, "target": selection])
    }

    func invite() {
        declined = false
        write(["event": "invite"])
    }

    func decline(_ id: String) {
        write(["event": "decline", "senderId": id])
    }

    func acknowledge(_ id: String, receipt: String) {
        write(["event": "receipt", "transferId": id, "receipt": receipt])
    }

    nonisolated func didReceive(event: WebSocketEvent, client: WebSocketClient) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.socket === (client as AnyObject) else { return }
            switch event {
            case .connected:
                if let account = self.account { self.write(["id": account]) }
            case .text(let text):
                do { try self.handle(JSONDecoder().decode(PortalMessage.self, from: Data(text.utf8))) }
                catch { self.lost("Could not verify the connection.", reason: .error) }
            case .disconnected(_, 1008):
                self.lost("Authentication failed.", reason: .error)
            case .cancelled, .disconnected, .error, .peerClosed, .reconnectSuggested(true):
                self.lost()
            default: break
            }
        }
    }

    private func handle(_ message: PortalMessage) throws {
        lastResponse = Date()
        switch message.event {
        case "challenge":
            guard let account, let encoded = message.challenge, let challenge = Data(base64Encoded: encoded) else {
                return lost()
            }
            write(["proof": try loginProof(id: account, challenge: challenge)])
        case "ready":
            guard let token = message.token else { return lost() }
            self.token = token
            manager?.connectionFailure = nil
            manager?.connected = true
            manager?.connecting = false
            manager?.receiveErrorMessage = nil
            subscribe(force: true)
        case "presence":
            guard message.target == target else { return }
            manager?.presence = message.status
            if message.status == .online && manager?.sendErrorMessage == ClipboardManager.offlineError {
                manager?.sendErrorMessage = nil
            }
        case "declined":
            if message.target == target { declined = true }
        case "invite":
            guard let sender = message.senderId, FriendRequest.shared.requestingUserId == nil else { return }
            FriendRequest.shared.showRequest(userId: sender) { [weak self] in self?.subscribe() }
        case "new":
            guard let token else { return }
            Task { await manager?.downloadAndReceiveClipboardContent(serverMessage: message, token: token) }
        case "alive": break
        default: lost("Unexpected response from the server.", reason: .error)
        }
    }
}
