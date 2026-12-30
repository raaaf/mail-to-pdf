import Testing
import Foundation
@testable import MailToPDF

@MainActor
struct AuditBugTests {
    @Test("[save-returns-attachments] save reports the attachment files it wrote next to the PDF")
    func saveReturnsAttachmentFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let pdf = directory.appendingPathComponent("source.pdf")
        try Data("%PDF-1.4".utf8).write(to: pdf)
        let attachment = PDFAttachment(filename: "invoice.pdf", data: Data("%PDF-1.4".utf8))
        let rendered = RenderedMail(
            message: EmailMessage(subject: "S", from: "F", date: nil, htmlBody: nil, plainBody: nil, pdfAttachments: [attachment]),
            pdfURL: pdf,
            invoiceTask: Task { InvoiceInfo(merchant: nil, amount: nil) },
            pdfAttachments: [attachment],
            otherAttachments: [])

        let saved = try ConversionPipeline().save(rendered, to: directory.appendingPathComponent("mail.pdf"))

        #expect(saved.attachments.map(\.lastPathComponent) == ["mail – invoice.pdf"])
    }

    @Test("[invoice-amount-grouped] English and dot-only thousands grouping", arguments: [
        ("Total: EUR 1,234.56", "1234,56 EUR"),
        ("Gesamt 1.234 €", "1234,00 EUR"),
    ])
    func groupedAmounts(body: String, expected: String) {
        let message = EmailMessage(subject: "", from: "", date: nil, htmlBody: nil, plainBody: body, pdfAttachments: [])
        #expect(InvoiceExtractor.extractFallback(from: message).amount == expected)
    }

    @Test("[invoice-amount-not-a-date] a date next to EUR is not an amount", arguments: [
        ("Betrag 12,50 EUR, fällig 01.01.2026 EUR", "12,50 EUR"),
        ("Betrag 12,50 EUR, fällig 01.01.26 EUR", "12,50 EUR"),
        ("Total EUR 12.50, due 2026-01-01 EUR", "12,50 EUR"),
        ("Total EUR 12.50, due 01/01/2026 EUR", "12,50 EUR"),
        ("Stand EUR 01.01.2026, Betrag € 12,50", "12,50 EUR"),
        ("Stand € 2026-01-01, Betrag € 12,50", "12,50 EUR"),
        ("Summe 1.234,56 EUR.", "1234,56 EUR"),
        ("Sum: € 1,234,567.89", "1234567,89 EUR"),
        ("Summe 1234,56 €", "1234,56 EUR"),
    ])
    func datesAreNotAmounts(body: String, expected: String) {
        let message = EmailMessage(subject: "", from: "", date: nil, htmlBody: nil, plainBody: body, pdfAttachments: [])
        #expect(InvoiceExtractor.extractFallback(from: message).amount == expected)
    }

    @Test("[invoice-amount-unit-price] a unit price is never the invoice amount", arguments: [
        "Betrag 12,50 EUR, Preis 1,799 EUR/l",
        "Betrag 12,50 EUR, Arbeitspreis 0,359 EUR/kWh",
        "Betrag 12,50 EUR, Miete 99,00 € pro Monat",
        "Betrag 12,50 EUR, Tarif EUR 45,00 / Stunde",
        "Betrag 12,50 EUR, Faktor 0,359 EUR",
    ])
    func unitPricesAreNotAmounts(body: String) {
        let message = EmailMessage(subject: "", from: "", date: nil, htmlBody: nil, plainBody: body, pdfAttachments: [])
        #expect(InvoiceExtractor.extractFallback(from: message).amount == "12,50 EUR")
    }

    @Test("[cancel-invoice-extraction] cancelling the waiter cancels the invoice task and returns at once")
    func cancelStopsInvoiceExtraction() async {
        let invoiceTask = Task {
            try? await Task.sleep(for: .seconds(5))
            return InvoiceInfo(merchant: nil, amount: nil)
        }
        let rendered = RenderedMail(
            message: EmailMessage(subject: "S", from: "F", date: nil, htmlBody: nil, plainBody: nil, pdfAttachments: []),
            pdfURL: URL(fileURLWithPath: "/tmp/unused.pdf"),
            invoiceTask: invoiceTask, pdfAttachments: [], otherAttachments: [])
        let start = ContinuousClock.now

        let waiter = Task { await rendered.suggestedFilename() }
        waiter.cancel()
        _ = await waiter.value

        #expect(ContinuousClock.now - start < .seconds(2))
    }

    @Test("[intent-dialog-failed-mail] the Shortcuts dialog names mails that were not converted")
    func dialogNamesFailedMails() {
        let dialog = ConvertMailToPDFIntent.dialog(savedFiles: 1, problems: [], failed: ["Rechnung Mai"])
        #expect(dialog == "1 Datei gesichert. Nicht umgewandelt: „Rechnung Mai“.")
    }

    @Test("[queue-chosen-after-cancel] a chosen file is processed while the cancelled drop is still pending")
    func chosenFileAfterCancel() async {
        let chosen = URL(fileURLWithPath: "/tmp/chosen.eml")
        let late = URL(fileURLWithPath: "/tmp/late.eml")
        var calls: [URL] = []
        let model = ConvertModel(processor: { calls.append($0) })

        model.beginReceiving()
        model.cancel()
        model.handleChosen([chosen])
        model.handle([late])
        for _ in 0..<100 where calls.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }

        #expect(calls == [chosen])
    }
}
