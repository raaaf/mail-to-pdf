import Foundation

/// The values a filename template can refer to. `merchant` and `amount` come from the invoice guess.
struct FilenameValues: Sendable {
    var date: Date?
    var merchant: String?
    var amount: String?
    var subject: String
    var sender: String
}

/// Renders the user's filename template ({Datum} {Händler} {Betrag} {Betreff} {Absender}) into a
/// safe ".pdf" filename. Pure, so it is unit-tested and also drives the live preview in Settings.
enum FilenameTemplate {
    static let defaultTemplate = "{Datum} {Händler} {Betrag}"

    private enum Piece {
        case literal(String)
        case value(String)
    }

    private static let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—_,;|·•"))
    private static let tokenPattern = try! NSRegularExpression(pattern: #"\{([^{}]*)\}"#)

    static func render(_ template: String, values: FilenameValues) -> String {
        let hasSubjectToken = template.contains("{Betreff}")
        let subject = FilenameSanitizer.sanitize(values.subject, maxLength: 80, fallback: "E-Mail")
        let amount = FilenameSanitizer.sanitize(values.amount ?? "", maxLength: 20, fallback: "")

        func value(for token: String) -> String {
            switch token {
            case "Datum":
                guard let date = values.date else { return "" }
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.calendar = Calendar(identifier: .gregorian)
                formatter.dateFormat = "yyyy-MM-dd"
                return formatter.string(from: date)
            case "Händler":
                return FilenameSanitizer.sanitize(values.merchant ?? "", maxLength: 60, fallback: "")
            case "Betrag":
                return amount.isEmpty && !hasSubjectToken ? subject : amount
            case "Betreff":
                return subject
            case "Absender":
                return FilenameSanitizer.sanitize(senderName(values.sender), maxLength: 60, fallback: "")
            default:
                return ""
            }
        }

        // Split into literals and token values; empty values are dropped right away.
        var pieces: [Piece] = []
        let nsTemplate = template as NSString
        var cursor = 0
        for match in tokenPattern.matches(in: template, range: NSRange(location: 0, length: nsTemplate.length)) {
            pieces.append(.literal(nsTemplate.substring(with: NSRange(location: cursor, length: match.range.location - cursor))))
            let rendered = value(for: nsTemplate.substring(with: match.range(at: 1)))
            if !rendered.isEmpty { pieces.append(.value(rendered)) }
            cursor = match.range.location + match.range.length
        }
        pieces.append(.literal(nsTemplate.substring(from: cursor)))

        // Dropping a value leaves two literals side by side: when both are pure separators keep one.
        var merged: [Piece] = []
        for piece in pieces {
            if case .literal(let next) = piece, case .literal(let previous)? = merged.last {
                merged[merged.count - 1] = .literal(isSeparatorOnly(previous) && isSeparatorOnly(next) ? next : previous + next)
            } else {
                merged.append(piece)
            }
        }
        if case .literal(let first)? = merged.first {
            merged[0] = .literal(String(first.drop { isSeparator($0) }))
        }
        if case .literal(let last)? = merged.last {
            merged[merged.count - 1] = .literal(String(last.reversed().drop { isSeparator($0) }.reversed()))
        }

        let joined = merged.map { piece -> String in
            switch piece {
            case .literal(let text), .value(let text): text
            }
        }.joined()
        let stem = FilenameSanitizer.sanitize(joined, fallback: "E-Mail")
        return FilenameSanitizer.cappedFilename(stem + ".pdf", maxBytes: 250)
    }

    /// The display name of a "Name <address>" sender (quotes removed), else the bare address.
    private static func senderName(_ sender: String) -> String {
        guard let open = sender.firstIndex(of: "<") else { return sender }
        let name = sender[..<open].trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\"")))
        if !name.isEmpty { return name }
        let rest = sender[sender.index(after: open)...]
        return String(rest.prefix { $0 != ">" })
    }

    private static func isSeparator(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { separators.contains($0) }
    }

    private static func isSeparatorOnly(_ text: String) -> Bool {
        text.allSatisfy(isSeparator)
    }
}
