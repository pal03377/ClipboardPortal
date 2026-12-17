import SwiftUI
import AppKit
import Combine

struct ContentView: View {
    @StateObject private var userStore = UserStore.shared // Observe user store
    @StateObject private var settingsStore = SettingsStore.shared // Observe settings store
    @StateObject private var clipboardManager = ClipboardManager.shared // Observe changes to clipboard sending / receiving
    @State var isSettingsOpen = false
    @State private var isDropTargeted = false
    @State private var isHoveringWindow = false
    @State private var contentWindow: NSWindow?
    let updateTimer = Timer.publish(every: 4, tolerance: 2, on: .main, in: .common).autoconnect() // Timer to fetch new clipboard contents every Xs
    let hoverFallbackTimer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var showHoverControls: Bool {
        isHoveringWindow || isSettingsOpen
    }

    var body: some View {
        GeometryReader { proxy in
            content(size: proxy.size)
        }
        .frame(minWidth: 200)
        .frame(minHeight: 95) // Cmd+V view plus room for bottom media controls
        .modifier(DropToSendModifier())
        .alert("Allow playback controls?", isPresented: $clipboardManager.showMediaAccessHelp) {
            Button("Open Accessibility Settings") {
                if !CGPreflightPostEventAccess() && !CGRequestPostEventAccess(),
                   let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                    NSWorkspace.shared.open(url)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A friend sent a playback command. To let friends use play, pause and track controls, allow Clipboard Portal under Privacy & Security → Accessibility. Then ask them to try again.")
        }
        .background(WindowReader { window in
            contentWindow = window
        })
        .onReceive(hoverFallbackTimer) { _ in
            updateHoverStateFromMouseLocation()
        }
    }

    private func content(size: CGSize) -> some View {
        let topPadding = size.height < 200 ? 0.0 : 10.0
        let bottomPadding = size.height < 200 ? 2.5 : 10.0

        return ZStack {
            if size.height < 200 {
                mainContent(size: size)
                    .padding(.horizontal, 10)
                    .padding(.top, topPadding)
                    .padding(.bottom, bottomPadding)
                    .padding(.bottom, settingsStore.settingsData.mediaControlsEnabled ? (status.label == nil ? 32 : 60) : 0)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                ScrollView {
                    mainContent(size: size)
                        .padding(.horizontal, 10)
                        .padding(.top, topPadding)
                        .padding(.bottom, bottomPadding)
                        .padding(.bottom, settingsStore.settingsData.mediaControlsEnabled ? (status.label == nil ? 32 : 60) : 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .scrollContentBackground(.hidden) // Transparent background instead of default darker background
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.12)) {
                isHoveringWindow = hovering
            }
        }
        .overlay(alignment: .bottom) {
            if settingsStore.settingsData.mediaControlsEnabled && showHoverControls {
                MediaControlsView(width: size.width) { command in
                    Task { await clipboardManager.sendClipboardContent(.mediaCommand(command)) }
                }
                .padding(.bottom, status.label == nil ? 6 : 32)
                .transition(.opacity)
                .onHover { hovering in
                    if hovering { isHoveringWindow = true }
                }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            HStack(spacing: 0) {
                StatusView(status: status, detail: status == .error
                    ? userStore.userLoadErrorMessage ?? clipboardManager.receiveErrorMessage : nil)
                if showHoverControls {
                    Button {  isSettingsOpen = true } label: {
                        Image(systemName: "gear")
                    }
                    .buttonStyle(PlainButtonStyle())
                    .popover(isPresented: $isSettingsOpen, arrowEdge: .top) {
                        SettingsView().padding()
                    }
                    .focusEffectDisabledMacOS14()
                    .padding(8)
                }
            }
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(Color.gray.opacity(showHoverControls ? 0.25 : 0))
                .clipShape(.rect(topLeadingRadius: 4))
                .onHover { hovering in
                    if hovering { isHoveringWindow = true }
                }
        }
    }

    private var status: PortalStatus {
        PortalStatus.resolve(
            networkAvailable: clipboardManager.networkAvailable,
            failure: clipboardManager.connectionFailure ?? userStore.registrationFailure,
            userError: userStore.userLoadErrorMessage != nil,
            connected: clipboardManager.connected,
            hasReceiver: !settingsStore.settingsData.receiverId.isEmpty,
            presence: clipboardManager.presence
        )
    }

    @ViewBuilder
    private func mainContent(size: CGSize) -> some View {
        VStack {
            CommandVView(onPress: {
                Task { await clipboardManager.sendClipboardContent() }
            }, minHeight: size.height < 200 ? 62 : 120)
            .opacity(clipboardManager.sending ? 0.8 : 1)
            .overlay {
                if clipboardManager.sending { ProgressView() } // Show loading spinner while sending clipboard contents
            }
            FriendRequestView()
            if let error = clipboardManager.sendErrorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("send-error")
                if settingsStore.settingsData.receiverId.isEmpty {
                    Button("Set recipient") { isSettingsOpen = true }
                }
            }
            if size.height >= 260 {
                ClipboardHistoryListView(history: clipboardManager.clipboardHistory) { clipboardContent in
                    // (Re-)Send entry content
                    Task {
                        await clipboardManager.sendClipboardContent( clipboardContent)
                    }
                }
            }
        }
    }

    private func updateHoverStateFromMouseLocation() {
        guard let contentWindow else { return }

        let mouseIsInsideWindow = contentWindow.frame.contains(NSEvent.mouseLocation)
        guard isHoveringWindow != mouseIsInsideWindow else { return }

        withAnimation(.easeInOut(duration: 0.12)) {
            isHoveringWindow = mouseIsInsideWindow
        }
    }
}

private struct WindowReader: NSViewRepresentable {
    var onWindowChange: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            onWindowChange(view.window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            onWindowChange(nsView.window)
        }
    }
}

#Preview {
    return ContentView()
}
