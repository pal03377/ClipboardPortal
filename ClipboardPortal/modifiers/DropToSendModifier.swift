import AppKit
import SwiftUI

struct DropToSendModifier: ViewModifier {
    @State private var targeted = false

    func body(content: Content) -> some View {
        content.overlay {
            FileDropTarget(isTargeted: $targeted)
            if targeted {
                ZStack {
                    Color.blue.opacity(0.4)
                    VStack {
                        Image(systemName: "arrow.up.circle")
                        Text("Drop to send")
                    }
                }
                .allowsHitTesting(false)
            }
        }
    }
}

private struct FileDropTarget: NSViewRepresentable {
    @Binding var isTargeted: Bool

    func makeNSView(context: Context) -> FileDropView {
        let view = FileDropView()
        view.registerForDraggedTypes(NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) } + [.fileURL])
        return view
    }

    func updateNSView(_ view: FileDropView, context: Context) {
        view.setTargeted = { isTargeted = $0 }
    }
}

private final class FileDropView: NSView {
    var setTargeted: (Bool) -> Void = { _ in }

    // AppKit tracks registered drag destinations separately from mouse clicks.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = sender.draggingSourceOperationMask.intersection(.copy)
        setTargeted(!operation.isEmpty)
        return operation
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        setTargeted(false)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        setTargeted(false)
        // AppKit picks the first readable representation of each item.
        let items = sender.draggingPasteboard.readObjects(
            forClasses: [NSFilePromiseReceiver.self, NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) ?? []
        let promises = items.compactMap { $0 as? NSFilePromiseReceiver }
        var urls = items.compactMap { $0 as? URL }
        guard !promises.isEmpty else {
            guard !urls.isEmpty else { return false }
            Task { await ClipboardManager.shared.sendFileSystemItems(urls) }
            return true
        }

        // All promises in one drag must share a destination. Keep the files in
        // temporary storage so the sent-history entry can be copied or resent.
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        } catch {
            ClipboardManager.shared.sendErrorMessage = error.localizedDescription
            return false
        }

        var pendingFiles = 0
        var receiveError: Error?
        for promise in promises {
            promise.receivePromisedFiles(atDestination: destination, options: [:], operationQueue: .main) { url, error in
                if let error {
                    receiveError = error
                } else {
                    urls.append(url)
                }
                pendingFiles -= 1
                guard pendingFiles == 0 else { return }
                if let receiveError {
                    try? FileManager.default.removeItem(at: destination)
                    ClipboardManager.shared.sendErrorMessage = receiveError.localizedDescription
                } else {
                    Task { await ClipboardManager.shared.sendFileSystemItems(urls) }
                }
            }
            // Legacy promises can deliver several files. Names become available
            // after requesting the promise, before the main queue runs its callbacks.
            pendingFiles += max(1, promise.fileNames.count)
        }
        return true
    }
}
