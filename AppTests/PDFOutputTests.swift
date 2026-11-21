import Testing
import Foundation
import PDFKit
@testable import MailToPDF

// Oracle-mode tests written from the contract before PDFOutput and FileNaming exist.

// MARK: - Helpers

/// A PDF whose pages all have the given width, so merged page order can be read back from the bounds.
private func makePDF(pages: Int, width: CGFloat = 200) -> Data {
    let document = PDFDocument()
    for index in 0..<pages {
        let page = PDFPage()
        page.setBounds(CGRect(x: 0, y: 0, width: width, height: 300), for: .mediaBox)
        document.insert(page, at: index)
    }
    return document.dataRepresentation()!
}

private func pageWidths(of data: Data) throws -> [Int] {
    let document = try #require(PDFDocument(data: data))
    return (0..<document.pageCount).compactMap { document.page(at: $0) }.map {
        Int($0.bounds(for: .mediaBox).width.rounded())
    }
}

private func makeTempDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("MailToPDFTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func touch(_ name: String, in directory: URL) throws {
    try Data().write(to: directory.appendingPathComponent(name))
}

// MARK: - Merge

@Suite("PDFOutput.merge")
struct PDFMergeTests {

    @Test("[merge-order] main pages come first, then each attachment in order; nothing is unmerged")
    func mergesInOrder() throws {
        let attachments = [
            PDFAttachment(filename: "a.pdf", data: makePDF(pages: 2, width: 200)),
            PDFAttachment(filename: "b.pdf", data: makePDF(pages: 3, width: 300)),
        ]
        let result = PDFOutput.merge(main: makePDF(pages: 1, width: 100), attachments: attachments)
        #expect(try pageWidths(of: result.merged) == [100, 200, 200, 300, 300, 300])
        #expect(result.unmerged.isEmpty)
    }

    @Test("[merge-unreadable] an attachment that is not a readable PDF is returned unmerged, readable ones still merge")
    func unreadableAttachmentReturned() throws {
        let attachments = [
            PDFAttachment(filename: "kaputt.pdf", data: Data("%PDF-1.4 garbage".utf8)),
            PDFAttachment(filename: "gut.pdf", data: makePDF(pages: 2, width: 200)),
        ]
        let result = PDFOutput.merge(main: makePDF(pages: 1, width: 100), attachments: attachments)
        #expect(try pageWidths(of: result.merged) == [100, 200, 200])
        #expect(result.unmerged.map(\.filename) == ["kaputt.pdf"])
    }

    @Test("[merge-locked] a password-protected attachment is returned unmerged, readable ones still merge")
    func lockedAttachmentReturned() throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let lockedURL = directory.appendingPathComponent("locked.pdf")
        let source = try #require(PDFDocument(data: makePDF(pages: 2, width: 400)))
        let written = source.write(to: lockedURL, withOptions: [
            .userPasswordOption: "x",
            .ownerPasswordOption: "y",
        ])
        try #require(written)
        let lockedData = try Data(contentsOf: lockedURL)

        let attachments = [
            PDFAttachment(filename: "locked.pdf", data: lockedData),
            PDFAttachment(filename: "gut.pdf", data: makePDF(pages: 1, width: 200)),
        ]
        let result = PDFOutput.merge(main: makePDF(pages: 1, width: 100), attachments: attachments)
        #expect(try pageWidths(of: result.merged) == [100, 200])
        #expect(result.unmerged.map(\.filename) == ["locked.pdf"])
    }
}

// MARK: - Metadata

@Suite("PDFOutput.applyMetadata")
struct PDFMetadataTests {

    @Test("[meta-attributes] title, author, creator and creation date are written; pages are untouched")
    func attributesWritten() throws {
        let date = Date(timeIntervalSince1970: 1_793_700_000)
        let result = PDFOutput.applyMetadata(
            to: makePDF(pages: 3),
            title: "Rechnung Apple",
            author: "Anna Muster",
            date: date
        )
        let document = try #require(PDFDocument(data: result))
        let attributes = try #require(document.documentAttributes)
        #expect(attributes[PDFDocumentAttribute.titleAttribute] as? String == "Rechnung Apple")
        #expect(attributes[PDFDocumentAttribute.authorAttribute] as? String == "Anna Muster")
        #expect(attributes[PDFDocumentAttribute.creatorAttribute] as? String == "MailToPDF")
        let created = try #require(attributes[PDFDocumentAttribute.creationDateAttribute] as? Date)
        #expect(abs(created.timeIntervalSince(date)) < 1)
        #expect(document.pageCount == 3)
    }

    @Test("[meta-nil-date] a nil date still writes title and author")
    func nilDateStillWritesTitleAndAuthor() throws {
        let result = PDFOutput.applyMetadata(
            to: makePDF(pages: 1),
            title: "Rechnung Apple",
            author: "Anna Muster",
            date: nil
        )
        let attributes = try #require(PDFDocument(data: result)?.documentAttributes)
        #expect(attributes[PDFDocumentAttribute.titleAttribute] as? String == "Rechnung Apple")
        #expect(attributes[PDFDocumentAttribute.authorAttribute] as? String == "Anna Muster")
    }
}

// MARK: - FileNaming

@Suite("FileNaming")
struct FileNamingTests {

    @Test("[unique-empty-dir] an unused name is returned unchanged")
    func unusedNameUnchanged() throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = FileNaming.uniqueURL(for: "a.pdf", in: directory)
        #expect(url.lastPathComponent == "a.pdf")
        #expect(url.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL)
    }

    @Test("[unique-second] an existing name gets \" 2\" before the extension")
    func existingNameGetsTwo() throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try touch("a.pdf", in: directory)
        #expect(FileNaming.uniqueURL(for: "a.pdf", in: directory).lastPathComponent == "a 2.pdf")
    }

    @Test("[unique-third] the counter keeps increasing past existing numbered names")
    func counterIncrements() throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try touch("a.pdf", in: directory)
        try touch("a 2.pdf", in: directory)
        #expect(FileNaming.uniqueURL(for: "a.pdf", in: directory).lastPathComponent == "a 3.pdf")
    }

    @Test("[unique-no-extension] a name without extension gets \" 2\" appended")
    func noExtensionGetsSuffix() throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try touch("Anhang", in: directory)
        #expect(FileNaming.uniqueURL(for: "Anhang", in: directory).lastPathComponent == "Anhang 2")
    }

    @Test("[quarantine-write] writeQuarantined writes the bytes and marks the file as quarantined")
    func writesBytesAndQuarantine() throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("anhang.zip")
        let bytes = Data([0x50, 0x4B, 0x03, 0x04, 0x01, 0x02])

        try FileNaming.writeQuarantined(bytes, to: url)

        #expect(try Data(contentsOf: url) == bytes)
        let properties = try url.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties
        #expect(properties != nil)
    }
}
