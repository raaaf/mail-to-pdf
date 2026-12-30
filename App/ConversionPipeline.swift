import Foundation

/// A mail rendered to a temporary PDF, ready to be saved. Free of any UI state so the pipeline can
/// be driven by something other than the popover (e.g. a Shortcuts action).
struct RenderedMail: Sendable {
    var message: EmailMessage
    /// Temporary PDF; moved into place by `save`, removed by `discard` otherwise.
    var pdfURL: URL
    /// Invoice extraction started alongside rendering; it can stall on the LLM, so it is awaited lazily.
    var invoiceTask: Task<InvoiceInfo, Never>
    /// PDF attachments still to write as separate files (all when merging is off, else the unmergeable ones).
    var pdfAttachments: [PDFAttachment]
    /// Non-PDF attachments to write (empty unless "Alle Anhänge sichern" is on).
    var otherAttachments: [MailAttachment]

    /// Awaits the invoice extraction and renders the filename template with it. Cancelling the caller
    /// cancels the extraction, so "Abbrechen" does not wait for the model.
    func suggestedFilename() async -> String {
        let invoice = await withTaskCancellationHandler {
            await invoiceTask.value
        } onCancel: {
            invoiceTask.cancel()
        }
        return FilenameTemplate.render(AppSettings.filenameTemplate, values: FilenameValues(
            date: message.date, merchant: invoice.merchant, amount: invoice.amount,
            subject: message.subject, sender: message.from))
    }

    func discard() {
        invoiceTask.cancel()
        try? FileManager.default.removeItem(at: pdfURL)
    }
}

struct SavedMail: Sendable {
    var url: URL
    /// Attachments dropped as corrupt while parsing.
    var skipped: Int
    /// Attachments that could not be written.
    var failedWrites: Int
    /// Attachment files written next to the PDF.
    var attachments: [URL] = []

    /// German summary of attachments that were dropped as corrupt or failed to write; nil when all went fine.
    var problemMessage: String? {
        var problems: [String] = []
        if skipped > 0 {
            problems.append(skipped == 1
                ? "1 Anhang war beschädigt und wurde nicht gespeichert."
                : "\(skipped) Anhänge waren beschädigt und wurden nicht gespeichert.")
        }
        if failedWrites > 0 {
            problems.append(failedWrites == 1
                ? "1 Anhang konnte nicht gespeichert werden."
                : "\(failedWrites) Anhänge konnten nicht gespeichert werden.")
        }
        return problems.isEmpty ? nil : problems.joined(separator: " ")
    }
}

/// parse -> render -> metadata -> optional merge, then save. Owns the shared `PDFRenderer`.
@MainActor
final class ConversionPipeline {
    private let renderer = PDFRenderer()

    /// Parses and renders `url` to a temporary PDF. Throws `CancellationError` when the task was
    /// cancelled after parsing; the temporary PDF never outlives a throw.
    /// `onParsed` runs right after parsing, so a UI can show the subject while rendering.
    func render(_ url: URL, onParsed: ((EmailMessage) -> Void)? = nil) async throws -> RenderedMail {
        let message = try await Task.detached {
            try EmailParser.parse(fileURL: url)
        }.value
        onParsed?(message)
        try Task.checkCancellation()

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("pdf")
        let invoiceTask = Task { await InvoiceExtractor.extract(from: message) }
        do {
            try await renderer.render(message: message, to: tempURL)

            let merge = AppSettings.mergeAttachments
            let unmerged = try await Task.detached {
                try Self.finalizePDF(at: tempURL, message: message, merge: merge)
            }.value

            return RenderedMail(
                message: message,
                pdfURL: tempURL,
                invoiceTask: invoiceTask,
                pdfAttachments: unmerged,
                otherAttachments: AppSettings.saveAllAttachments ? message.otherAttachments : [])
        } catch {
            invoiceTask.cancel()
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        }
    }

    /// Merges attachment PDFs into the rendered PDF when asked, stamps the metadata and rewrites the
    /// file. Returns the PDF attachments that still need their own file.
    nonisolated private static func finalizePDF(at url: URL, message: EmailMessage, merge: Bool) throws -> [PDFAttachment] {
        var data = try Data(contentsOf: url)
        var separate = message.pdfAttachments
        if merge {
            let result = PDFOutput.merge(main: data, attachments: message.pdfAttachments)
            data = result.merged
            separate = result.unmerged
        }
        data = PDFOutput.applyMetadata(to: data, title: message.subject, author: message.from, date: message.date)
        try data.write(to: url)
        return separate
    }

    /// Moves the rendered PDF to `destination` and writes the attachments next to it.
    func save(_ rendered: RenderedMail, to destination: URL) throws -> SavedMail {
        try savePDF(from: rendered.pdfURL, to: destination)

        let directory = destination.deletingLastPathComponent()
        let baseName = destination.deletingPathExtension().lastPathComponent
        let files = rendered.pdfAttachments.map { ($0.filename, $0.data) }
            + rendered.otherAttachments.map { ($0.filename, $0.data) }
        var failed = 0
        var written: [URL] = []
        for (filename, data) in files {
            // 250 bytes leaves room for the " 2" dedupe suffix below the 255-byte filename limit.
            let name = FilenameSanitizer.cappedFilename(
                "\(baseName) – \(FilenameSanitizer.sanitize(filename))", maxBytes: 250)
            do {
                let url = FileNaming.uniqueURL(for: name, in: directory)
                try FileNaming.writeQuarantined(data, to: url)
                written.append(url)
            } catch {
                failed += 1
            }
        }
        return SavedMail(url: destination, skipped: rendered.message.skippedAttachmentCount, failedWrites: failed, attachments: written)
    }

    /// Moves the rendered PDF into place without ever deleting an existing file first: stages it as a
    /// hidden sibling, then swaps it in atomically (or plain-moves it when the destination is free).
    private func savePDF(from tempURL: URL, to destination: URL) throws {
        let fileManager = FileManager.default
        let staged = destination.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).pdf")
        do {
            try fileManager.moveItem(at: tempURL, to: staged)
            if fileManager.fileExists(atPath: destination.path) {
                _ = try fileManager.replaceItemAt(destination, withItemAt: staged)
            } else {
                try fileManager.moveItem(at: staged, to: destination)
            }
        } catch {
            try? fileManager.removeItem(at: staged)
            throw error
        }
    }
}
