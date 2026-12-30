import Testing
import Foundation
@testable import MailToPDF

@Suite("FilenameSanitizer")
struct FilenameSanitizerTests {

    @Test("[sanitize-path-separators] slash, backslash, and colon are replaced with a hyphen")
    func pathSeparatorsReplaced() {
        let result = FilenameSanitizer.sanitize("a/b\\c:d")
        #expect(result == "a-b-c-d")
    }

    @Test("[sanitize-control-chars] control characters are stripped, not replaced with whitespace")
    func controlCharactersStripped() {
        let result = FilenameSanitizer.sanitize("Hello\u{0001}World")
        #expect(result == "HelloWorld")
    }

    @Test("[sanitize-whitespace-collapse] runs of whitespace and newlines collapse to a single space")
    func whitespaceRunsCollapsed() {
        let result = FilenameSanitizer.sanitize("Hello    World\n\nfoo")
        #expect(result == "Hello World foo")
    }

    @Test("[sanitize-whitespace-trim] leading and trailing whitespace is trimmed")
    func whitespaceTrimmed() {
        let result = FilenameSanitizer.sanitize("   Hello World   ")
        #expect(result == "Hello World")
    }

    @Test("[sanitize-maxlength] result is capped at maxLength and trimmed after cutting")
    func maxLengthCapped() {
        let result = FilenameSanitizer.sanitize("abc def", maxLength: 4)
        #expect(result == "abc")
    }

    @Test("[sanitize-empty-fallback] empty input returns the fallback")
    func emptyInputReturnsFallback() {
        let result = FilenameSanitizer.sanitize("", fallback: "Datei")
        #expect(result == "Datei")
    }

    @Test("[sanitize-whitespace-only-fallback] whitespace-only input returns the fallback")
    func whitespaceOnlyInputReturnsFallback() {
        let result = FilenameSanitizer.sanitize("   \n\t  ", fallback: "Datei")
        #expect(result == "Datei")
    }
}
