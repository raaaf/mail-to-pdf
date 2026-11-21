import AppKit
import Observation
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import os

/// Drives the drop -> parse -> render -> save pipeline and the status shown in ContentView.
@MainActor
@Observable
final class ConvertModel {
    enum State: Equatable {
        case idle
        case converting(String)
        case saving(preview: NSImage, pages: Int)
        case done(String)
        case cancelled
        case failed(String)

        /// The preview image is compared by reference: it is only ever produced once per render,
        /// so identity is a sufficient (and cheap) equality check for the SwiftUI diffing this feeds.
        static func == (lhs: State, rhs: State) -> Bool {
            switch (lhs, rhs) {
            case (.idle, .idle), (.cancelled, .cancelled):
                return true
            case (.converting(let a), .converting(let b)), (.done(let a), .done(let b)), (.failed(let a), .failed(let b)):
                return a == b
            case (.saving(let imageA, let pagesA), .saving(let imageB, let pagesB)):
                return imageA === imageB && pagesA == pagesB
            default:
                return false
            }
        }

        /// Icon/title for the states that render as a simple result card. `nil` for
        /// `.idle` and `.saving`, which the views render themselves (drop prompt / preview card).
        struct Display {
            let symbol: String
            let title: String
        }

        var display: Display? {
            switch self {
            case .converting: Display(symbol: "envelope.open", title: "Wird verarbeitet…")
            case .done: Display(symbol: "checkmark.circle.fill", title: "Gespeichert")
            case .cancelled: Display(symbol: "minus.circle.fill", title: "Abgebrochen")
            case .failed: Display(symbol: "xmark.circle.fill", title: "Fehlgeschlagen")
            case .idle, .saving: nil
            }
        }
    }

    /// Per-mail result, delivered synchronously so no outcome is lost when several mails finish
    /// back to back (state observation only sees the last state).
    enum Outcome {
        case saved(URL, problem: String?)
        case failed(String)
    }

    var state: State = .idle
    /// Called once per processed mail, right where `state` becomes `.done` / `.failed`.
    var onOutcome: (@MainActor (Outcome) -> Void)?
    /// The file written by the most recent successful save; set right before `state` becomes `.done`.
    private(set) var lastSavedURL: URL?

    private let pipeline = ConversionPipeline()
    private let logger = Logger(subsystem: "de.rafaelalex.MailToPDF", category: "convert")
    private var resetTask: Task<Void, Never>?
    private var processingTask: Task<Void, Never>?
    private var pendingURLs: [URL] = []
    private var isProcessing = false
    /// True while `state` is the "E-Mail wird gelesen…" placeholder set by `beginReceiving`.
    private var isReceivingPlaceholder = false
    /// Set when the user cancelled while receiving: the late delivery of that drop is discarded.
    private var discardNextDrop = false
    /// Test seam: replaces the real parse/render/save pipeline for one URL.
    private let processor: (@MainActor (URL) async -> Void)?

    init(processor: (@MainActor (URL) async -> Void)? = nil) {
        self.processor = processor
    }

    /// Reports an error that happened before any file could be parsed (e.g. drag source access).
    /// Ignored while a conversion is processing, so it cannot overwrite that conversion's state.
    func fail(_ message: String) {
        guard !isProcessing else { return }
        if discardNextDrop {
            discardNextDrop = false
            return
        }
        isReceivingPlaceholder = false
        state = .failed(message)
    }

    /// Resets a "failed" state back to idle, e.g. when the user taps the drop shelf's failed
    /// card to dismiss it. A no-op in any other state.
    func dismissFailure() {
        if case .failed = state { state = .idle }
    }

    /// Re-subscribes after every change, since `withObservationTracking` fires its `onChange`
    /// closure only once per registration. Fires once per state change; `action` runs on the
    /// MainActor.
    func onStateChange(perform action: @escaping @MainActor () -> Void) {
        withObservationTracking {
            _ = state
        } onChange: { [weak self] in
            Task { @MainActor in
                action()
                self?.onStateChange(perform: action)
            }
        }
    }

    /// Shows "converting" feedback the instant a drop is accepted, before `handle(_:)` even runs:
    /// the Mail import path (AppleScript) can take 0.5-2s before it has URLs to hand to `handle`,
    /// and without this placeholder state a UI observing `state` would still see `.idle` during
    /// that gap. `handle`'s own `.converting(url.lastPathComponent)` overwrites the placeholder
    /// name once real processing starts; a no-op unless still idle, so it never clobbers an
    /// already-running conversion.
    func beginReceiving() {
        discardNextDrop = false
        guard case .idle = state else { return }
        state = .converting("E-Mail wird gelesen…")
        isReceivingPlaceholder = true
    }

    /// Processes each dropped file sequentially, showing one save panel per email.
    /// Queues drops that arrive while a conversion is already in flight instead of
    /// running them concurrently against the shared renderer.
    func handle(_ urls: [URL]) {
        isReceivingPlaceholder = false
        if discardNextDrop {
            discardNextDrop = false
            urls.forEach(cleanUpIfMailDrop)
            return
        }
        pendingURLs.append(contentsOf: urls)
        startProcessing()
    }

    /// Runs the queue; once the loop ends (also after a cancel) it restarts if drops arrived meanwhile.
    private func startProcessing() {
        guard !isProcessing, !pendingURLs.isEmpty else { return }
        isProcessing = true
        processingTask = Task {
            while !pendingURLs.isEmpty && !Task.isCancelled {
                let url = pendingURLs.removeFirst()
                if let processor {
                    await processor(url)
                } else {
                    await process(url)
                }
            }
            isProcessing = false
            processingTask = nil
            startProcessing()
        }
    }

    /// Cancels the current queue: drops any not-yet-started files (cleaning up Mail temp files) and
    /// stops the in-flight conversion at the next safe checkpoint. While still receiving a drop
    /// (nothing queued or running yet), shows "cancelled" and discards that drop when it arrives.
    func cancel() {
        let dropped = pendingURLs
        pendingURLs.removeAll()
        dropped.forEach(cleanUpIfMailDrop)
        processingTask?.cancel()
        if !isProcessing, isReceivingPlaceholder {
            isReceivingPlaceholder = false
            discardNextDrop = true
            state = .cancelled
            scheduleReset(after: 3)
        }
    }

    /// Cancels any pending auto-reset-to-idle and schedules a new one after `seconds`.
    private func scheduleReset(after seconds: Double) {
        resetTask?.cancel()
        resetTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            state = .idle
        }
    }

    private func process(_ url: URL) async {
        resetTask?.cancel()
        resetTask = nil
        state = .converting(url.lastPathComponent)
        var rendered: RenderedMail?
        // Cleans up the temporary PDF on every path; a no-op once `save` moved it into place.
        defer { rendered?.discard() }
        do {
            rendered = try await pipeline.render(url) { [weak self] message in
                self?.state = .converting(message.subject.isEmpty ? url.lastPathComponent : message.subject)
            }
            guard let mail = rendered, !Task.isCancelled else {
                cancelProcessing(url)
                return
            }

            let destination: URL
            if let folder = AppSettings.outputFolder {
                destination = FileNaming.uniqueURL(for: await mail.suggestedFilename(), in: folder)
            } else {
                let preview = await Task.detached { Self.makePreview(url: mail.pdfURL) }.value
                    .flatMap { result in NSImage(data: result.thumbnailData).map { ($0, result.pages) } }
                if let preview {
                    state = .saving(preview: preview.0, pages: preview.1)
                    // Lets already-enqueued MainActor observers (the drop shelf's hide-on-.saving
                    // handler) actually run before `presentSavePanel` below blocks the MainActor
                    // inside `runModal()`; without this hop the shelf stays visible for the panel's
                    // entire lifetime.
                    await Task.yield()
                }
                let panel = NSSavePanel()
                panel.allowedContentTypes = [.pdf]
                panel.nameFieldStringValue = await mail.suggestedFilename()
                guard presentSavePanel(panel) == .OK, let chosen = panel.url else {
                    cancelProcessing(url)
                    return
                }
                destination = chosen
            }

            let saved = try pipeline.save(mail, to: destination)
            lastSavedURL = saved.url
            if let problem = saved.problemMessage {
                state = .failed(problem)
                onOutcome?(.saved(saved.url, problem: problem))
            } else {
                state = .done(saved.url.lastPathComponent)
                onOutcome?(.saved(saved.url, problem: nil))
                scheduleReset(after: 3)
            }
            cleanUpIfMailDrop(url)
        } catch is CancellationError {
            cancelProcessing(url)
        } catch {
            logger.error("Failed to convert \(url.lastPathComponent): \(String(describing: error))")
            let message = "Die E-Mail konnte nicht verarbeitet werden. Prüfe die Datei oder versuche es erneut."
            state = .failed(message)
            onOutcome?(.failed(message))
            cleanUpIfMailDrop(url)
        }
    }

    private func cancelProcessing(_ url: URL) {
        state = .cancelled
        scheduleReset(after: 3)
        cleanUpIfMailDrop(url)
    }

    /// Removes Mail's temporary drop file (and its parent directory, if now empty) after processing.
    /// Only touches files under a parent directory named "MailToPDF-…" inside the temp directory,
    /// so files dropped directly from Finder are never deleted.
    private func cleanUpIfMailDrop(_ url: URL) {
        let parent = url.deletingLastPathComponent()
        guard parent.deletingLastPathComponent().standardizedFileURL == FileManager.default.temporaryDirectory.standardizedFileURL,
              parent.lastPathComponent.hasPrefix("MailToPDF-") else { return }
        try? FileManager.default.removeItem(at: url)
        if let remaining = try? FileManager.default.contentsOfDirectory(atPath: parent.path), remaining.isEmpty {
            try? FileManager.default.removeItem(at: parent)
        }
    }

    /// Renders a small page-1 thumbnail plus the total page count, for the "saving" preview card
    /// shown in the popover/shelf. Returns nil if the PDF can't be opened; the pipeline still
    /// proceeds straight to the save panel in that case.
    /// Does synchronous disk I/O, so it's `nonisolated` and meant to be called off the main actor
    /// (e.g. via `Task.detached`); the thumbnail comes back as `Data` rather than `NSImage`, which
    /// isn't `Sendable`, and is turned back into an image on the main actor by the caller.
    nonisolated static func makePreview(url: URL) -> (thumbnailData: Data, pages: Int)? {
        guard let document = PDFDocument(url: url), let page = document.page(at: 0) else { return nil }
        let thumbnail = page.thumbnail(of: NSSize(width: 220, height: 300), for: .mediaBox)
        guard let thumbnailData = thumbnail.tiffRepresentation else { return nil }
        return (thumbnailData, document.pageCount)
    }

    /// Shared "Seite 1 von N" caption used by the in-window preview card, with the singular
    /// special case for a 1-page document.
    static func pageCountLabel(_ pages: Int) -> String {
        pages == 1 ? "Seite 1 von 1" : "Seite 1 von \(pages)"
    }

    /// Shared "slide out of the envelope" insertion transition for the preview card, used by both
    /// ContentView's in-popover preview and DropShelfController's shelf preview.
    static func previewTransition(reduceMotion: Bool) -> AnyTransition {
        guard !reduceMotion else { return .identity }
        return .asymmetric(
            insertion: .move(edge: .bottom).combined(with: .scale(scale: 0.85)).combined(with: .opacity),
            removal: .opacity
        )
    }

    /// Shows the save panel as a plain modal, centered on screen. The app is menubar-only, so
    /// there's no app window to attach a sheet to (that would pin the panel under the menubar
    /// icon instead of centering it).
    private func presentSavePanel(_ panel: NSSavePanel) -> NSApplication.ModalResponse {
        NSApp.activate(ignoringOtherApps: true)
        return panel.runModal()
    }

    /// Renders the filename template for `message`; the default template gives
    /// "<date> <merchant> <amount>.pdf" with the subject standing in for a missing amount.
    func suggestedFilename(
        for message: EmailMessage,
        invoice: InvoiceInfo = InvoiceInfo(merchant: nil, amount: nil),
        template: String = FilenameTemplate.defaultTemplate
    ) -> String {
        FilenameTemplate.render(template, values: FilenameValues(
            date: message.date, merchant: invoice.merchant, amount: invoice.amount,
            subject: message.subject, sender: message.from))
    }
}
