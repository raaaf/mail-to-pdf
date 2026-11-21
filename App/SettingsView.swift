import DesignKit
import SwiftUI

/// Settings window opened from the menubar icon's right-click menu: grouped settings (general,
/// saving) above a minimal about/credit block.
struct SettingsView: View {
    @State private var loginItems = LoginItemManager()
    @AppStorage(PDFRenderer.loadRemoteContentKey) private var loadRemoteContent = false
    @AppStorage(AppSettings.outputFolderPathKey) private var outputFolderPath = ""
    @AppStorage(AppSettings.filenameTemplateKey) private var filenameTemplate = FilenameTemplate.defaultTemplate
    @AppStorage(AppSettings.mergeAttachmentsKey) private var mergeAttachments = false
    @AppStorage(AppSettings.saveAllAttachmentsKey) private var saveAllAttachments = false

    private var versionString: String {
        let info = Bundle.main.infoDictionary
        let shortVersion = info?["CFBundleShortVersionString"] as? String ?? "-"
        let build = info?["CFBundleVersion"] as? String ?? "-"
        return "Version \(shortVersion) (\(build))"
    }

    private var folderLabel: String {
        outputFolderPath.isEmpty ? "Jedes Mal fragen" : (outputFolderPath as NSString).abbreviatingWithTildeInPath
    }

    /// Example name for the current template, rendered with fixed sample values.
    private var filenamePreview: String {
        let date = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 11, day: 3))
        return FilenameTemplate.render(
            filenameTemplate.isEmpty ? FilenameTemplate.defaultTemplate : filenameTemplate,
            values: FilenameValues(date: date, merchant: "Apple", amount: "29,37 EUR",
                                   subject: "Ihre Rechnung", sender: "Apple <no_reply@email.apple.com>"))
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Allgemein") {
                    Toggle("Bei Anmeldung starten", isOn: Binding(
                        get: { loginItems.isEnabled },
                        set: { loginItems.setEnabled($0) }
                    ))
                    Text("Funktioniert zuverlässig, wenn die App im Programme-Ordner liegt.")
                        .dk(.micro)

                    Toggle("Externe Bilder laden", isOn: $loadRemoteContent)
                    Text("Aus: keine Tracking-Pixel, Bilder von Servern fehlen im PDF.")
                        .dk(.micro)
                }

                Section("Speichern") {
                    LabeledContent("Speicherort") {
                        HStack {
                            Text(folderLabel)
                                .dk(.small, tone: .secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Button("Ordner wählen…", action: chooseFolder)
                                .buttonStyle(.dkSecondary)
                            if !outputFolderPath.isEmpty {
                                Button("Zurücksetzen") { outputFolderPath = "" }
                                    .buttonStyle(.dkGhost)
                            }
                        }
                    }

                    TextField("Dateiname", text: $filenameTemplate)
                        .dkField()
                    Text("Platzhalter: {Datum} {Händler} {Betrag} {Betreff} {Absender}")
                        .dk(.micro)
                    Text("Beispiel: \(filenamePreview)")
                        .dk(.micro)

                    Toggle("PDF-Anhänge in die PDF einfügen", isOn: $mergeAttachments)
                    Toggle("Alle Anhänge sichern", isOn: $saveAllAttachments)
                    Text("Ohne eingebettete Bilder und Signaturen.")
                        .dk(.micro)
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)

            VStack(spacing: DKSpacing.dense) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 64, height: 64)
                    .accessibilityHidden(true)
                Text("MailToPDF")
                    .dk(.title)
                Text(versionString)
                    .dk(.micro)
                DKDivider()
                Text("Gestaltet und entwickelt von Rafael Alex")
                    .dk(.body)
                Link("rafaelalex.de", destination: URL(string: "https://rafaelalex.de")!)
                    .dkTypography(.body, tone: .primary)
                    .underline()
            }
            .padding(.horizontal, DKSpacing.screenPadding)
            .padding(.bottom, DKSpacing.screenPadding)
        }
        .frame(width: 420)
        // Escape closes the window; this is the only keyboard close path since LSUIElement apps
        // show no menu bar to hang a Close item off directly.
        .onExitCommand { NSApp.keyWindow?.close() }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Auswählen"
        if panel.runModal() == .OK, let url = panel.url {
            outputFolderPath = url.path
        }
    }
}
