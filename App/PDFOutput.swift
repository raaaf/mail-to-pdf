import CoreServices
import Foundation
import PDFKit

/// Post-processing of the rendered mail PDF: merging attachments into it and stamping metadata.
/// Works on `Data` and is synchronous, so it is unit-tested without any UI.
enum PDFOutput {
    /// Appends the pages of every readable, unlocked attachment to `main`, in order. Attachments
    /// that cannot be read or are password-protected come back in `unmerged`.
    static func merge(main: Data, attachments: [PDFAttachment]) -> (merged: Data, unmerged: [PDFAttachment]) {
        guard let document = PDFDocument(data: main) else { return (main, attachments) }
        var unmerged: [PDFAttachment] = []
        for attachment in attachments {
            guard let source = PDFDocument(data: attachment.data), !source.isLocked, source.pageCount > 0 else {
                unmerged.append(attachment)
                continue
            }
            for index in 0..<source.pageCount {
                guard let page = source.page(at: index)?.copy() as? PDFPage else { continue }
                document.insert(page, at: document.pageCount)
            }
        }
        return (document.dataRepresentation() ?? main, unmerged)
    }

    /// Writes Title, Author, Creator and (when known) CreationDate; returns `data` unchanged if it is not a PDF.
    static func applyMetadata(to data: Data, title: String, author: String, date: Date?) -> Data {
        guard let document = PDFDocument(data: data) else { return data }
        var attributes: [AnyHashable: Any] = [
            PDFDocumentAttribute.titleAttribute: title,
            PDFDocumentAttribute.authorAttribute: author,
            PDFDocumentAttribute.creatorAttribute: "MailToPDF",
        ]
        if let date { attributes[PDFDocumentAttribute.creationDateAttribute] = date }
        document.documentAttributes = attributes
        return document.dataRepresentation() ?? data
    }
}

/// File-system helpers for the output folder.
enum FileNaming {
    /// Appends " 2", " 3", ... before the extension until the filename no longer collides.
    static func uniqueURL(for filename: String, in directory: URL) -> URL {
        let stem = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension
        var candidate = directory.appendingPathComponent(filename)
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let suffixed = ext.isEmpty ? "\(stem) \(counter)" : "\(stem) \(counter).\(ext)"
            candidate = directory.appendingPathComponent(suffixed)
            counter += 1
        }
        return candidate
    }

    /// Writes an attachment and flags it as downloaded (Gatekeeper quarantine), since its content
    /// comes from an email and may be opened by double click.
    static func writeQuarantined(_ data: Data, to url: URL) throws {
        try data.write(to: url)
        var values = URLResourceValues()
        values.quarantineProperties = [
            kLSQuarantineAgentNameKey as String: "MailToPDF",
            kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String,
        ]
        var target = url
        try target.setResourceValues(values)
    }
}
