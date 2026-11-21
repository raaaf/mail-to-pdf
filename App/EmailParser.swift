import Foundation

/// A parsed email message, independent of any AppKit/UIKit APIs so it stays unit-testable.
struct EmailMessage: Sendable {
    var subject: String
    var from: String
    var date: Date?
    var htmlBody: String?
    var plainBody: String?
    var pdfAttachments: [PDFAttachment]
    /// Non-PDF attachments (no inline images, no S/MIME signatures).
    var otherAttachments: [MailAttachment] = []
    /// Non-PDF parts carrying a Content-ID (typically inline images), keyed by the id without `<>`.
    var inlineParts: [String: InlinePart] = [:]
    /// PDF attachments that were empty or did not contain PDF data and were therefore dropped.
    var skippedAttachmentCount = 0
}

/// A MIME part referenced from the HTML body via `cid:`.
struct InlinePart: Sendable {
    var mimeType: String
    var data: Data
}

/// A PDF file extracted from a MIME part.
struct PDFAttachment: Sendable {
    var filename: String
    var data: Data
}

/// A non-PDF file attached to the message.
struct MailAttachment: Sendable {
    var filename: String
    var mimeType: String
    var data: Data
}

enum EmailParserError: Error {
    case invalidData
}

/// Filename sanitization shared by attachment names (EmailParser) and suggested PDF names (ConvertModel).
enum FilenameSanitizer {
    /// Caps a filename to `maxBytes` of UTF-8, shortening the stem at a Character boundary and
    /// keeping the extension. Names within the limit are returned unchanged.
    static func cappedFilename(_ name: String, maxBytes: Int = 255) -> String {
        guard name.utf8.count > maxBytes else { return name }
        let ext = (name as NSString).pathExtension
        let dotExt = (!ext.isEmpty && ext.utf8.count <= 16) ? "." + ext : ""
        var stem = String(name.dropLast(dotExt.count))
        let budget = max(maxBytes - dotExt.utf8.count, 0)
        while stem.utf8.count > budget, !stem.isEmpty { stem.removeLast() }
        return stem + dotExt
    }

    /// Strips path separators and control characters, collapses whitespace, and caps length.
    static func sanitize(_ raw: String, maxLength: Int = 255, fallback: String = "Datei") -> String {
        var cleaned = raw
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        cleaned = cleaned
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        cleaned = String(cleaned.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
        if cleaned.count > maxLength {
            cleaned = String(cleaned.prefix(maxLength)).trimmingCharacters(in: .whitespaces)
        }
        return cleaned.isEmpty ? fallback : cleaned
    }
}

/// Pure MIME parsing: header/body splitting, RFC 2047 decoding, multipart recursion, quoted-printable
/// and base64 transfer decoding, charset conversion. No AppKit/WebKit dependency, fully unit-testable.
enum EmailParser {

    static func parse(data: Data) throws -> EmailMessage {
        guard !data.isEmpty else { throw EmailParserError.invalidData }

        let (headerData, _) = splitHeaderAndBody(data)
        let headers = parseHeaders(headerData)
        let subject = decodeEncodedWords(headerValue(headers, "Subject") ?? "")
        let from = decodeEncodedWords(headerValue(headers, "From") ?? "")
        let date = parseDate(headerValue(headers, "Date"))

        var result = ParseResult()
        walk(partData: data, into: &result)

        // Bodies of attached messages are only a fallback when the outer message has no text body.
        let hasOuterBody = result.htmlBody != nil || result.plainBody != nil
        return EmailMessage(subject: subject, from: from, date: date,
                             htmlBody: hasOuterBody ? result.htmlBody : result.nestedHtmlBody,
                             plainBody: hasOuterBody ? result.plainBody : result.nestedPlainBody,
                             pdfAttachments: result.pdfAttachments,
                             otherAttachments: result.otherAttachments,
                             inlineParts: result.inlineParts,
                             skippedAttachmentCount: result.skippedAttachmentCount)
    }

    static func parse(fileURL: URL) throws -> EmailMessage {
        try parse(data: Data(contentsOf: fileURL))
    }

    // MARK: - Recursive MIME walk

    private struct ParseResult {
        var htmlBody: String?
        var plainBody: String?
        var pdfAttachments: [PDFAttachment] = []
        var otherAttachments: [MailAttachment] = []
        var inlineParts: [String: InlinePart] = [:]
        var skippedAttachmentCount = 0
        var nestedHtmlBody: String?
        var nestedPlainBody: String?
    }

    /// Maximum multipart nesting depth; guards against stack exhaustion on crafted/malicious input.
    private static let maxMultipartDepth = 20

    /// Walks one MIME part (headers + body). Recurses into multipart containers, collects the first
    /// text/html and text/plain leaf bodies found (depth-first) and any PDF attachments.
    private static func walk(partData: Data, into result: inout ParseResult, depth: Int = 0, nested: Bool = false) {
        let (headerData, bodyData) = splitHeaderAndBody(partData)
        let headers = parseHeaders(headerData)
        let contentType = parseContentType(headerValue(headers, "Content-Type"))
        let transferEncoding = headerValue(headers, "Content-Transfer-Encoding")?.lowercased() ?? "7bit"
        let disposition = headerValue(headers, "Content-Disposition").map(splitParams)

        if contentType.type.hasPrefix("multipart/"), let boundary = contentType.params["boundary"] {
            guard depth < maxMultipartDepth else { return }
            for sub in splitMultipart(body: bodyData, boundary: boundary) {
                walk(partData: sub, into: &result, depth: depth + 1, nested: nested)
            }
            return
        }

        if contentType.type == "message/rfc822" {
            guard depth < maxMultipartDepth else { return }
            let inner = decodeBody(bodyData, transferEncoding: transferEncoding)
            let emlName = rfc2231Value(disposition?.params ?? [:], "filename")
                ?? rfc2231Value(contentType.params, "name")
            if disposition?.main.lowercased() == "attachment" || emlName != nil {
                var name = FilenameSanitizer.sanitize(emlName ?? "", fallback: "Nachricht.eml")
                if !name.lowercased().hasSuffix(".eml") { name += ".eml" }
                result.otherAttachments.append(MailAttachment(
                    filename: name, mimeType: contentType.type, data: inner))
            }
            walk(partData: inner, into: &result, depth: depth + 1, nested: true)
            return
        }

        let filename = rfc2231Value(disposition?.params ?? [:], "filename")
            ?? rfc2231Value(contentType.params, "name")
        let data = decodeBody(bodyData, transferEncoding: transferEncoding)

        let isPDF = contentType.type == "application/pdf" || (filename?.lowercased().hasSuffix(".pdf") ?? false)
        if isPDF {
            guard !data.isEmpty, data.prefix(1024).range(of: Data("%PDF-".utf8)) != nil else {
                result.skippedAttachmentCount += 1
                return
            }
            let name = FilenameSanitizer.sanitize(filename ?? "Anhang.pdf", fallback: "Anhang.pdf")
            result.pdfAttachments.append(PDFAttachment(filename: forcePDFExtension(name), data: data))
            return
        }

        let hasContentID = headerValue(headers, "Content-ID")?.trimmingCharacters(in: .whitespaces).isEmpty == false
        let isAttachmentDisposition = disposition?.main.lowercased() == "attachment"
        let isInline = hasContentID && !isAttachmentDisposition
        let isTextBody = (contentType.type == "text/html" || contentType.type == "text/plain") && !isAttachmentDisposition
        let isSignature = contentType.type == "application/pkcs7-signature"
            || contentType.type == "application/x-pkcs7-signature"
            || (filename?.lowercased().hasSuffix(".p7s") ?? false)
        if !isSignature, !isInline, !isTextBody, isAttachmentDisposition || filename != nil {
            result.otherAttachments.append(MailAttachment(
                filename: FilenameSanitizer.sanitize(filename ?? "", fallback: "Anhang"),
                mimeType: contentType.type,
                data: data))
        }

        if var contentID = headerValue(headers, "Content-ID")?.trimmingCharacters(in: .whitespaces) {
            if contentID.hasPrefix("<"), contentID.hasSuffix(">"), contentID.count >= 2 {
                contentID = String(contentID.dropFirst().dropLast())
            }
            if !contentID.isEmpty {
                result.inlineParts[contentID] = InlinePart(mimeType: contentType.type, data: data)
            }
        }

        if isAttachmentDisposition { return }

        if contentType.type == "text/html" {
            let text = decodeCharset(data, charset: contentType.params["charset"])
            if nested {
                if result.nestedHtmlBody == nil { result.nestedHtmlBody = text }
            } else if result.htmlBody == nil {
                result.htmlBody = text
            }
        } else if contentType.type == "text/plain" {
            let text = decodeCharset(data, charset: contentType.params["charset"])
            if nested {
                if result.nestedPlainBody == nil { result.nestedPlainBody = text }
            } else if result.plainBody == nil {
                result.plainBody = text
            }
        }
    }

    /// Replaces any existing extension with `.pdf` (or appends it when there is none).
    private static func forcePDFExtension(_ name: String) -> String {
        let ns = name as NSString
        let ext = ns.pathExtension
        if ext.lowercased() == "pdf" { return name }
        return (ext.isEmpty ? name : ns.deletingPathExtension) + ".pdf"
    }

    /// Replaces `cid:<id>` references to known inline parts with base64 `data:` URIs; unknown ids stay.
    static func resolveInlineImages(in html: String, parts: [String: InlinePart]) -> String {
        guard !parts.isEmpty,
              let regex = try? NSRegularExpression(pattern: #"cid:([^"'\s)>]+)"#, options: .caseInsensitive) else {
            return html
        }
        let original = html as NSString
        var result = original
        for match in regex.matches(in: html, range: NSRange(location: 0, length: original.length)).reversed() {
            let id = original.substring(with: match.range(at: 1))
            guard let part = parts[id] ?? parts[id.removingPercentEncoding ?? id] else { continue }
            let uri = "data:\(part.mimeType);base64,\(part.data.base64EncodedString())"
            result = result.replacingCharacters(in: match.range, with: uri) as NSString
        }
        return result as String
    }

    // MARK: - Header / body split

    /// Splits raw message (or part) bytes at the first empty line, accepting CRLF and bare LF.
    private static func splitHeaderAndBody(_ data: Data) -> (header: Data, body: Data) {
        var i = data.startIndex
        let end = data.endIndex
        while i < end {
            if i + 4 <= end, data[i] == 13, data[i + 1] == 10, data[i + 2] == 13, data[i + 3] == 10 {
                return (data.subdata(in: data.startIndex..<i), data.subdata(in: (i + 4)..<end))
            }
            if i + 2 <= end, data[i] == 10, data[i + 1] == 10 {
                return (data.subdata(in: data.startIndex..<i), data.subdata(in: (i + 2)..<end))
            }
            i += 1
        }
        return (data, Data())
    }

    /// Parses and RFC 5322 line-unfolds headers. Bytes are read as strict UTF-8 first (raw 8-bit
    /// headers are usually UTF-8), falling back to Latin-1 (lossless 1:1 byte mapping).
    private static func parseHeaders(_ headerData: Data) -> [(name: String, value: String)] {
        guard let raw = String(data: headerData, encoding: .utf8) ?? String(data: headerData, encoding: .isoLatin1) else { return [] }
        let rawLines = raw.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")

        var unfolded: [String] = []
        for line in rawLines {
            if let first = line.first, first == " " || first == "\t", !unfolded.isEmpty {
                unfolded[unfolded.count - 1] += " " + line.trimmingCharacters(in: .whitespaces)
            } else if !line.isEmpty {
                unfolded.append(line)
            }
        }

        return unfolded.compactMap { line in
            guard let colon = line.firstIndex(of: ":") else { return nil }
            let name = String(line[line.startIndex..<colon]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            return (name, value)
        }
    }

    private static func headerValue(_ headers: [(name: String, value: String)], _ name: String) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    // MARK: - Content-Type / Content-Disposition parameter parsing

    private struct ContentTypeInfo {
        var type: String
        var params: [String: String]
    }

    private static func parseContentType(_ value: String?) -> ContentTypeInfo {
        guard let value else { return ContentTypeInfo(type: "text/plain", params: [:]) }
        let (main, params) = splitParams(value)
        return ContentTypeInfo(type: main.lowercased(), params: params)
    }

    /// Splits a `main; key=value; key2="quoted value"` header value, respecting quotes around `;`.
    private static func splitParams(_ value: String) -> (main: String, params: [String: String]) {
        var components: [String] = []
        var current = ""
        var inQuotes = false
        for ch in value {
            if ch == "\"" {
                inQuotes.toggle()
                current.append(ch)
            } else if ch == ";" && !inQuotes {
                components.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        components.append(current)

        let main = (components.first ?? "").trimmingCharacters(in: .whitespaces)
        var params: [String: String] = [:]
        for component in components.dropFirst() {
            guard let eq = component.firstIndex(of: "=") else { continue }
            let key = String(component[component.startIndex..<eq]).trimmingCharacters(in: .whitespaces).lowercased()
            var val = String(component[component.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if val.hasPrefix("\""), val.hasSuffix("\""), val.count >= 2 {
                val = String(val.dropFirst().dropLast())
            }
            params[key] = val
        }
        return (main, params)
    }

    /// Resolves a parameter per RFC 2231: `key*` (extended) wins over `key`; continuations
    /// (`key*0*`, `key*1*`, or non-star `key*0`) are joined in index order; percent-escapes are
    /// decoded with the declared charset. Falls back to the RFC 2047 form of the plain `key`.
    private static func rfc2231Value(_ params: [String: String], _ key: String) -> String? {
        if let extended = params[key + "*"] {
            return decodeRFC2231(extended)
        }
        var segments: [(index: Int, encoded: Bool, value: String)] = []
        for (name, value) in params where name.hasPrefix(key + "*") {
            var rest = String(name.dropFirst(key.count + 1))
            let encoded = rest.hasSuffix("*")
            if encoded { rest.removeLast() }
            if let index = Int(rest) { segments.append((index, encoded, value)) }
        }
        guard !segments.isEmpty else { return params[key].map(decodeEncodedWords) }

        segments.sort { $0.index < $1.index }
        var charset: String?
        var bytes = [UInt8]()
        for (position, segment) in segments.enumerated() {
            var value = segment.value
            if segment.encoded {
                let parts = value.components(separatedBy: "'")
                if position == 0, parts.count >= 3 {
                    charset = parts[0]
                    value = parts[2...].joined(separator: "'")
                }
                bytes += percentDecodedBytes(value)
            } else {
                bytes += Array(value.utf8)
            }
        }
        return decodeCharset(Data(bytes), charset: charset)
    }

    /// RFC 2231 extended value: `charset'language'percent-encoded-value`.
    private static func decodeRFC2231(_ raw: String) -> String {
        let parts = raw.components(separatedBy: "'")
        guard parts.count >= 3 else { return raw }
        let encodedValue = parts[2...].joined(separator: "'")
        return decodeCharset(Data(percentDecodedBytes(encodedValue)), charset: parts[0])
    }

    private static func percentDecodedBytes(_ text: String) -> [UInt8] {
        let chars = Array(text.utf8)
        var bytes = [UInt8]()
        var i = 0
        while i < chars.count {
            if chars[i] == 0x25, i + 2 < chars.count, let hi = hexValue(chars[i + 1]), let lo = hexValue(chars[i + 2]) {
                bytes.append(UInt8(hi * 16 + lo))
                i += 3
            } else {
                bytes.append(chars[i])
                i += 1
            }
        }
        return bytes
    }

    // MARK: - Multipart boundary splitting

    /// Splits a multipart body into its sub-part byte ranges using `--boundary` delimiter lines.
    /// Operates directly on the raw bytes (no String round-trip): scans line-by-line for `\n`
    /// boundaries (tolerating a preceding `\r`) and slices sub-part `Data` ranges in place. Each
    /// part keeps its original line endings (CRLF or LF); header parsing and transfer decoding
    /// already tolerate both, so no normalization is needed here.
    private static func splitMultipart(body: Data, boundary: String) -> [Data] {
        guard let delimiter = ("--" + boundary).data(using: .isoLatin1) else { return [] }
        let terminator = delimiter + Data("--".utf8)

        var parts: [Data] = []
        var collecting = false
        var partStart = body.startIndex
        var lineStart = body.startIndex
        let end = body.endIndex

        while lineStart < end {
            let newlineIndex = body[lineStart...].firstIndex(of: 0x0A)
            let lineEnd = newlineIndex ?? end
            var matchEnd = lineEnd
            if matchEnd > lineStart, body[matchEnd - 1] == 0x0D { matchEnd -= 1 }
            while matchEnd > lineStart, body[matchEnd - 1] == 0x20 || body[matchEnd - 1] == 0x09 { matchEnd -= 1 }
            let lineBytes = body.subdata(in: lineStart..<matchEnd)

            // Content ends right before the EOL (CRLF or LF) that precedes this line, since that
            // EOL belongs to the delimiter, not to the preceding part's payload.
            var contentEnd = lineStart
            if contentEnd > body.startIndex, body[contentEnd - 1] == 0x0A {
                contentEnd -= 1
                if contentEnd > body.startIndex, body[contentEnd - 1] == 0x0D {
                    contentEnd -= 1
                }
            }
            // An empty part (boundary line immediately followed by another boundary) walks
            // contentEnd back past partStart; clamp so the slice below stays a valid (empty) range.
            contentEnd = max(contentEnd, partStart)

            if lineBytes == terminator {
                if collecting { parts.append(body.subdata(in: partStart..<contentEnd)) }
                return parts
            }
            if lineBytes == delimiter {
                if collecting { parts.append(body.subdata(in: partStart..<contentEnd)) }
                collecting = true
                partStart = newlineIndex.map { $0 + 1 } ?? end
            }

            guard let nl = newlineIndex else { break }
            lineStart = nl + 1
        }
        // No closing delimiter: the last part still counts.
        if collecting { parts.append(body.subdata(in: partStart..<end)) }
        return parts
    }

    // MARK: - Content-Transfer-Encoding decoding

    private static func decodeBody(_ data: Data, transferEncoding: String) -> Data {
        switch transferEncoding {
        case "base64":
            return decodeBase64Leniently(data)
        case "quoted-printable":
            return decodeQuotedPrintable(data)
        default: // "7bit", "8bit", "binary", or anything unrecognized: passthrough
            return data
        }
    }

    /// Base64 decoding that survives stray characters and missing padding: drops everything outside
    /// the base64 alphabet, re-pads to a multiple of 4, and as a last resort decodes the longest
    /// valid prefix.
    private static func decodeBase64Leniently(_ data: Data) -> Data {
        let stripped = data.filter { byte in
            (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) || (0x30...0x39).contains(byte)
                || byte == 0x2B || byte == 0x2F
        }
        let remainder = stripped.count % 4
        var padded = stripped
        if remainder != 0 { padded.append(contentsOf: [UInt8](repeating: 0x3D, count: 4 - remainder)) }
        if let decoded = Data(base64Encoded: padded) { return decoded }
        return Data(base64Encoded: Data(stripped.prefix(stripped.count - remainder))) ?? Data()
    }

    private static func decodeQuotedPrintable(_ data: Data) -> Data {
        let bytes = [UInt8](data)
        var output = [UInt8]()
        output.reserveCapacity(bytes.count)
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            guard b == 0x3D /* '=' */ else {
                output.append(b)
                i += 1
                continue
            }
            if i + 2 < bytes.count, bytes[i + 1] == 0x0D, bytes[i + 2] == 0x0A { // soft break "=\r\n"
                i += 3
            } else if i + 1 < bytes.count, bytes[i + 1] == 0x0A { // soft break "=\n"
                i += 2
            } else if i + 2 < bytes.count, let hi = hexValue(bytes[i + 1]), let lo = hexValue(bytes[i + 2]) {
                output.append(UInt8(hi * 16 + lo))
                i += 3
            } else {
                output.append(b) // malformed escape: pass through literally
                i += 1
            }
        }
        return Data(output)
    }

    private static func hexValue(_ byte: UInt8) -> Int? {
        switch byte {
        case 0x30...0x39: return Int(byte - 0x30)
        case 0x41...0x46: return Int(byte - 0x41) + 10
        case 0x61...0x66: return Int(byte - 0x61) + 10
        default: return nil
        }
    }

    // MARK: - Charset decoding

    /// Maps an IANA charset name to a String.Encoding via CoreFoundation; unknown names fall back to UTF-8.
    private static func resolveEncoding(_ charset: String?) -> String.Encoding {
        guard let name = charset?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return .utf8 }
        let cfEncoding = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        guard cfEncoding != kCFStringEncodingInvalidId else { return .utf8 }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEncoding))
    }

    /// Decodes raw body bytes with the declared charset; never throws, falls back to lossy Latin-1.
    private static func decodeCharset(_ data: Data, charset: String?) -> String {
        let encoding = resolveEncoding(charset)
        if let string = String(data: data, encoding: encoding) {
            return string
        }
        return String(data: data, encoding: .isoLatin1) ?? ""
    }

    // MARK: - RFC 2047 encoded-word decoding (Subject, From, attachment filenames)

    private static let encodedWordPattern = #"=\?([^?]+)\?([BbQq])\?([^?]*)\?="#

    private static func decodeEncodedWords(_ input: String) -> String {
        guard input.contains("=?"), let regex = try? NSRegularExpression(pattern: encodedWordPattern) else {
            return input
        }
        let nsInput = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: nsInput.length))
        guard !matches.isEmpty else { return input }

        var result = ""
        var lastEnd = 0
        var lastWasEncodedWord = false
        for match in matches {
            let between = nsInput.substring(with: NSRange(location: lastEnd, length: match.range.location - lastEnd))
            let isWhitespaceOnlyGap = !between.isEmpty && between.trimmingCharacters(in: .whitespaces).isEmpty
            if !(lastWasEncodedWord && isWhitespaceOnlyGap) {
                result += between
            }
            let charset = nsInput.substring(with: match.range(at: 1))
            let encodingFlag = nsInput.substring(with: match.range(at: 2)).uppercased()
            let payload = nsInput.substring(with: match.range(at: 3))
            result += decodeEncodedWordPayload(payload, encodingFlag: encodingFlag, charset: charset)
            lastEnd = match.range.location + match.range.length
            lastWasEncodedWord = true
        }
        result += nsInput.substring(from: lastEnd)
        return result
    }

    private static func decodeEncodedWordPayload(_ text: String, encodingFlag: String, charset: String) -> String {
        let stringEncoding = resolveEncoding(charset)
        let data: Data
        if encodingFlag == "B" {
            data = decodeBase64Leniently(Data(text.utf8))
        } else { // "Q"
            let chars = [UInt8](text.utf8)
            var bytes = [UInt8]()
            bytes.reserveCapacity(chars.count)
            var i = 0
            while i < chars.count {
                let c = chars[i]
                if c == 0x5F { // '_' -> space
                    bytes.append(0x20)
                    i += 1
                } else if c == 0x3D, i + 2 < chars.count, let hi = hexValue(chars[i + 1]), let lo = hexValue(chars[i + 2]) {
                    bytes.append(UInt8(hi * 16 + lo))
                    i += 3
                } else {
                    bytes.append(c)
                    i += 1
                }
            }
            data = Data(bytes)
        }
        return String(data: data, encoding: stringEncoding) ?? String(data: data, encoding: .isoLatin1) ?? text
    }

    // MARK: - Date header parsing

    private static func parseDate(_ raw: String?) -> Date? {
        guard var value = raw else { return nil }
        if let commentRange = value.range(of: #"\s*\([^)]*\)\s*$"#, options: .regularExpression) {
            value.removeSubrange(commentRange)
        }
        value = value.trimmingCharacters(in: .whitespaces)

        for format in ["EEE, d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z",
                       "EEE, d MMM yyyy HH:mm Z", "d MMM yyyy HH:mm Z"] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = format
            if let date = formatter.date(from: value) {
                return date
            }
        }
        return nil
    }
}
