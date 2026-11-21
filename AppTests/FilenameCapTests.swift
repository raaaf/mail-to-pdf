import Testing
import Foundation
@testable import MailToPDF

/// Covers FilenameSanitizer.cappedFilename: byte-limit enforcement that keeps the extension and
/// never splits a multi-byte character. Run via `xcodebuild test`.
@Suite("FilenameSanitizer.cappedFilename")
struct FilenameCapTests {

    @Test("[cap-ascii] an over-long ASCII name is cut to the byte limit and keeps its extension")
    func longASCIIName() {
        let name = String(repeating: "a", count: 296) + ".pdf"
        let result = FilenameSanitizer.cappedFilename(name)
        #expect(result.utf8.count <= 255)
        #expect(result.hasSuffix(".pdf"))
    }

    @Test("[cap-multibyte] cutting a multi-byte stem never splits a character")
    func longMultibyteName() {
        let name = String(repeating: "ü", count: 150) + ".pdf"
        let result = FilenameSanitizer.cappedFilename(name)
        #expect(result.utf8.count <= 255)
        #expect(result.hasSuffix(".pdf"))
        #expect(result.dropLast(4).allSatisfy { $0 == "ü" })
        #expect(String(decoding: Data(result.utf8), as: UTF8.self) == result)
    }

    @Test("[cap-under-limit] a name below the limit is returned unchanged")
    func shortNameUnchanged() {
        #expect(FilenameSanitizer.cappedFilename("Rechnung.pdf") == "Rechnung.pdf")
    }

    @Test("[cap-boundary] exactly maxBytes stays unchanged, one byte more is cut")
    func exactLimitBoundary() {
        let exact = String(repeating: "a", count: 251) + ".pdf"
        #expect(exact.utf8.count == 255)
        #expect(FilenameSanitizer.cappedFilename(exact) == exact)

        let over = String(repeating: "a", count: 252) + ".pdf"
        let result = FilenameSanitizer.cappedFilename(over)
        #expect(result.utf8.count <= 255)
        #expect(result.hasSuffix(".pdf"))
    }
}
