import AppKit

/// Exports the messages currently selected in Mail.app to temporary `.eml` files. Shared by the
/// drag-and-drop path and the Shortcuts action.
enum MailSelection {
    enum Outcome: Sendable {
        case files([URL])
        case scriptError
        case emptySelection
        case writeFailed
    }

    static let unreadableFileMessage = "Die gezogene Datei konnte nicht gelesen werden."

    /// German message for a failed export; nil for `.files`.
    static func errorMessage(for outcome: Outcome) -> String? {
        switch outcome {
        case .files: nil
        case .scriptError: "Zugriff auf Mail wurde verweigert. Erlaube ihn unter Systemeinstellungen > Datenschutz & Sicherheit > Automation."
        case .emptySelection: "In Mail ist keine Nachricht ausgewählt."
        case .writeFailed: unreadableFileMessage
        }
    }

    /// Runs the AppleScript and writes each returned message source to a temp .eml file.
    /// Distinguishes a script error (access problem) from an empty selection.
    nonisolated static func export() -> Outcome {
        guard let sources = runSelectionSources() else { return .scriptError }
        guard !sources.isEmpty else { return .emptySelection }

        let destinationDir = makeTempDirectory()
        var urls: [URL] = []
        for (index, source) in sources.enumerated() {
            let data = source.data(using: .utf8) ?? source.data(using: .isoLatin1) ?? Data()
            let url = destinationDir.appendingPathComponent("message-\(index + 1).eml")
            if (try? data.write(to: url)) != nil {
                urls.append(url)
            }
        }
        return urls.isEmpty ? .writeFailed : .files(urls)
    }

    /// Creates a fresh temp subdirectory named "MailToPDF-<UUID>" (ConvertModel's cleanup relies on the prefix).
    nonisolated static func makeTempDirectory() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MailToPDF-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Uses `NSAppleScript` (not `osascript`) so the TCC automation prompt attributes to this app.
    private nonisolated static func runSelectionSources() -> [String]? {
        let source = """
        tell application "Mail"
            set msgList to selection
            set srcList to {}
            repeat with m in msgList
                set end of srcList to (source of m) as string
            end repeat
            return srcList
        end tell
        """
        guard let script = NSAppleScript(source: source) else { return nil }
        var errorInfo: NSDictionary?
        let result = script.executeAndReturnError(&errorInfo)
        if errorInfo != nil { return nil }

        let count = result.numberOfItems
        guard count > 0 else { return [] }
        var sources: [String] = []
        for index in 1...count {
            if let value = result.atIndex(index)?.stringValue {
                sources.append(value)
            }
        }
        return sources
    }
}
