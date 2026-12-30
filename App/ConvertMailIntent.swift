import AppIntents
import Foundation
import UniformTypeIdentifiers

struct IntentError: Error, CustomLocalizedStringResourceConvertible {
    let message: String

    init(_ message: String) { self.message = message }

    var localizedStringResource: LocalizedStringResource { "\(message)" }
}

struct ConvertMailToPDFIntent: AppIntent {
    static let title: LocalizedStringResource = "E-Mail als PDF sichern"
    static let description = IntentDescription(
        "Wandelt E-Mails in PDFs um. Ohne Eingabe werden die in Mail ausgewählten Nachrichten verwendet.")
    static let openAppWhenRun = false

    @Parameter(title: "E-Mails", supportedContentTypes: [.emailMessage])
    var files: [IntentFile]?

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> & ProvidesDialog {
        let inputs = try await collectInputs()
        defer { Self.removeTempInputs(inputs) }

        let outputFolder = AppSettings.outputFolder
            ?? FileManager.default.temporaryDirectory
                .appendingPathComponent("MailToPDF-Kurzbefehl-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: outputFolder, withIntermediateDirectories: true)

        let pipeline = ConversionPipeline()
        var results: [IntentFile] = []
        var problems: [String] = []
        var failed: [String] = []
        for input in inputs {
            do {
                let rendered = try await pipeline.render(input)
                defer { rendered.discard() }
                let name = await rendered.suggestedFilename()
                let destination = FileNaming.uniqueURL(for: name, in: outputFolder)
                let saved = try pipeline.save(rendered, to: destination)
                results += ([saved.url] + saved.attachments).map { IntentFile(fileURL: $0) }
                if let problem = saved.problemMessage { problems.append(problem) }
            } catch {
                let subject = (try? EmailParser.parse(fileURL: input))?.subject ?? ""
                failed.append(subject.isEmpty ? input.lastPathComponent : subject)
            }
        }
        guard !results.isEmpty else {
            throw IntentError("Keine der E-Mails konnte umgewandelt werden.")
        }
        let dialog = Self.dialog(savedFiles: results.count, problems: problems, failed: failed)
        return .result(value: results, dialog: "\(dialog)")
    }

    static func dialog(savedFiles: Int, problems: [String], failed: [String]) -> String {
        let summary = savedFiles == 1 ? "1 Datei gesichert." : "\(savedFiles) Dateien gesichert."
        let missing = failed.isEmpty ? [] : ["Nicht umgewandelt: " + failed.map { "„\($0)“" }.joined(separator: ", ") + "."]
        return ([summary] + problems + missing).joined(separator: " ")
    }

    /// Writes the given files to a temp directory, or exports Mail's selection when there are none.
    @MainActor
    private func collectInputs() async throws -> [URL] {
        if let files, !files.isEmpty {
            let directory = MailSelection.makeTempDirectory()
            var urls: [URL] = []
            for (index, file) in files.enumerated() {
                let name = FilenameSanitizer.sanitize(file.filename, fallback: "message-\(index + 1).eml")
                let url = FileNaming.uniqueURL(for: name, in: directory)
                if (try? file.data.write(to: url)) != nil { urls.append(url) }
            }
            if urls.isEmpty { throw IntentError(MailSelection.unreadableFileMessage) }
            return urls
        }
        // Off the main actor, like the drop path: the AppleScript can take seconds.
        let outcome = await Task.detached { MailSelection.export() }.value
        if case .files(let urls) = outcome { return urls }
        throw IntentError(MailSelection.errorMessage(for: outcome) ?? MailSelection.unreadableFileMessage)
    }

    private static func removeTempInputs(_ urls: [URL]) {
        if let directory = urls.first?.deletingLastPathComponent() {
            try? FileManager.default.removeItem(at: directory)
        }
    }
}

struct MailToPDFShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ConvertMailToPDFIntent(),
            phrases: ["Mail mit \(.applicationName) als PDF sichern"],
            shortTitle: "E-Mail als PDF",
            systemImageName: "envelope.arrow.triangle.branch")
    }
}
