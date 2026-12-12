import SwiftUI
import UserNotifications
// Third-party
import KeyboardShortcuts

// Ideas
// - Clipboard portal clears the file on the server after receiving? (To save me some space)
// - A history of previously entered IDs that is then accessible from a drop list to pick an ID again in future? Made more useful with a text entry field to add a note, tag or name to the ID?
// - Support for Windows + Android + iOS + Linux?

// Reasons to use a websocket connection instead of using the Apple Notification Service APNs:
// - APNs was very hard to debug locally with a sandbox
// - The notifications were really unreliable, even with highest priority.
// - Notifications can still be prevented from being delivered because of energy consumption considerations and because of some screen recording software or so (AltTab, Rewind, ...)
// - APNs has a content size limit of around 1000 characters, which is way too low for general clipboard contents
// - Fetching every X seconds was less satisfying. WebSockets are so fast!

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
    private var temporaryFileCleanupTimer: Timer?
    private lazy var startup = AppStartup {
        await SettingsStore.shared.load()
        await UserStore.shared.load()
    }

    func applicationDidFinishLaunching(_ aNotification: Notification) {
        TransferDiagnostics.record("app launched build=\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") ?? "unknown")")
        ClipboardManager.shared.cleanTemporaryFiles()
        let cleanupTimer = Timer(timeInterval: 60 * 60, repeats: true) { _ in
            Task { @MainActor in ClipboardManager.shared.cleanTemporaryFiles() }
        }
        cleanupTimer.tolerance = 5 * 60
        RunLoop.main.add(cleanupTimer, forMode: .common)
        temporaryFileCleanupTimer = cleanupTimer
        Task { await startup.waitUntilReady() }
        // Handle global shortcut for pasting
        KeyboardShortcuts.onKeyDown(for: .sendToFriend) {
            Task { await ClipboardManager.shared.sendClipboardContent() } // Paste clipboard contents
        }
        KeyboardShortcuts.onKeyDown(for: .mediaVolumeDown) {
            Task { await Self.sendMediaCommandIfEnabled(.volumeDown) }
        }
        KeyboardShortcuts.onKeyDown(for: .mediaPreviousTrack) {
            Task { await Self.sendMediaCommandIfEnabled(.previousTrack) }
        }
        KeyboardShortcuts.onKeyDown(for: .mediaPlayPause) {
            Task { await Self.sendMediaCommandIfEnabled(.playPause) }
        }
        KeyboardShortcuts.onKeyDown(for: .mediaNextTrack) {
            Task { await Self.sendMediaCommandIfEnabled(.nextTrack) }
        }
        KeyboardShortcuts.onKeyDown(for: .mediaVolumeUp) {
            Task { await Self.sendMediaCommandIfEnabled(.volumeUp) }
        }
        // Register global internal app notifications to make Clipboard Portal sync of confetti possible :D
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("de.pschwind.Confetti.wasFired"), object: nil, queue: .main) { notification in // User is throwing confetti?
            print("Received global confetti notification")
            Task { await ClipboardManager.shared.sendClipboardContent(.confetti) } // Let the other person participate in the fun by sending the confetti over
        }
    }
    
    public func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false // Disable tabs window tabs
    }

    func applicationWillTerminate(_ notification: Notification) {
        temporaryFileCleanupTimer?.invalidate()
        ClipboardManager.shared.cleanTemporaryFiles(keepingHistory: false)
    }

    @MainActor
    private static func sendMediaCommandIfEnabled(_ command: MediaCommand) async {
        guard SettingsStore.shared.settingsData.mediaControlsEnabled else { return }
        await ClipboardManager.shared.sendClipboardContent(.mediaCommand(command))
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        TransferDiagnostics.record("AppDelegate received URLs count=\(urls.count)")
        // Handle app url e.g. clipboardportal://paste?content=Something
        for url in urls {
            handleIncomingURL(url)
        }
    }

    private func handleIncomingURL(_ url: URL) {
        TransferDiagnostics.record("URL handler invoked action=\(url.host ?? "unknown")")
        Task {
            do {
                let action = try AppLinkAction(url: url)
                // URL events can arrive before the main window's tasks run.
                await startup.waitUntilReady()
                TransferDiagnostics.record("startup ready userLoaded=\(UserStore.shared.user != nil) receiverConfigured=\(!SettingsStore.shared.settingsData.receiverId.isEmpty)")
                guard UserStore.shared.user != nil else {
                    throw AppLinkError.invalid("Could not load your user. Please check Clipboard Portal.")
                }
                switch action {
                case .pasteText(let text):
                    await ClipboardManager.shared.sendClipboardContent(.text(text))
                case .pasteFile(let fileURL, let isCollection):
                    try await sendLinkedFile(fileURL, isCollection: isCollection)
                case .recover(let regex):
                    await ClipboardManager.shared.recoverLastReceivedClipboardItem(matching: regex)
                }
            } catch {
                TransferDiagnostics.record("URL failed: \(error.localizedDescription)")
                ClipboardManager.shared.sendErrorMessage = error.localizedDescription
            }
        }
    }

    private func sendLinkedFile(_ fileURL: URL, isCollection: Bool) async throws {
        TransferDiagnostics.record("linked file readable=\(FileManager.default.isReadableFile(atPath: fileURL.path))")
        var readableURL = fileURL
        // A file URL inside a custom URL scheme carries no sandbox permission.
        // Downloads/already authorized files can be sent directly; otherwise ask
        // macOS for access to this specific file rather than silently failing.
        if !FileManager.default.isReadableFile(atPath: fileURL.path) {
            let panel = NSOpenPanel()
            panel.title = "Allow Clipboard Portal to send this file"
            panel.message = "Select \(fileURL.lastPathComponent) to allow access and send it to your configured friend."
            panel.prompt = "Allow and Send"
            panel.directoryURL = fileURL.deletingLastPathComponent()
            panel.nameFieldStringValue = fileURL.lastPathComponent
            panel.canChooseDirectories = true
            panel.canChooseFiles = true
            panel.allowsMultipleSelection = false
            guard await panel.begin() == .OK, let selectedURL = panel.url else {
                throw AppLinkError.invalid("File not sent: access was not granted.")
            }
            guard selectedURL.standardizedFileURL == fileURL.standardizedFileURL else {
                throw AppLinkError.invalid("File not sent: select the file specified in the link.")
            }
            readableURL = selectedURL
        }
        let scoped = readableURL.startAccessingSecurityScopedResource()
        defer { if scoped { readableURL.stopAccessingSecurityScopedResource() } }
        if isCollection {
            await ClipboardManager.shared.sendClipboardContent(.fileCollection(readableURL, []))
        } else {
            await ClipboardManager.shared.sendClipboardContent(.file(readableURL))
        }
    }

}

// Global variables for the app
class AppGlobals: ObservableObject {
    static let shared = AppGlobals()
    
    @Published @MainActor var pasteShortcutDisabledTemporarily: Bool = false // Disable paste to clipboard-send to be able to paste a receiver ID temporarily
}

@main
struct ClipboardPortalApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject var appGlobals = AppGlobals.shared // Observe changes to change behavior in SwiftUI (enable / disable paste dynamically)
    @StateObject private var userStore = UserStore.shared // Observe user store
    @StateObject private var settingsStore = SettingsStore.shared
    private var updateTimer: Timer?
    
    var body: some Scene {
        Window("Clipboard Portal", id: "main") {
            ContentView()
                .frame(minWidth: 200)
                .background(MainWindowConfigurationView(
                    titleVisibilityThreshold: 300,
                    alwaysOnTopEnabled: settingsStore.settingsData.alwaysOnTopEnabled
                ))
                .task(id: settingsStore.settingsData.receiverId) {
                    ClipboardManager.shared.connection.subscribe()
                }
                .task(id: userStore.user?.id) { // Start new clipboard update check connection for new user
                    ClipboardManager.shared.connection.connect()
                }
            
            /* For later: Hide window and only show button
                .background(Color.clear) // Transparentes Fenster
                .edgesIgnoringSafeArea(.all) // Keine Ränder
                .onAppear {
                    configureWindow()
                }
                .gesture(WindowDragGesture())
             */
        }
        .handlesExternalEvents(matching: ["paste", "recover"]) // Route links to the transfer window.
        .defaultSize(width: 400, height: 260)
        .windowResizability(.contentSize)
        Window("More Settings", id: "more-settings") {
            MoreSettingsView()
                .padding()
        }
        .handlesExternalEvents(matching: [])
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .windowResizability(.contentSize)
        .commands {
            SidebarCommands()
            CommandGroup(replacing: CommandGroupPlacement.newItem) {}
            if !appGlobals.pasteShortcutDisabledTemporarily {
                CommandGroup(replacing: .pasteboard) {
                    Button {
                        Task { await ClipboardManager.shared.sendClipboardContent() }
                    } label: { Text("Paste") }
                        .keyboardShortcut("v", modifiers: [.command])
                }
            }
            CommandGroup(after: .newItem) {
                Button {
                    Task {
                        ClipboardManager.shared.connection.close()
                        await UserStore.shared.delete()
                        await UserStore.shared.load() // Reload user data
                        SettingsStore.shared.settingsData.receiverId = "" // Clear receiving user because that's less confusing
                        try? await SettingsStore.shared.save()
                    }
                } label: { Text("Reset user") }
                Button {
                    ClipboardManager.shared.clearHistory()
                } label: { Text("Clear history") }
            }
        }
    }
    
    // For later
    // /// Konfiguriert das Fenster für fensterlosen Betrieb und "immer on top"
    // private func configureWindow() {
    //     DispatchQueue.main.async {
    //         if let window = NSApplication.shared.windows.first {
    //             window.titleVisibility = .hidden // Titel ausblenden
    //             window.titlebarAppearsTransparent = true // Titelbar transparent machen
    //             window.isOpaque = false // Fensterinhalt transparent
    //             window.backgroundColor = .clear // Hintergrundfarbe auf transparent setzen
    //             window.hasShadow = false // Schatten entfernen
    //             window.styleMask.remove(.resizable) // Größenänderung deaktivieren
    //             window.styleMask.remove(.titled) // Titelbar entfernen
    //             window.isMovableByWindowBackground = true // Bewegung per Hintergrund
    //             window.level = .floating // Fenster immer im Vordergrund
    //         }
    //     }
    // }
}

private struct MainWindowConfigurationView: NSViewRepresentable {
    var titleVisibilityThreshold: CGFloat
    var alwaysOnTopEnabled: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(
            titleVisibilityThreshold: titleVisibilityThreshold,
            alwaysOnTopEnabled: alwaysOnTopEnabled
        )
    }

    func makeNSView(context: Context) -> NSView {
        let coordinator = context.coordinator
        let view = WindowAppearanceView()
        view.onAppearanceChange = { [weak coordinator] view in
            coordinator?.configureWindow(for: view)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.titleVisibilityThreshold = titleVisibilityThreshold
        context.coordinator.alwaysOnTopEnabled = alwaysOnTopEnabled
        DispatchQueue.main.async {
            context.coordinator.configureWindow(for: nsView)
        }
    }

    private final class WindowAppearanceView: NSView {
        var onAppearanceChange: ((NSView) -> Void)?

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                onAppearanceChange?(self)
            }
        }
    }

    final class Coordinator {
        var titleVisibilityThreshold: CGFloat
        var alwaysOnTopEnabled: Bool
        private weak var configuredWindow: NSWindow?
        private var windowObservers: [NSObjectProtocol] = []

        init(titleVisibilityThreshold: CGFloat, alwaysOnTopEnabled: Bool) {
            self.titleVisibilityThreshold = titleVisibilityThreshold
            self.alwaysOnTopEnabled = alwaysOnTopEnabled
        }

        deinit {
            windowObservers.forEach(NotificationCenter.default.removeObserver)
        }

        func configureWindow(for view: NSView) {
            guard let window = view.window else { return }

            if configuredWindow !== window {
                configuredWindow = window
                window.styleMask.insert(.fullSizeContentView)
                window.standardWindowButton(.zoomButton)?.isEnabled = false
                window.standardWindowButton(.zoomButton)?.isHidden = true
                window.collectionBehavior.remove(.fullScreenPrimary)

                windowObservers.forEach(NotificationCenter.default.removeObserver)
                let resizeObserver = NotificationCenter.default.addObserver(
                    forName: NSWindow.didResizeNotification,
                    object: window,
                    queue: .main
                ) { [weak self, weak window] _ in
                    guard let window else { return }
                    self?.updateTitleVisibility(for: window)
                }
                let focusObserver = NotificationCenter.default.addObserver(
                    forName: NSWindow.didResignKeyNotification,
                    object: window,
                    queue: .main
                ) { [weak self, weak window] _ in
                    // Reapply the appearance after SwiftUI updates the inactive title bar.
                    DispatchQueue.main.async {
                        guard let window, self?.configuredWindow === window else { return }
                        self?.updateTitlebarAppearance(for: window)
                    }
                }
                windowObservers = [resizeObserver, focusObserver]
            }

            updateTitlebarAppearance(for: window)
            updateTitleVisibility(for: window)
            updateAlwaysOnTop(for: window)
        }

        private func updateTitlebarAppearance(for window: NSWindow) {
            // Hiding the background through SwiftUI can shift the window when dragging between displays.
            if !window.titlebarAppearsTransparent {
                window.titlebarAppearsTransparent = true
            }
            if window.titlebarSeparatorStyle != .none {
                window.titlebarSeparatorStyle = .none
            }
        }

        private func updateTitleVisibility(for window: NSWindow) {
            let isCompact = window.frame.width < titleVisibilityThreshold
            window.titleVisibility = isCompact ? .hidden : .visible
            window.standardWindowButton(.miniaturizeButton)?.isHidden = isCompact
        }

        private func updateAlwaysOnTop(for window: NSWindow) {
            window.level = alwaysOnTopEnabled ? .floating : .normal
        }
    }
}
