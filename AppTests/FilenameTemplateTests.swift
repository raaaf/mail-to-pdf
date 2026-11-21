import Testing
import Foundation
@testable import MailToPDF

// Oracle-mode tests written from the contract before FilenameTemplate exists.

/// 2026-11-03 at noon UTC: the same calendar day in every realistic local time zone.
private let nov3: Date = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar.date(from: DateComponents(year: 2026, month: 11, day: 3, hour: 12))!
}()

private func values(
    date: Date? = nov3,
    merchant: String? = nil,
    amount: String? = nil,
    subject: String = "",
    sender: String = ""
) -> FilenameValues {
    FilenameValues(date: date, merchant: merchant, amount: amount, subject: subject, sender: sender)
}

private func render(_ template: String, _ values: FilenameValues) -> String {
    FilenameTemplate.render(template, values: values)
}

@Suite("FilenameTemplate")
struct FilenameTemplateTests {

    @Test("[tpl-default] default template renders date, merchant and amount")
    func defaultTemplate() {
        let result = render(
            FilenameTemplate.defaultTemplate,
            values(merchant: "Apple", amount: "29,37 EUR", subject: "Ihre Rechnung")
        )
        #expect(result == "2026-11-03 Apple 29,37 EUR.pdf")
    }

    @Test("[tpl-subject-replaces-amount] a missing amount is replaced by the subject when the template has no {Betreff}")
    func subjectReplacesMissingAmount() {
        let result = render(
            FilenameTemplate.defaultTemplate,
            values(merchant: "Apple", amount: nil, subject: "Ihre Rechnung")
        )
        #expect(result == "2026-11-03 Apple Ihre Rechnung.pdf")
    }

    @Test("[tpl-empty-amount-replaced] an empty-string amount behaves like a nil amount")
    func emptyAmountReplacedBySubject() {
        let result = render(
            FilenameTemplate.defaultTemplate,
            values(merchant: "Apple", amount: "", subject: "Ihre Rechnung")
        )
        #expect(result == "2026-11-03 Apple Ihre Rechnung.pdf")
    }

    @Test("[tpl-no-subject-doubling] a template that already has {Betreff} does not get the subject twice")
    func subjectNotDoubledWhenTemplateHasBetreff() {
        let result = render(
            "{Händler} {Betrag} {Betreff}",
            values(merchant: "Apple", amount: nil, subject: "Hallo")
        )
        #expect(result == "Apple Hallo.pdf")
    }

    @Test("[tpl-empty-subject] an empty subject used as a value becomes \"E-Mail\"")
    func emptySubjectBecomesEmail() {
        let result = render(
            FilenameTemplate.defaultTemplate,
            values(merchant: nil, amount: nil, subject: "")
        )
        #expect(result == "2026-11-03 E-Mail.pdf")
    }

    @Test("[tpl-separator-collapse] an empty token between separators leaves a single separator")
    func emptyTokenCollapsesSeparators() {
        let result = render("{Datum} - {Händler} - {Betreff}", values(merchant: nil, subject: "Hallo"))
        #expect(result == "2026-11-03 - Hallo.pdf")
    }

    @Test("[tpl-trailing-separator] a separator after an empty last token is trimmed")
    func trailingSeparatorTrimmed() {
        let result = render("{Datum} - {Händler}", values(merchant: nil))
        #expect(result == "2026-11-03.pdf")
    }

    @Test("[tpl-nil-date] a nil date leaves {Datum} empty without a leading space")
    func nilDateIsEmpty() {
        let result = render(
            FilenameTemplate.defaultTemplate,
            values(date: nil, merchant: "Apple", amount: "5 EUR")
        )
        #expect(result == "Apple 5 EUR.pdf")
    }

    @Test("[tpl-unknown-token] unknown tokens are removed, literal text stays")
    func unknownTokenRemoved() {
        let result = render("Beleg {Datum} {Foo}", values())
        #expect(result == "Beleg 2026-11-03.pdf")
    }

    @Test("[tpl-sanitize] slash and colon in values become hyphens")
    func valuesSanitized() {
        let result = render("{Betreff}", values(subject: "Rechnung 03/2026: Apple"))
        #expect(result == "Rechnung 03-2026- Apple.pdf")
    }

    @Test("[tpl-sender-display-name] {Absender} uses the display name, not the address")
    func senderDisplayName() {
        let result = render("{Absender}", values(sender: "Anna Muster <anna@x.de>"))
        #expect(result == "Anna Muster.pdf")
    }

    @Test("[tpl-sender-quoted] surrounding quotes of the display name are removed")
    func senderQuotesRemoved() {
        let result = render("{Absender}", values(sender: "\"Anna Muster\" <anna@x.de>"))
        #expect(result == "Anna Muster.pdf")
    }

    @Test("[tpl-sender-bare-address] without a display name {Absender} is the bare address")
    func senderBareAddress() {
        let result = render("{Absender}", values(sender: "anna@x.de"))
        #expect(result == "anna@x.de.pdf")
    }

    @Test("[tpl-cap-subject] subject is cut to 80 characters")
    func subjectCappedAt80() {
        let result = render("{Betreff}", values(subject: String(repeating: "a", count: 100)))
        #expect(result == String(repeating: "a", count: 80) + ".pdf")
    }

    @Test("[tpl-cap-merchant] merchant is cut to 60 characters")
    func merchantCappedAt60() {
        let result = render("{Händler}", values(merchant: String(repeating: "m", count: 100)))
        #expect(result == String(repeating: "m", count: 60) + ".pdf")
    }

    @Test("[tpl-cap-amount] amount is cut to 20 characters")
    func amountCappedAt20() {
        let result = render("{Betrag}", values(amount: String(repeating: "9", count: 50)))
        #expect(result == String(repeating: "9", count: 20) + ".pdf")
    }

    @Test("[tpl-cap-sender] sender is cut to 60 characters")
    func senderCappedAt60() {
        let result = render("{Absender}", values(sender: String(repeating: "s", count: 100)))
        #expect(result == String(repeating: "s", count: 60) + ".pdf")
    }

    @Test("[tpl-all-empty] everything empty falls back to \"E-Mail.pdf\"")
    func allEmptyFallsBack() {
        let result = render("{Händler}", values(merchant: nil))
        #expect(result == "E-Mail.pdf")
    }

    @Test("[tpl-byte-limit] the result stays within 255 UTF-8 bytes and ends in .pdf")
    func resultWithinByteLimit() {
        // 2-byte characters: three capped 80-char tokens alone are 480 bytes.
        let long = String(repeating: "ä", count: 200)
        let result = render("{Betreff}{Betreff}{Betreff}", values(subject: long))
        #expect(result.hasSuffix(".pdf"))
        #expect(result.utf8.count <= 255)
    }
}
