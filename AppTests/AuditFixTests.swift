import Testing
import Foundation
@testable import MailToPDF

@MainActor
struct AuditFixTests {
    @Test func attachedMessageIsCollectedAsEml() throws {
        let raw = [
            "From: a@example.com", "To: b@example.com", "Subject: Outer",
            "MIME-Version: 1.0", "Content-Type: multipart/mixed; boundary=\"OUT\"", "",
            "--OUT", "Content-Type: text/plain; charset=utf-8", "", "Hello", "",
            "--OUT", "Content-Type: message/rfc822", "Content-Disposition: attachment", "",
            "From: c@example.com", "Subject: Inner", "Content-Type: text/plain", "", "Inner body", "",
            "--OUT--", "",
        ].joined(separator: "\r\n")
        let message = try EmailParser.parse(data: Data(raw.utf8))
        #expect(message.otherAttachments.count == 1)
        #expect(message.otherAttachments.first?.filename.hasSuffix(".eml") == true)
    }

    @Test func cspMetaGoesAfterDoctypeAndInsideNewHead() {
        let meta = PDFRenderer.insertCSPMeta(into: "<!DOCTYPE html><html><body>x</body></html>")
        #expect(meta.hasPrefix("<!DOCTYPE html><html><head><meta http-equiv"))
        #expect(meta.contains("</head><body>"))
    }

    @Test func cspMetaGoesAfterDoctypeWithoutHtml() {
        let meta = PDFRenderer.insertCSPMeta(into: "<!DOCTYPE html><p>x</p>")
        #expect(meta.hasPrefix("<!DOCTYPE html><meta http-equiv"))
    }

    @Test func cspMetaPrependedWithoutHtmlOrDoctype() {
        #expect(PDFRenderer.insertCSPMeta(into: "<p>x</p>").hasPrefix("<meta http-equiv"))
    }
}
