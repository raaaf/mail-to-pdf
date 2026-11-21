import Foundation

/// Typed access to the user's output preferences. The keys are shared with the `@AppStorage`
/// bindings in SettingsView.
enum AppSettings {
    static let outputFolderPathKey = "outputFolderPath"
    static let filenameTemplateKey = "filenameTemplate"
    static let mergeAttachmentsKey = "mergeAttachments"
    static let saveAllAttachmentsKey = "saveAllAttachments"

    static var outputFolderPath: String? {
        let path = UserDefaults.standard.string(forKey: outputFolderPathKey)
        return path?.isEmpty == false ? path : nil
    }

    static var filenameTemplate: String {
        let template = UserDefaults.standard.string(forKey: filenameTemplateKey)
        return template?.isEmpty == false ? template! : FilenameTemplate.defaultTemplate
    }

    static var mergeAttachments: Bool {
        UserDefaults.standard.bool(forKey: mergeAttachmentsKey)
    }

    static var saveAllAttachments: Bool {
        UserDefaults.standard.bool(forKey: saveAllAttachmentsKey)
    }

    /// The default folder, only when it still exists, is a directory and is writable.
    static var outputFolder: URL? {
        guard let path = outputFolderPath else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue,
              FileManager.default.isWritableFile(atPath: path) else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }
}
