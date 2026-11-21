import Testing
import Foundation
@testable import MailToPDF

// Oracle-mode tests written from the contract before EmailMessage.otherAttachments exists.

// MARK: - Inline message builders

private let crlf = "\r\n"

private let samplePDF = Data("%PDF-1.4\n1 0 obj\n<<>>\nendobj\n%%EOF\n".utf8)
private let sampleJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01])
private let sampleZip = Data([0x50, 0x4B, 0x03, 0x04, 0x14, 0x00, 0x00, 0x00])

private func message(parts: [String]) -> Data {
    var text = [
        "From: a@example.de",
        "Subject: Test",
        "MIME-Version: 1.0",
        "Content-Type: multipart/mixed; boundary=\"b1\"",
        "",
        "",
    ].joined(separator: crlf)
    for part in parts {
        text += "--b1" + crlf + part + crlf
    }
    text += "--b1--" + crlf
    return Data(text.utf8)
}

private func textPart(_ body: String = "Hallo") -> String {
    "Content-Type: text/plain; charset=utf-8" + crlf + crlf + body
}

/// A base64 part. `headers` are full header lines placed between Content-Type and the encoding header.
private func binaryPart(contentType: String, headers: [String], data: Data) -> String {
    ([contentType] + headers + ["Content-Transfer-Encoding: base64", "", data.base64EncodedString()])
        .joined(separator: crlf)
}

private func attachmentPart(
    contentType: String,
    filename: String?,
    data: Data = sampleZip
) -> String {
    let disposition = filename.map { "Content-Disposition: attachment; filename=\"\($0)\"" }
        ?? "Content-Disposition: attachment"
    return binaryPart(contentType: "Content-Type: \(contentType)", headers: [disposition], data: data)
}

@Suite("Other attachments")
struct AttachmentCollectionTests {

    @Test("[att-image] an attached image is collected with filename, MIME type and decoded bytes")
    func imageAttachmentCollected() throws {
        let raw = message(parts: [
            textPart(),
            attachmentPart(contentType: "image/jpeg", filename: "foto.jpg", data: sampleJPEG),
        ])
        let parsed = try EmailParser.parse(data: raw)
        let attachment = try #require(parsed.otherAttachments.first)
        #expect(parsed.otherAttachments.count == 1)
        #expect(attachment.filename == "foto.jpg")
        #expect(attachment.mimeType == "image/jpeg")
        #expect(attachment.data == sampleJPEG)
    }

    @Test("[att-html-attachment] an attached text/html file is an attachment, not the HTML body")
    func htmlAttachmentIsNotBody() throws {
        let html = "<p>Beleg</p>"
        let htmlPart = [
            "Content-Type: text/html; charset=utf-8",
            "Content-Disposition: attachment; filename=\"receipt.html\"",
            "",
            html,
        ].joined(separator: crlf)
        let parsed = try EmailParser.parse(data: message(parts: [textPart(), htmlPart]))
        let attachment = try #require(parsed.otherAttachments.first)
        #expect(attachment.filename == "receipt.html")
        #expect(parsed.htmlBody == nil)
    }

    @Test("[att-inline-disposition] a Content-ID part with Content-Disposition inline is not an attachment")
    func inlineDispositionExcluded() throws {
        let inline = binaryPart(
            contentType: "Content-Type: image/png",
            headers: ["Content-ID: <logo@x>", "Content-Disposition: inline; filename=\"logo.png\""],
            data: sampleJPEG
        )
        let parsed = try EmailParser.parse(data: message(parts: [textPart(), inline]))
        #expect(parsed.otherAttachments.isEmpty)
    }

    @Test("[att-inline-no-disposition] a Content-ID part without any disposition is not an attachment")
    func inlineWithoutDispositionExcluded() throws {
        let inline = binaryPart(
            contentType: "Content-Type: image/png",
            headers: ["Content-ID: <logo@x>"],
            data: sampleJPEG
        )
        let parsed = try EmailParser.parse(data: message(parts: [textPart(), inline]))
        #expect(parsed.otherAttachments.isEmpty)
    }

    @Test("[att-smime-pkcs7] application/pkcs7-signature is not an attachment")
    func pkcs7SignatureExcluded() throws {
        let part = attachmentPart(contentType: "application/pkcs7-signature", filename: "smime.p7s")
        let parsed = try EmailParser.parse(data: message(parts: [textPart(), part]))
        #expect(parsed.otherAttachments.isEmpty)
    }

    @Test("[att-smime-x-pkcs7] application/x-pkcs7-signature is not an attachment")
    func xPkcs7SignatureExcluded() throws {
        let part = attachmentPart(contentType: "application/x-pkcs7-signature", filename: "sig.bin")
        let parsed = try EmailParser.parse(data: message(parts: [textPart(), part]))
        #expect(parsed.otherAttachments.isEmpty)
    }

    @Test("[att-smime-p7s-name] a .p7s filename is not an attachment even with a generic MIME type")
    func p7sFilenameExcluded() throws {
        let part = attachmentPart(contentType: "application/octet-stream", filename: "smime.p7s")
        let parsed = try EmailParser.parse(data: message(parts: [textPart(), part]))
        #expect(parsed.otherAttachments.isEmpty)
    }

    @Test("[att-pdf-not-duplicated] a PDF attachment is only in pdfAttachments; the text body is in neither list")
    func pdfNotDuplicated() throws {
        let part = attachmentPart(contentType: "application/pdf", filename: "rechnung.pdf", data: samplePDF)
        let parsed = try EmailParser.parse(data: message(parts: [textPart(), part]))
        #expect(parsed.pdfAttachments.count == 1)
        #expect(parsed.otherAttachments.isEmpty)
    }

    @Test("[att-no-filename] an attachment without any filename is named \"Anhang\"")
    func missingFilenameFallsBack() throws {
        let part = attachmentPart(contentType: "application/zip", filename: nil)
        let parsed = try EmailParser.parse(data: message(parts: [textPart(), part]))
        #expect(parsed.otherAttachments.first?.filename == "Anhang")
    }

    @Test("[att-filename-sanitized] a slash in the attachment filename becomes a hyphen")
    func filenameSanitized() throws {
        let part = attachmentPart(contentType: "application/zip", filename: "a/b.zip")
        let parsed = try EmailParser.parse(data: message(parts: [textPart(), part]))
        #expect(parsed.otherAttachments.first?.filename == "a-b.zip")
    }
}
