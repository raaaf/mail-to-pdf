import DesignKit
import DesignTokens
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    let model: ConvertModel
    @State private var isTargeted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.self) private var environment

    let onOpenSettings: () -> Void
    let onQuit: () -> Void

    init(model: ConvertModel, onOpenSettings: @escaping () -> Void, onQuit: @escaping () -> Void) {
        self.model = model
        self.onOpenSettings = onOpenSettings
        self.onQuit = onQuit
    }

    var body: some View {
        dropZone
            .frame(minWidth: 340, minHeight: 340)
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [UTType(filenameExtension: "eml")!, .emailMessage]
        if panel.runModal() == .OK {
            model.handle(panel.urls)
        }
    }

    // MARK: - Drop zone

    private var dropZone: some View {
        ZStack {
            RoundedRectangle(cornerRadius: DKRadius.large, style: .continuous)
                .fill(isTargeted ? DesignTokens.Palette.accentTint : DesignTokens.Palette.surfaceGround)
            RoundedRectangle(cornerRadius: DKRadius.large, style: .continuous)
                .strokeBorder(
                    isTargeted ? DesignTokens.Palette.accent : DesignTokens.Palette.borderControl,
                    style: StrokeStyle(lineWidth: 2, dash: [9, 7]))
            ViewThatFits(in: .vertical) {
                stateContent
                ScrollView(.vertical) {
                    stateContent
                }
            }
            .padding(DKSpacing.screenPadding)
            .multilineTextAlignment(.center)
            .dkAnimation(.content, value: model.state)
        }
        .padding(DKSpacing.block)
        .overlay {
            MailDropView(
                onTargeted: { isTargeted = $0 },
                onFiles: { model.handle($0) },
                onError: { model.fail($0) },
                onDropStarted: { model.beginReceiving() }
            )
        }
        .overlay(alignment: .bottomTrailing) { optionsMenu }
        .dkAnimation(.content, value: isTargeted)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Ablagebereich für E-Mails")
        .accessibilityValue(accessibilityStateValue)
        .accessibilityHint("Ziehe eine E-Mail aus Apple Mail hierher oder wähle eine .eml-Datei aus, um sie als PDF zu speichern")
    }

    private var optionsMenu: some View {
        Menu {
            Button("Einstellungen…", action: onOpenSettings)
            Button("Beenden", action: onQuit)
        } label: {
            Image(systemName: "gearshape")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(DKSpacing.block + DKSpacing.dense)
        .accessibilityLabel("Optionen")
    }

    // MARK: - State-driven center content

    /// Swaps between the icon/title/subtitle content and the PDF preview card as a whole, so the
    /// preview can slide in "out of the envelope" instead of morphing individual pieces.
    private var stateContent: some View {
        Group {
            if case .saving(let preview, let pages) = model.state {
                previewCard(image: preview, pages: pages)
                    .transition(previewTransition)
            } else {
                defaultStateContent
                    .transition(reduceMotion ? .identity : .opacity)
            }
        }
    }

    private var previewTransition: AnyTransition {
        ConvertModel.previewTransition(reduceMotion: reduceMotion)
    }

    private var defaultStateContent: some View {
        VStack(spacing: DKSpacing.dense) {
            icon
                .font(DKTypography.display.font(size: Self.iconSize, in: environment))
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                .accessibilityHidden(true)
            Text(title)
                .dk(.title)
            subtitleText
            if case .converting = model.state {
                ProgressView().progressViewStyle(.dk)
                Button("Abbrechen") { model.cancel() }
                    .buttonStyle(.dkSecondary)
                    .keyboardShortcut(.cancelAction)
            } else if case .failed = model.state {
                Button("Schließen") { model.dismissFailure() }
                    .buttonStyle(.dkSecondary)
                    .keyboardShortcut(.cancelAction)
            } else {
                Button("Datei auswählen…") { chooseFiles() }
                    .buttonStyle(.dkPrimary)
                    .keyboardShortcut("o", modifiers: .command)
            }
            if case .idle = model.state {
                Text(".eml · Nachricht aus Apple Mail")
                    .dk(.micro)
            }
        }
    }

    /// The "saving" state: a page-1 thumbnail with a page-count caption. No icon slot and no
    /// buttons here, the save panel sheet above it owns the save/cancel actions.
    private func previewCard(image: NSImage, pages: Int) -> some View {
        VStack(spacing: DKSpacing.item) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: 220, maxHeight: 300)
                .clipShape(RoundedRectangle(cornerRadius: DKRadius.small, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: DKRadius.small, style: .continuous)
                        .strokeBorder(DesignTokens.Palette.borderDefault)
                }
                .accessibilityHidden(true)
            Text(ConvertModel.pageCountLabel(pages))
                .dk(.body)
        }
    }

    private static let iconSize: CGFloat = 54

    @ViewBuilder
    private var icon: some View {
        switch model.state {
        case .idle:
            Image(systemName: "envelope.arrow.triangle.branch")
                .foregroundStyle(isTargeted ? DesignTokens.Palette.accent : DesignTokens.Palette.textTertiary)
                .scaleEffect(isTargeted && !reduceMotion ? 1.08 : 1)
        case .saving:
            Image(systemName: "envelope.open")
                .foregroundStyle(DesignTokens.Palette.textPrimary)
        case .converting:
            if let display = model.state.display {
                Image(systemName: display.symbol)
                    .foregroundStyle(DesignTokens.Palette.textPrimary)
                    .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
            }
        case .done:
            if let display = model.state.display {
                if reduceMotion {
                    Image(systemName: display.symbol).foregroundStyle(DesignTokens.Palette.semanticAvailableText)
                } else {
                    Image(systemName: display.symbol)
                        .foregroundStyle(DesignTokens.Palette.semanticAvailableText)
                        .symbolEffect(.bounce, options: .nonRepeating, value: model.state)
                }
            }
        case .failed:
            if let display = model.state.display {
                Image(systemName: display.symbol).foregroundStyle(DesignTokens.Palette.semanticDangerText)
            }
        case .cancelled:
            if let display = model.state.display {
                Image(systemName: display.symbol).foregroundStyle(DesignTokens.Palette.textTertiary)
            }
        }
    }

    private var title: String {
        switch model.state {
        case .idle: "E-Mail hierher ziehen"
        case .saving: "Speicherort wählen"
        case .converting, .done, .failed, .cancelled: model.state.display?.title ?? ""
        }
    }

    private var subtitleText: some View {
        Text(subtitleString)
            .dk(.body, tone: subtitleTone)
            .lineLimit(subtitleTruncates ? 1 : nil)
            .truncationMode(.middle)
    }

    private var subtitleString: String {
        switch model.state {
        case .idle: "und sie wird als PDF gespeichert"
        case .converting(let name): name
        case .saving(_, let pages): ConvertModel.pageCountLabel(pages)
        case .done(let name): name
        case .failed(let message): message
        case .cancelled: "Es wurde kein PDF gespeichert."
        }
    }

    private var subtitleTone: DKTextTone {
        if case .failed = model.state { return .primary }
        return .secondary
    }

    private var subtitleTruncates: Bool {
        switch model.state {
        case .converting, .done: true
        default: false
        }
    }

    private var accessibilityStateValue: String {
        switch model.state {
        case .idle: ""
        case .converting: "Verarbeitung läuft"
        case .saving(_, let pages): "Vorschau bereit, \(pages) Seiten, Speichern-Dialog geöffnet"
        case .done: "Erfolgreich gespeichert"
        case .failed(let message): message
        case .cancelled: "Abgebrochen"
        }
    }
}
