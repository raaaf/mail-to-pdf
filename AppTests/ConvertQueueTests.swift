import Testing
import Foundation
@testable import MailToPDF

/// Stands in for the real parse/render/save pipeline. Records every URL it is asked to process and
/// suspends the gated ones until the test releases them, so queue ordering is fully controlled.
@MainActor
private final class ProcessorProbe {
    private(set) var calls: [URL] = []
    private let gated: Set<URL>
    private var gates: [URL: CheckedContinuation<Void, Never>] = [:]

    init(gated: Set<URL>) {
        self.gated = gated
    }

    func process(_ url: URL) async {
        calls.append(url)
        guard gated.contains(url) else { return }
        // Recording the call and storing the continuation happen in one actor turn, so a test that
        // saw the call can always release it.
        await withCheckedContinuation { gates[url] = $0 }
    }

    func release(_ url: URL) {
        gates.removeValue(forKey: url)?.resume()
    }

    /// Polls (max ~2 s) until `url` has been handed to the processor.
    func waitForCall(to url: URL) async -> Bool {
        for _ in 0..<400 {
            if calls.contains(url) { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }
}

private let urlA = URL(fileURLWithPath: "/tmp/queue-test-a.eml")
private let urlB = URL(fileURLWithPath: "/tmp/queue-test-b.eml")
private let urlSentinel = URL(fileURLWithPath: "/tmp/queue-test-sentinel.eml")

/// A real file inside `temporaryDirectory/<directoryPrefix>-<UUID>/`; returns the file and its directory.
private func makeTempFile(directoryPrefix: String, name: String) throws -> (file: URL, directory: URL) {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(directoryPrefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appendingPathComponent(name)
    try Data("From: a@example.de\r\n\r\nBody".utf8).write(to: file)
    return (file, directory)
}

/// Covers ConvertModel's drop queue through the `processor:` test seam: restart after cancel,
/// cancel while receiving, fail() during a conversion, and temp-file cleanup on cancel.
@MainActor
@Suite("ConvertModel queue")
struct ConvertQueueTests {

    @Test("[queue-restart-after-cancel] a drop after cancel is processed once the cancelled item ends")
    func restartAfterCancel() async {
        let probe = ProcessorProbe(gated: [urlA])
        let model = ConvertModel(processor: { await probe.process($0) })

        model.handle([urlA])
        #expect(await probe.waitForCall(to: urlA))

        model.cancel()
        model.handle([urlB])
        probe.release(urlA)

        #expect(await probe.waitForCall(to: urlB))
    }

    @Test("[queue-cancel-receiving] cancel during receiving discards that drop's files")
    func cancelWhileReceiving() async {
        let probe = ProcessorProbe(gated: [])
        let model = ConvertModel(processor: { await probe.process($0) })

        model.beginReceiving()
        model.cancel()
        #expect(model.state == .cancelled)

        model.handle([urlB])
        // The sentinel is a later, separate drop: once it ran, a wrongly queued urlB would have run too.
        model.handle([urlSentinel])
        #expect(await probe.waitForCall(to: urlSentinel))
        #expect(!probe.calls.contains(urlB))
    }

    @Test("[queue-fail-in-flight] fail() does not overwrite an in-flight conversion")
    func failDoesNotClobberConversion() async {
        let probe = ProcessorProbe(gated: [urlA])
        let model = ConvertModel(processor: { await probe.process($0) })

        model.handle([urlA])
        #expect(await probe.waitForCall(to: urlA))

        model.fail("x")
        #expect(model.state != .failed("x"))

        probe.release(urlA)
    }

    @Test("[queue-cancel-cleanup] cancel deletes queued Mail temp files and never processes them")
    func cancelCleansQueuedMailTempFiles() async throws {
        let (file, directory) = try makeTempFile(directoryPrefix: "MailToPDF", name: "message-2.eml")
        defer { try? FileManager.default.removeItem(at: directory) }

        let probe = ProcessorProbe(gated: [urlA])
        let model = ConvertModel(processor: { await probe.process($0) })

        model.handle([urlA, file])
        #expect(await probe.waitForCall(to: urlA))

        model.cancel()
        #expect(!FileManager.default.fileExists(atPath: file.path))

        probe.release(urlA)
        model.handle([urlSentinel])
        #expect(await probe.waitForCall(to: urlSentinel))
        #expect(!probe.calls.contains(file))
    }

    @Test("[queue-cancel-keeps-foreign-files] cancel never deletes files outside a MailToPDF- temp dir")
    func cancelKeepsForeignFiles() async throws {
        let (file, directory) = try makeTempFile(directoryPrefix: "UserFiles", name: "message-2.eml")
        defer { try? FileManager.default.removeItem(at: directory) }

        let probe = ProcessorProbe(gated: [urlA])
        let model = ConvertModel(processor: { await probe.process($0) })

        model.handle([urlA, file])
        #expect(await probe.waitForCall(to: urlA))

        model.cancel()
        #expect(FileManager.default.fileExists(atPath: file.path))

        probe.release(urlA)
    }
}
