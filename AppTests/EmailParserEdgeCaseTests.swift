import Testing
import Foundation
@testable import MailToPDF

// MARK: - Inline message builders

private let crlf = "\r\n"

private let pdfBytes = Data("%PDF-1.4\n1 0 obj\n<<>>\nendobj\n%%EOF\n".utf8)
private let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x01])

/// A complete single-part message with raw (possibly non-UTF-8) body bytes.
private func singlePart(
    headers: [String] = [],
    contentType: String,
    transferEncoding: String = "8bit",
    body: Data
) -> Data {
    let head = (["From: a@example.de", "Subject: Test", "MIME-Version: 1.0"]
        + headers
        + ["Content-Type: \(contentType)", "Content-Transfer-Encoding: \(transferEncoding)"])
        .joined(separator: crlf) + crlf + crlf
    return Data(head.utf8) + body
}

/// A multipart message. Each part string carries its own headers, a blank line, and the body.
private func multipart(
    subtype: String = "mixed",
    boundary: String = "b1",
    delimiterSuffix: String = "",
    closed: Bool = true,
    parts: [String]
) -> Data {
    var text = [
        "From: a@example.de",
        "Subject: Test",
        "MIME-Version: 1.0",
        "Content-Type: multipart/\(subtype); boundary=\"\(boundary)\"",
        "",
        "",
    ].joined(separator: crlf)
    for part in parts {
        text += "--\(boundary)\(delimiterSuffix)" + crlf + part + crlf
    }
    if closed { text += "--\(boundary)--" + crlf }
    return Data(text.utf8)
}

private func textPart(_ body: String, subtype: String = "plain") -> String {
    "Content-Type: text/\(subtype); charset=utf-8" + crlf + crlf + body
}

private func pdfPart(
    disposition: String = "Content-Disposition: attachment; filename=\"x.pdf\"",
    data: Data = pdfBytes
) -> String {
    [
        "Content-Type: application/pdf",
        disposition,
        "Content-Transfer-Encoding: base64",
        "",
        data.base64EncodedString(),
    ].joined(separator: crlf)
}

private func trimmed(_ value: String?) -> String? {
    value?.trimmingCharacters(in: .whitespacesAndNewlines)
}

/// Parses a one-PDF message whose attachment carries the given Content-Disposition header.
private func attachmentFilename(disposition: String) throws -> String? {
    let data = multipart(parts: [
        textPart("Hallo"),
        pdfPart(disposition: disposition),
    ])
    return try EmailParser.parse(data: data).pdfAttachments.first?.filename
}

/// Edge cases beyond the fixture-based EmailParserTests: extra charsets, header decoding,
/// PDF attachment validation, nested messages, boundary quirks, inline images, RFC 2231.
@Suite("EmailParser edge cases")
struct EmailParserEdgeCaseTests {

    // MARK: Body charsets

    @Test("[edge-charset-latin9] iso-8859-15 byte 0xA4 decodes to the euro sign")
    func latin9Euro() throws {
        let data = singlePart(
            contentType: "text/plain; charset=iso-8859-15",
            body: Data("Preis: ".utf8) + Data([0xA4])
        )
        let message = try EmailParser.parse(data: data)
        #expect(trimmed(message.plainBody) == "Preis: €")
    }

    @Test("[edge-charset-cp1250] windows-1250 byte 0x9A decodes to s with caron")
    func windows1250Caron() throws {
        let data = singlePart(
            contentType: "text/plain; charset=windows-1250",
            body: Data([0x9A])
        )
        let message = try EmailParser.parse(data: data)
        #expect(trimmed(message.plainBody) == "š")
    }

    @Test("[edge-charset-koi8r] koi8-r bytes decode to Cyrillic")
    func koi8rCyrillic() throws {
        let data = singlePart(
            contentType: "text/plain; charset=koi8-r",
            body: Data([0xF0, 0xD2, 0xC9])
        )
        let message = try EmailParser.parse(data: data)
        #expect(trimmed(message.plainBody) == "При")
    }

    @Test("[edge-base64-nopad] base64 body without trailing padding still decodes")
    func base64WithoutPadding() throws {
        let data = singlePart(
            contentType: "text/plain; charset=utf-8",
            transferEncoding: "base64",
            body: Data("SGFsbG8".utf8)
        )
        let message = try EmailParser.parse(data: data)
        #expect(trimmed(message.plainBody) == "Hallo")
    }

    // MARK: Header decoding

    @Test("[edge-subject-2047-latin9] RFC 2047 Q-encoded iso-8859-15 subject decodes the euro sign")
    func subjectLatin9() throws {
        let raw = "From: a@example.de\r\nSubject: =?iso-8859-15?Q?Preis_=A4?=\r\n\r\nBody"
        let message = try EmailParser.parse(data: Data(raw.utf8))
        #expect(message.subject == "Preis €")
    }

    @Test("[edge-subject-raw-utf8] raw UTF-8 bytes in the subject are not read as Latin-1")
    func subjectRawUTF8() throws {
        let raw = "From: a@example.de\r\nSubject: Grüße\r\n\r\nBody"
        let message = try EmailParser.parse(data: Data(raw.utf8))
        #expect(message.subject == "Grüße")
    }

    @Test("[edge-date-no-seconds] a Date header without seconds parses with its own offset")
    func dateWithoutSeconds() throws {
        let raw = "From: a@example.de\r\nSubject: S\r\nDate: Mon, 3 Nov 2025 14:05 +0100\r\n\r\nBody"
        let message = try EmailParser.parse(data: Data(raw.utf8))
        let date = try #require(message.date)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 3600))
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        #expect(parts.day == 3)
        #expect(parts.hour == 14)
        #expect(parts.minute == 5)
    }

    // MARK: PDF attachment validation

    @Test("[edge-pdf-empty] a declared PDF with an empty body is skipped and counted")
    func emptyPDFSkipped() throws {
        let data = multipart(parts: [
            textPart("Hallo"),
            pdfPart(data: Data()),
        ])
        let message = try EmailParser.parse(data: data)
        #expect(message.pdfAttachments.isEmpty)
        #expect(message.skippedAttachmentCount == 1)
    }

    @Test("[edge-pdf-no-magic] a declared PDF without the %PDF- magic is skipped and counted")
    func nonPDFBytesSkipped() throws {
        let data = multipart(parts: [
            textPart("Hallo"),
            pdfPart(data: Data("MZ this is an executable, not a pdf".utf8)),
        ])
        let message = try EmailParser.parse(data: data)
        #expect(message.pdfAttachments.isEmpty)
        #expect(message.skippedAttachmentCount == 1)
    }

    @Test("[edge-pdf-ext-forced] a valid PDF named .dmg is exposed with a .pdf extension")
    func pdfExtensionForced() throws {
        let name = try attachmentFilename(
            disposition: "Content-Disposition: attachment; filename=\"Rechnung.dmg\""
        )
        #expect(name == "Rechnung.pdf")
    }

    // MARK: Body selection

    @Test("[edge-html-attachment] a text/html attachment is not used as the html body")
    func htmlAttachmentIsNotBody() throws {
        let attachment = [
            "Content-Type: text/html; charset=utf-8",
            "Content-Disposition: attachment; filename=\"receipt.html\"",
            "",
            "<p>receipt</p>",
        ].joined(separator: crlf)
        let data = multipart(parts: [textPart("Plain text"), attachment])
        let message = try EmailParser.parse(data: data)
        #expect(message.htmlBody == nil)
        #expect(trimmed(message.plainBody) == "Plain text")
    }

    // MARK: Nested message/rfc822

    private func innerMessage(bodyParts: [String]) -> String {
        let inner = multipart(boundary: "in", parts: bodyParts)
        return "Content-Type: message/rfc822" + crlf + crlf + String(decoding: inner, as: UTF8.self)
    }

    @Test("[edge-rfc822-pdf] a PDF inside an attached message/rfc822 is extracted")
    func nestedMessagePDFExtracted() throws {
        let nested = innerMessage(bodyParts: [textPart("inner"), pdfPart()])
        let data = multipart(parts: [textPart("outer"), nested])
        let message = try EmailParser.parse(data: data)
        #expect(message.pdfAttachments.count == 1)
    }

    @Test("[edge-rfc822-outer-wins] the outer text body wins over the body of an attached message")
    func outerBodyWinsOverNested() throws {
        let nested = innerMessage(bodyParts: [textPart("<p>inner</p>", subtype: "html")])
        let data = multipart(parts: [textPart("outer text"), nested])
        let message = try EmailParser.parse(data: data)
        #expect(trimmed(message.plainBody) == "outer text")
        #expect(message.htmlBody == nil)
    }

    @Test("[edge-rfc822-inner-fallback] with no outer text body the attached message's body is used")
    func nestedBodyUsedWithoutOuterText() throws {
        let nested = innerMessage(bodyParts: [textPart("inner text")])
        let data = multipart(parts: [nested])
        let message = try EmailParser.parse(data: data)
        #expect(trimmed(message.plainBody) == "inner text")
    }

    // MARK: Boundary quirks

    @Test("[edge-boundary-unclosed] a missing closing boundary still yields the last part")
    func missingClosingBoundary() throws {
        let data = multipart(closed: false, parts: [pdfPart(), textPart("last text")])
        let message = try EmailParser.parse(data: data)
        #expect(trimmed(message.plainBody) == "last text")
    }

    @Test("[edge-boundary-trailing-ws] delimiter lines with trailing spaces or tabs are recognised")
    func boundaryTrailingWhitespace() throws {
        let data = multipart(delimiterSuffix: " \t ", parts: [textPart("Hallo"), pdfPart()])
        let message = try EmailParser.parse(data: data)
        #expect(trimmed(message.plainBody) == "Hallo")
        #expect(message.pdfAttachments.count == 1)
    }

    // MARK: Inline images

    @Test("[edge-inline-part] a Content-ID image part is collected under the id without angle brackets")
    func inlinePartCollected() throws {
        let image = [
            "Content-Type: image/png",
            "Content-ID: <logo@x>",
            "Content-Transfer-Encoding: base64",
            "",
            pngBytes.base64EncodedString(),
        ].joined(separator: crlf)
        let data = multipart(
            subtype: "related",
            parts: [textPart("<img src=\"cid:logo@x\">", subtype: "html"), image]
        )
        let message = try EmailParser.parse(data: data)
        let part = try #require(message.inlineParts["logo@x"])
        #expect(part.mimeType == "image/png")
        #expect(part.data == pngBytes)
    }

    @Test("[edge-cid-resolve] a known cid reference becomes a base64 data URI")
    func knownCidResolved() {
        let html = "<img src=\"cid:logo@x\">"
        let result = EmailParser.resolveInlineImages(
            in: html,
            parts: ["logo@x": InlinePart(mimeType: "image/png", data: pngBytes)]
        )
        #expect(result == "<img src=\"data:image/png;base64,\(pngBytes.base64EncodedString())\">")
    }

    @Test("[edge-cid-unknown] an unknown cid reference is left unchanged")
    func unknownCidKept() {
        let html = "<img src=\"cid:unknown\">"
        let result = EmailParser.resolveInlineImages(
            in: html,
            parts: ["logo@x": InlinePart(mimeType: "image/png", data: pngBytes)]
        )
        #expect(result == html)
    }

    // MARK: RFC 2231 filenames

    @Test("[edge-2231-utf8] filename*=UTF-8'' percent-encoded name is decoded")
    func rfc2231UTF8() throws {
        let name = try attachmentFilename(
            disposition: "Content-Disposition: attachment; filename*=UTF-8''Gr%C3%BC%C3%9Fe.pdf"
        )
        #expect(name == "Grüße.pdf")
    }

    @Test("[edge-2231-precedence] filename* wins over a plain filename parameter")
    func rfc2231BeatsPlainFilename() throws {
        let name = try attachmentFilename(
            disposition: "Content-Disposition: attachment; filename=\"a.pdf\"; filename*=UTF-8''b.pdf"
        )
        #expect(name == "b.pdf")
    }

    @Test("[edge-2231-continuation] filename*0*/filename*1* continuations are joined")
    func rfc2231Continuations() throws {
        let name = try attachmentFilename(
            disposition: "Content-Disposition: attachment; filename*0*=UTF-8''Teil; filename*1*=%20zwei.pdf"
        )
        #expect(name == "Teil zwei.pdf")
    }

    @Test("[edge-2231-latin1] filename*=iso-8859-1'' percent bytes decode with that charset")
    func rfc2231Latin1() throws {
        let name = try attachmentFilename(
            disposition: "Content-Disposition: attachment; filename*=iso-8859-1''%E4.pdf"
        )
        #expect(name == "ä.pdf")
    }
}
