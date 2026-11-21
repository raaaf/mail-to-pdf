import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Transparent overlay that accepts a dragged Mail message (AppleScript selection export, with
/// file promise as a fallback for other apps/OS versions) or a Finder `.eml` file.
struct MailDropView: NSViewRepresentable {
    var onTargeted: (Bool) -> Void
    var onFiles: ([URL]) -> Void
    var onError: ((String) -> Void)? = nil
    var onDropStarted: (() -> Void)? = nil

    func makeNSView(context: Context) -> DropTargetView {
        let view = DropTargetView()
        view.onTargeted = onTargeted
        view.onFiles = onFiles
        view.onError = onError
        view.onDropStarted = onDropStarted
        return view
    }

    func updateNSView(_ nsView: DropTargetView, context: Context) {
        nsView.onTargeted = onTargeted
        nsView.onFiles = onFiles
        nsView.onError = onError
        nsView.onDropStarted = onDropStarted
    }
}

/// Thread-safe collection point for URLs produced by multiple file-promise completion callbacks,
/// which arrive on `promiseQueue` (a background queue), not the main actor.
private final class ReceivedURLBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [URL] = []

    func append(_ url: URL) {
        lock.lock()
        storage.append(url)
        lock.unlock()
    }

    var urls: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

@MainActor
final class DropTargetView: NSView {
    /// Mail.app puts this type (and no file promise) on the drag pasteboard for its own messages.
    static let mailMessageTransferType = NSPasteboard.PasteboardType("com.apple.mail.PasteboardTypeMessageTransfer")

    var onTargeted: ((Bool) -> Void)?
    var onFiles: (([URL]) -> Void)?
    var onError: ((String) -> Void)?
    /// Fired synchronously as soon as a drop is accepted, before any async work (AppleScript,
    /// file-promise receiving) starts. Lets observers show "receiving" feedback immediately,
    /// instead of only once `onFiles`/`onError` eventually fires seconds later.
    var onDropStarted: (() -> Void)?

    /// Dedicated queue for `NSFilePromiseReceiver` completion work, per Apple's guidance.
    private let promiseQueue = OperationQueue()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerDragTypes()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        registerDragTypes()
    }

    private func registerDragTypes() {
        let promiseTypes = NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
        registerForDraggedTypes(promiseTypes + [.fileURL, Self.mailMessageTransferType])
    }

    // Let mouse events (e.g. the "Datei auswählen…" button) pass through to the SwiftUI content
    // below. AppKit resolves drag-and-drop destinations via registeredDraggedTypes, not hitTest,
    // so this view still receives drag callbacks even though it is invisible to click hit testing.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let accept = isAcceptable(sender)
        onTargeted?(accept)
        return accept ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onTargeted?(false)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        onTargeted?(false)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onTargeted?(false)
        let pasteboard = sender.draggingPasteboard

        // Mail.app messages: no file promise is offered, only this custom pasteboard type.
        if pasteboard.types?.contains(Self.mailMessageTransferType) == true {
            onDropStarted?()
            receiveMailSelection()
            return true
        }

        guard let objects = pasteboard.readObjects(
            forClasses: [NSFilePromiseReceiver.self, NSURL.self], options: nil
        ), !objects.isEmpty else { return false }

        var directURLs: [URL] = []
        var promiseReceivers: [NSFilePromiseReceiver] = []
        for object in objects {
            if let receiver = object as? NSFilePromiseReceiver {
                promiseReceivers.append(receiver)
            } else if let url = object as? URL, isEML(url) {
                directURLs.append(url)
            }
        }
        guard !directURLs.isEmpty || !promiseReceivers.isEmpty else { return false }

        onDropStarted?()
        if !directURLs.isEmpty {
            onFiles?(directURLs)
        }
        if !promiseReceivers.isEmpty {
            receivePromises(promiseReceivers)
        }
        return true
    }

    // MARK: - Mail.app selection export (AppleScript, see MailSelection)

    /// Converts the messages currently selected in Mail.app (a drag always carries the selection,
    /// so dragging N selected messages converts all N) by exporting off the main actor,
    /// then hopping back to report the result.
    private func receiveMailSelection() {
        Task.detached { [weak self] in
            let outcome = MailSelection.export()
            await MainActor.run {
                guard let self else { return }
                if case .files(let urls) = outcome {
                    self.onFiles?(urls)
                } else if let message = MailSelection.errorMessage(for: outcome) {
                    self.onError?(message)
                }
            }
        }
    }

    // MARK: - File promise receiving (fallback for other apps/OS versions)

    /// Receives every promised file into a fresh temp subdirectory, skipping files that error out,
    /// then hops back to the main actor once all receivers have completed.
    private func receivePromises(_ receivers: [NSFilePromiseReceiver]) {
        let destinationDir = MailSelection.makeTempDirectory()
        let collected = ReceivedURLBox()
        let group = DispatchGroup()
        for receiver in receivers {
            group.enter()
            receiver.receivePromisedFiles(atDestination: destinationDir, options: [:], operationQueue: promiseQueue) { url, error in
                if error == nil { collected.append(url) }
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            // group.notify(queue: .main) guarantees this runs on the main thread; assumeIsolated
            // makes that guarantee visible to the compiler so `self` (a @MainActor type) can be touched.
            MainActor.assumeIsolated {
                guard let self else { return }
                let received = collected.urls
                let emails = received.filter { self.isEML($0) }
                for url in received where !emails.contains(url) {
                    try? FileManager.default.removeItem(at: url)
                }
                if emails.isEmpty {
                    try? FileManager.default.removeItem(at: destinationDir)
                    self.onError?(received.isEmpty ? MailSelection.unreadableFileMessage
                                                   : "Nur E-Mails (.eml) können umgewandelt werden.")
                } else {
                    self.onFiles?(emails)
                }
            }
        }
    }

    /// True if the pasteboard offers a file promise whose declared type is an email message or `.eml`.
    /// Shared by the drop target and the drop shelf's drag detection.
    static func hasEmailFilePromise(_ pasteboard: NSPasteboard) -> Bool {
        guard pasteboard.canReadObject(forClasses: [NSFilePromiseReceiver.self], options: nil),
              let receivers = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil)
                as? [NSFilePromiseReceiver] else { return false }
        return receivers.contains { receiver in
            receiver.fileTypes.contains { type in
                type.lowercased() == "eml" || UTType(type).map {
                    $0.conforms(to: .emailMessage) || $0.preferredFilenameExtension == "eml"
                } == true
            }
        }
    }

    private func isAcceptable(_ sender: NSDraggingInfo) -> Bool {
        let pasteboard = sender.draggingPasteboard
        if pasteboard.types?.contains(Self.mailMessageTransferType) == true {
            return true
        }
        if Self.hasEmailFilePromise(pasteboard) {
            return true
        }
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] {
            return urls.contains { isEML($0) }
        }
        return false
    }

    private func isEML(_ url: URL) -> Bool {
        if url.pathExtension.lowercased() == "eml" { return true }
        if let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType {
            return type.conforms(to: .emailMessage)
        }
        return false
    }
}
