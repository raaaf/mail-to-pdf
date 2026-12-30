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
            model.handleChosen(panel.urls)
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
            DKIcon(kit: .gear, size: .sm)
                .padding(DKSpacing.item)
                .contentShape(.rect)
        }
        // Not `.borderlessButton`: AppKit draws that label at the asset's native 24 pt and ignores the icon size.
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(DKSpacing.block + DKSpacing.dense - DKSpacing.item)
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
        guard !reduceMotion else { return .identity }
        return .asymmetric(
            insertion: .move(edge: .bottom).combined(with: .scale(scale: 0.85)).combined(with: .opacity),
            removal: .opacity
        )
    }

    private var defaultStateContent: some View {
        VStack(spacing: DKSpacing.dense) {
            StateIcon(state: model.state, isTargeted: isTargeted)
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
    /// buttons here, the save panel above it owns the save/cancel actions.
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

    private var title: String {
        switch model.state {
        case .idle: "E-Mail hierher ziehen"
        case .saving, .converting, .done, .failed, .cancelled: model.state.display?.title ?? ""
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
        case .idle, .saving: "und sie wird als PDF gespeichert"
        case .converting(let name): name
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
