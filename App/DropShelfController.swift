import AppKit
import DesignKit
import DesignTokens
import Observation
import QuartzCore
import SwiftUI

/// Drives the drop zone's highlight state from `DropTargetView`'s plain closure callback.
@Observable
private final class ShelfHighlightModel {
    var isTargeted = false
}

/// Pure geometry for the fixed drop zone: grown out of the notch on notch screens, a pill just
/// below the menu bar elsewhere.
enum NotchGeometry {
    static let cornerRadius: CGFloat = 20

    static func hasNotch(_ screen: NSScreen) -> Bool {
        screen.safeAreaInsets.top > 0
            && screen.auxiliaryTopLeftArea != nil
            && screen.auxiliaryTopRightArea != nil
    }

    /// Height of the notch (zero on screens without one).
    static func notchHeight(_ screen: NSScreen) -> CGFloat {
        hasNotch(screen) ? screen.safeAreaInsets.top : 0
    }

    /// The gap between the two auxiliary top areas. Derived from their widths so it does not
    /// depend on which coordinate space those rects are reported in.
    private static func notchRect(_ screen: NSScreen) -> NSRect? {
        guard hasNotch(screen),
              let left = screen.auxiliaryTopLeftArea,
              let right = screen.auxiliaryTopRightArea else { return nil }
        let height = screen.safeAreaInsets.top
        let width = screen.frame.width - left.width - right.width
        return NSRect(x: screen.frame.minX + left.width, y: screen.frame.maxY - height, width: width, height: height)
    }

    static func frame(for screen: NSScreen, expanded: Bool) -> NSRect {
        if let notch = notchRect(screen) {
            guard expanded else { return notch }
            let size = NSSize(width: max(notch.width + 120, 320), height: notch.height + 110)
            return NSRect(x: notch.midX - size.width / 2, y: screen.frame.maxY - size.height,
                          width: size.width, height: size.height)
        }
        let size = NSSize(width: 300, height: expanded ? 96 : 0)
        return NSRect(x: screen.frame.midX - size.width / 2, y: screen.visibleFrame.maxY - 6 - size.height,
                      width: size.width, height: size.height)
    }
}

/// Outline open at the top (down the left side, around both bottom corners, up the right side),
/// so the notch drop zone does not draw a line along the screen edge. Inset by 1 so a 2 pt stroke
/// is not clipped.
private struct OpenTopOutline: Shape {
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: 1, dy: 1)
        var path = Path()
        path.move(to: CGPoint(x: r.minX, y: r.minY))
        path.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.maxX, y: r.maxY), radius: radius)
        path.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.maxX, y: r.minY), radius: radius)
        path.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        return path
    }
}

/// The drop zone's content: idle prompt or converting progress. Every other state hides the
/// panel; results and errors are shown by the status item and the popover.
private struct ShelfContentView: View {
    let model: ConvertModel
    let highlight: ShelfHighlightModel
    let isNotch: Bool
    let topInset: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.self) private var environment

    var body: some View {
        ZStack {
            background
            content
                .padding(.horizontal, DKSpacing.block)
                .padding(.top, topInset + DKSpacing.item)
                .padding(.bottom, DKSpacing.dense)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The notch is black, so its content always renders in the dark scheme.
        .environment(\.colorScheme, isNotch ? .dark : systemScheme)
        .contentShape(Rectangle())
        .dkAnimation(.content, value: highlight.isTargeted)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Ablage für E-Mails")
    }

    private var ringColor: Color {
        highlight.isTargeted ? DesignTokens.Palette.accent : DesignTokens.Palette.borderControl
    }

    @ViewBuilder
    private var background: some View {
        if isNotch {
            let shape = UnevenRoundedRectangle(bottomLeadingRadius: NotchGeometry.cornerRadius,
                                               bottomTrailingRadius: NotchGeometry.cornerRadius)
            shape.fill(.black)
            if highlight.isTargeted {
                OpenTopOutline(radius: NotchGeometry.cornerRadius)
                    .stroke(DesignTokens.Palette.accent, lineWidth: 2)
            }
        } else {
            let shape = RoundedRectangle(cornerRadius: NotchGeometry.cornerRadius, style: .continuous)
            shape.fill(DesignTokens.Palette.surfaceElevated)
            shape.strokeBorder(ringColor, lineWidth: 2)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .idle:
            idleContent
                .transition(reduceMotion ? .identity : .opacity)
        case .converting(let name):
            convertingContent(name: name)
                .transition(reduceMotion ? .identity : .opacity)
        default:
            // A drag during the 3 s done/cancelled window still gets the drop prompt, not a blank panel.
            idleContent
                .transition(reduceMotion ? .identity : .opacity)
        }
    }

    private var idleTone: DKTextTone {
        highlight.isTargeted ? .custom(DesignTokens.Palette.textAccentDisplay) : .primary
    }

    private var idleContent: some View {
        VStack(spacing: DKSpacing.text) {
            Image(systemName: "envelope.arrow.triangle.branch")
                .font(DKTypography.display.font(size: Self.iconSize, in: environment))
                .foregroundStyle(idleTone.color)
            Text("Hier ablegen")
                .dk(.small, strong: true, tone: idleTone)
        }
    }

    private static let iconSize: CGFloat = 26

    private func convertingContent(name: String) -> some View {
        VStack(spacing: DKSpacing.text) {
            HStack(spacing: DKSpacing.text) {
                ProgressView().progressViewStyle(.dk)
                if let display = model.state.display {
                    Text(display.title)
                        .dk(.small, strong: true, tone: .primary)
                }
            }
            Text(name)
                .dk(.micro, tone: .secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            // Mouse-only affordance: the panel is `.nonactivatingPanel`, so it never has key
            // status for `.keyboardShortcut(.cancelAction)` to reach.
            Button("Abbrechen") { model.cancel() }
                .buttonStyle(.dkSecondary)
                .controlSize(.small)
        }
    }
}

/// A drop zone at a fixed place that appears when the user starts dragging a Mail message or
/// `.eml` file anywhere in the system, so they don't have to aim for the menubar icon: grown out
/// of the notch at the top center of the screen under the cursor, or a pill at the same spot just
/// below the menu bar on screens without a notch. It does not follow the cursor. Detects
/// relevant drags by polling the system drag pasteboard from global mouse-drag monitors, the same
/// technique used by menubar utilities that don't want to register as a full drag destination
/// everywhere; this needs no Accessibility permission. It only shows the idle prompt and the
/// converting progress; the moment the model leaves those states (saving, done, cancelled,
/// failed) it hides, and the status item and popover show the result.
@MainActor
final class DropShelfController {
    private static let fadeDuration: TimeInterval = 0.25
    private static let hideDelay: Double = 0.25

    private let model: ConvertModel
    private let highlight = ShelfHighlightModel()

    /// Created once and reused for the controller's lifetime, never deallocated in between shows.
    /// The Mail drop path (`receiveMailSelection`) runs an AppleScript for up to ~2s and holds its
    /// `DropTargetView` only weakly; if `hideShelf` tore down the panel/view hierarchy in between,
    /// that weak reference would go nil mid-flight and silently drop the converted mail.
    private lazy var panel: NSPanel = makePanel()
    /// The screen the panel was last shown on, so the hide animation shrinks back into the same notch.
    private var shelfScreen: NSScreen?

    // Plain opaque monitor tokens (never touched concurrently: only assigned on the main actor in
    // `installMonitors`, only read in the nonisolated `deinit`), so `nonisolated(unsafe)` is safe
    // and lets `deinit` (which can't be MainActor-isolated, per Swift 6) remove them.
    private nonisolated(unsafe) var globalDragMonitor: Any?
    private nonisolated(unsafe) var globalUpMonitor: Any?
    private nonisolated(unsafe) var localUpMonitor: Any?
    private var lastSeenChangeCount = -1
    private var hideTask: Task<Void, Never>?
    /// True from the first relevant drag sample until the mouse button goes up; keeps a pending
    /// idle-hide from hiding the drop zone in the middle of a drag.
    private var dragActive = false
    /// Allocated once and reused for every `.leftMouseDragged` sample instead of standing up a
    /// fresh `NSPasteboard` per event, which fires continuously for the duration of a drag.
    private let dragPasteboard = NSPasteboard(name: .drag)
    private var fadeTask: Task<Void, Never>?
    private var fadeState: FadeState = .hidden

    private enum FadeState {
        case hidden, showing, visible, hiding
    }

    init(model: ConvertModel) {
        self.model = model
        installMonitors()
        model.onStateChange { [weak self] in self?.handleModelStateChange() }
    }

    deinit {
        if let globalDragMonitor { NSEvent.removeMonitor(globalDragMonitor) }
        if let globalUpMonitor { NSEvent.removeMonitor(globalUpMonitor) }
        if let localUpMonitor { NSEvent.removeMonitor(localUpMonitor) }
    }

    // MARK: - Drag detection

    /// Only a global monitor for drag movement: a drag started inside our own popover doesn't
    /// need the drop zone, and simply not monitoring local drags is the simplest way to ignore it.
    /// Mouse-up is monitored both locally and globally, so the drop zone always gets a hide check
    /// whether the drop lands inside our own app or elsewhere.
    private func installMonitors() {
        globalDragMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged]) { [weak self] event in
            self?.handleDragged(event)
        }
        globalUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] _ in
            self?.dragActive = false
            self?.scheduleHide()
        }
        localUpMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] event in
            self?.dragActive = false
            self?.scheduleHide()
            return event
        }
    }

    private func handleDragged(_ event: NSEvent) {
        let changeCount = dragPasteboard.changeCount
        guard changeCount != lastSeenChangeCount else { return }
        lastSeenChangeCount = changeCount
        guard isRelevantDrag(dragPasteboard) else { return }
        dragActive = true
        // A new drag supersedes a failure that is still showing.
        if case .failed = model.state { model.dismissFailure() }
        hideTask?.cancel()
        hideTask = nil
        showShelf()
    }

    /// Checked cheapest-first and, for anything but a genuine file URL, stops at type-only
    /// lookups: `readObjects` decodes and materializes the pasteboard's actual payload (text,
    /// image data, etc.), and this monitor sees essentially every drag happening anywhere in the
    /// system, not just ones meant for us. Only a pasteboard that already advertises `.fileURL`
    /// is worth paying that cost on, to check whether it's specifically an `.eml`.
    private func isRelevantDrag(_ pasteboard: NSPasteboard) -> Bool {
        if pasteboard.types?.contains(DropTargetView.mailMessageTransferType) == true {
            return true
        }
        if DropTargetView.hasEmailFilePromise(pasteboard) {
            return true
        }
        guard pasteboard.types?.contains(.fileURL) == true else { return false }
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] {
            return urls.contains { $0.pathExtension.lowercased() == "eml" }
        }
        return false
    }

    /// Hides after a short delay, but only if the model is idle by then: a drag that ended without
    /// dropping on the drop zone leaves the model idle, so this fires; a drop that's still being
    /// processed (converting) is left alone. The same delayed re-check is reused by
    /// `handleModelStateChange` when the model returns to idle on its own, so there is exactly one
    /// hide-scheduling implementation for both triggers.
    private func scheduleHide(after delay: Double = DropShelfController.hideDelay) {
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, !self.dragActive else { return }
            guard self.model.state == .idle else { return }
            self.hideShelf(animated: true)
        }
    }

    /// The drop zone only shows idle and converting. Any other state hides it; results and errors
    /// are the status item's and the popover's job, so a failure is never displayed twice.
    private func handleModelStateChange() {
        guard fadeState != .hidden else { return }
        switch model.state {
        case .idle:
            scheduleHide()
        case .converting:
            break
        case .saving:
            // Must complete synchronously (not the animated/Task-spawning path): `presentSavePanel`
            // calls `runModal()` right after this state is set, which blocks the MainActor, so any
            // hide work still queued as a separate Task would never run until the save panel closes.
            hideShelf(animated: false)
        default:
            hideShelf(animated: true)
        }
    }

    // MARK: - Drop zone panel

    /// Picks the screen under the cursor at show time.
    private func targetScreen() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) }) ?? NSScreen.main
    }

    private var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// Reuses the existing panel, just re-framing and fading it in. Guards against a redundant
    /// double-show via `fadeState` rather than `panel.isVisible`: the panel stays `isVisible` for
    /// the whole fade-out started by `hideShelf`, so a relevant drag arriving in that
    /// window would otherwise be swallowed here, then still get hidden out from under it once the
    /// in-flight fade-out's `orderOut` finally runs. Cancelling that fade task before it can reach
    /// its `orderOut` closes both holes.
    private func showShelf() {
        guard fadeState == .hidden || fadeState == .hiding else { return }
        guard let screen = targetScreen() else { return }
        let wasHiding = fadeState == .hiding
        fadeTask?.cancel()
        fadeTask = nil
        fadeState = .showing
        shelfScreen = screen
        let isNotch = NotchGeometry.hasNotch(screen)
        // Rebuild the content for the (possibly different) screen; the hosting view, and the
        // drop view inside it, stay the same objects.
        hostingView.rootView = makeContent(for: screen)
        panel.hasShadow = !isNotch
        let expandedFrame = NotchGeometry.frame(for: screen, expanded: true)
        let growsFromNotch = isNotch && !reduceMotion
        // Only reset to the start state when starting from genuinely hidden; a cancelled
        // fade-out is already partway visible, and snapping it back first would flash.
        if !wasHiding {
            panel.alphaValue = 0
            panel.setFrame(growsFromNotch ? NotchGeometry.frame(for: screen, expanded: false) : expandedFrame, display: false)
        }
        panel.orderFrontRegardless()
        fadeTask = Task { [weak self] in
            guard let self else { return }
            await self.animate(frame: growsFromNotch ? expandedFrame : nil, alpha: 1)
            guard !Task.isCancelled else { return }
            self.fadeState = .visible
        }
    }

    /// Only fades/orders the panel out; never releases it or its view hierarchy. See the `panel`
    /// property's doc comment for why the panel must survive across hides.
    private func hideShelf(animated: Bool) {
        hideTask?.cancel()
        hideTask = nil
        guard fadeState == .visible || fadeState == .showing else { return }
        fadeTask?.cancel()
        fadeTask = nil
        guard animated else {
            fadeState = .hidden
            panel.orderOut(nil)
            return
        }
        fadeState = .hiding
        var collapsedFrame: NSRect?
        if let screen = shelfScreen, NotchGeometry.hasNotch(screen), !reduceMotion {
            collapsedFrame = NotchGeometry.frame(for: screen, expanded: false)
        }
        fadeTask = Task { [weak self] in
            guard let self else { return }
            await self.animate(frame: collapsedFrame, alpha: 0)
            // If `showShelf` cancelled this in the meantime, it has already taken over the
            // panel (re-framed, re-shown, fading back in); ordering it out here would hide
            // the drop zone out from under that new, still-active drag.
            guard !Task.isCancelled else { return }
            self.fadeState = .hidden
            self.panel.orderOut(nil)
        }
    }

    /// Fades the panel to `alpha` and, when `frame` is given, animates the frame along with it,
    /// awaiting completion via the `async` overload of `runAnimationGroup`. Deliberately not the
    /// `completionHandler:` overload: that parameter is typed `@Sendable`, so its closure cannot
    /// capture an AppKit object like `panel`. Reduce Motion (or no `frame`) means fade only.
    private func animate(frame: NSRect?, alpha: CGFloat) async {
        let panel = self.panel
        guard !reduceMotion else {
            panel.alphaValue = alpha
            return
        }
        await NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.fadeDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = alpha
            if let frame {
                panel.animator().setFrame(frame, display: true)
            }
        }
    }

    private lazy var hostingView = NSHostingView(rootView: makeContent(for: NSScreen.main))

    private func makeContent(for screen: NSScreen?) -> ShelfContentView {
        let isNotch = screen.map(NotchGeometry.hasNotch) ?? false
        return ShelfContentView(model: model, highlight: highlight, isNotch: isNotch,
                                topInset: screen.map(NotchGeometry.notchHeight) ?? 0)
    }

    private func makePanel() -> NSPanel {
        let initialSize = NSSize(width: 300, height: 96)
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        // One level above the status bar so it can overlap the notch / menu-bar region.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true

        hostingView.frame = NSRect(origin: .zero, size: initialSize)
        hostingView.autoresizingMask = [.width, .height]
        panel.contentView = hostingView

        // Covers the whole panel (autoresizing), including the expanded frame.
        let dropView = DropTargetView(frame: hostingView.bounds)
        dropView.autoresizingMask = [.width, .height]
        dropView.onTargeted = { [weak self] targeted in
            self?.highlight.isTargeted = targeted
        }
        dropView.onDropStarted = { [weak self] in
            // Cancel any pending hide immediately, synchronously with the drop: the AppleScript
            // Mail import can take 0.5-2s before `onFiles` fires, and the mouse-up-triggered
            // `scheduleHide` would otherwise see `.idle` at its +0.25s fire time and hide the
            // drop zone out from under the import. `beginReceiving` flips state to `.converting`
            // right away, so that fire-time idle check fails too, belt and suspenders.
            self?.hideTask?.cancel()
            self?.model.beginReceiving()
        }
        dropView.onFiles = { [weak self] urls in
            // Deliberately does not hide: the drop zone shows the converting progress in place,
            // and hides itself once the model leaves idle/converting.
            NSApp.activate(ignoringOtherApps: true)
            self?.model.handle(urls)
        }
        dropView.onError = { [weak self] message in
            self?.model.fail(message)
        }
        hostingView.addSubview(dropView)

        return panel
    }
}
