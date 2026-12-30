import AppKit
import RevzenCore

/// Shows the window preview for the hovered Dock icon and hides it when the
/// pointer leaves both the icon and the panel.
@MainActor
final class PreviewController {
    private let dock: DockAX
    private let directory: AppDirectory
    private let snapshots: WindowSnapshotter
    private let model = PreviewModel()
    private lazy var panel = PreviewPanel(model: model)
    private lazy var hover = DockHoverObserver(dock: dock) { [weak self] item in self?.hoverChanged(item) }

    /// Reports when a window of the previewed app is minimized or restored.
    private lazy var windowState = WindowStateObserver { [weak self] in self?.windowStateChanged() }
    /// Runs when the user chooses a window, with the pid of its app.
    var onWindowSelected: (@MainActor (pid_t) -> Void)?

    /// Receives pointer moves from the event tap while a preview is pending or shown.
    private(set) lazy var pointer = PointerTracker { [weak self] point in self?.pointerMoved(to: point) }

    /// How often the windows of an app without any are listed again while the
    /// pointer moves over its icon.
    private static let emptyRetryInterval: Duration = .seconds(1)

    /// The icon the pending or shown preview belongs to.
    private var anchor: DockItem?
    private var hoverState = HoverState<DockItem>()
    private var region = PreviewRegion()
    private var pending: Task<Void, Never>?

    init(dock: DockAX, directory: AppDirectory, snapshots: WindowSnapshotter) {
        self.dock = dock
        self.directory = directory
        self.snapshots = snapshots
        model.onSelect = { [weak self] window in self?.select(window) }
        model.onClose = { [weak self] window in self?.close(window) }
    }

    func start() {
        hover.start()
    }

    /// Re-registers the hover observer with a relaunched Dock.
    func dockRelaunched() {
        // The icons of the old Dock process are gone.
        hoverState = HoverState()
        hide(reason: "the Dock relaunched")
        hover.start()
    }

    func stop() {
        hover.stop()
        hide(reason: "services stopped")
    }

    /// The Dock menu of an icon opened. The preview hides and stays hidden
    /// for that icon, as on Windows.
    func dockMenuOpened() {
        hoverState.menuOpened()
        hide(reason: "the Dock menu opened")
        updateTracking()
    }

    /// A notification alone cancels nothing: the Dock also posts one when
    /// the pointer moves from the icon into the panel, and the capture of
    /// the open panel must finish. A new preview or a hide cancels.
    private func hoverChanged(_ item: DockItem?) {
        let point = Self.pointerLocation
        let inside = item.map { Self.hitArea($0.frame).contains(point) } ?? false
        // Without a target the pointer may be on its way into the icon or the
        // panel, or out of the Dock. pointerMoved decides.
        let target = hoverState.dockNotified(item, pointerInside: inside)
        DebugLog.event(
            .hover,
            "\(item?.logName ?? "none") pointer=\(point.logText) "
                + "icon=\(item.map { "\(Int($0.frame.minY))..\(Int($0.frame.maxY))" } ?? "-") inside=\(inside) -> "
                + (target.map { "preview \($0.logName)" } ?? "no preview, the pointer decides"))
        if let target {
            schedule(target)
        }
        updateTracking()
    }

    /// The app of the icon. An app can get its Dock icon without a launch
    /// notification, so an unknown one is looked up again. The pointer is on
    /// the icon before any click or scroll, so those find the app too.
    private func runningApp(for item: DockItem) -> RunningApp? {
        guard item.appURL != nil else { return nil }
        if let app = dock.runningApp(for: item, in: directory) { return app }
        directory.refreshApps(from: .shared)
        return dock.runningApp(for: item, in: directory)
    }

    private func schedule(_ item: DockItem) {
        let settings = directory.settings
        guard settings.showPreviews, let app = runningApp(for: item), !directory.isExcluded(app) else {
            DebugLog.event(.preview, "\(item.logName): previews off, not running or excluded, no preview")
            // The preview of the icon the pointer came from would stay open
            // over this one.
            hoverState.hoveredHasNoPreview()
            hide(reason: "\(item.logName) has no preview")
            return
        }
        guard item != anchor || !panel.isVisible else {
            DebugLog.event(.preview, "\(item.logName): preview already shown")
            return
        }
        // Moving between icons with the panel open switches at once, as on Windows.
        let delay: Duration = panel.isVisible ? .zero : .milliseconds(settings.hoverDelayMs)
        DebugLog.event(.preview, "\(app.logName): preview in \(delay)")
        anchor = item
        updateTracking()
        pending?.cancel()
        pending = Task { [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return  // cancelled by a newer hover
            }
            await self?.show(app, for: item)
        }
    }

    /// `afterClose` is true when a window was closed from this preview.
    private func show(_ app: RunningApp, for item: DockItem, afterClose: Bool = false) async {
        let pid = app.pid
        windowState.observe(pid)
        let includeOtherSpaces = directory.settings.showOtherSpaces
        let windows = await Task.detached {
            WindowService.previewWindows(of: pid, includeOtherSpaces: includeOtherSpaces)
        }.value
        guard !Task.isCancelled else {
            DebugLog.event(.preview, "\(app.logName): preview cancelled while listing windows")
            return
        }
        guard !windows.isEmpty, let screen = Self.screen(containing: item.frame) else {
            await showNothing(reason: windows.isEmpty ? "\(app.logName) has no windows" : "no screen holds the icon")
            return
        }
        DebugLog.event(
            .preview,
            "\(app.logName): show \(windows.count) windows: "
                + windows.map(\.logName).joined(separator: ", "))
        let edge = dock.iconList()?.frame().map { DockEdge.detect(listFrame: $0, screen: screen.cgFrame) } ?? .bottom
        let layout = PreviewLayout(
            count: windows.count,
            edge: edge,
            available: (edge.isVertical ? screen.cgFrame.height : screen.cgFrame.width) - 2 * PanelPlacement.margin
        )
        // Cached images show at once: the last live image of a minimized
        // window, and the previous image of a live window until the new
        // capture arrives.
        model.images = snapshots.cachedImages(for: windows.compactMap(\.windowID))
        DebugLog.event(.preview, "cached images for \(model.images.count) of \(windows.count) windows")
        model.windows = windows
        model.edge = edge
        model.layout = layout
        model.appIcon = NSWorkspace.shared.icon(forFile: app.bundleURL.path)
        region.reset()
        if afterClose {
            region.panelShrank(from: panelFrame)
        }
        place(layout.panelSize, anchor: item, edge: edge, screen: screen)
        panel.orderFrontRegardless()
        await loadImages(for: windows, scale: screen.backingScaleFactor)
    }

    /// The icon stays the anchor for a moment without a panel. Otherwise the
    /// next pointer move over it would list the windows again, many times a
    /// second. A window that opens later still gets its preview.
    private func showNothing(reason: String) async {
        pointer.setPanelFrame(nil)
        panel.orderOut(nil)
        do {
            try await Task.sleep(for: Self.emptyRetryInterval)
        } catch {
            return  // cancelled by a newer hover or a hide
        }
        hide(reason: reason)
    }

    private func loadImages(for windows: [PreviewWindow], scale: CGFloat) async {
        // Each image shows as it arrives: an app with many windows takes
        // about 50 ms per window.
        let images = await snapshots.captureLive(windows, scale: scale) { [weak self] id, image in
            guard let self, !Task.isCancelled, model.windows == windows else { return }
            model.images[id] = image
        }
        guard !Task.isCancelled, model.windows == windows else {
            DebugLog.event(.preview, "live images for \(images.count) windows discarded: the preview changed")
            return
        }
        model.images.merge(images) { _, new in new }
        DebugLog.event(.preview, "live images for \(images.count) of \(windows.count) windows shown")
    }

    private func place(_ size: CGSize, anchor: DockItem, edge: DockEdge, screen: NSScreen) {
        let frame = PanelPlacement.frame(panelSize: size, anchor: anchor.frame, edge: edge, screen: screen.cgFrame)
        panel.setFrame(PanelPlacement.flipped(frame, primaryScreenHeight: NSScreen.primaryHeight), display: true)
        pointer.setPanelFrame(frame)
    }

    private func select(_ window: PreviewWindow) {
        hide(reason: "window selected: \(window.logName)")
        onWindowSelected?(window.window.pid)
        Task.detached { WindowService.focus(window.window) }
    }

    /// Lists the windows again, so the open preview dims a minimized window
    /// and shows a restored one normally.
    private func windowStateChanged() {
        guard panel.isVisible, let anchor, let app = dock.runningApp(for: anchor, in: directory) else { return }
        pending?.cancel()
        pending = Task { [weak self] in await self?.show(app, for: anchor) }
    }

    /// Closes the window, then lists the app's windows again. The list is
    /// read back instead of edited, because the app can refuse the close,
    /// for example with a save dialog.
    private func close(_ window: PreviewWindow) {
        guard let anchor, let app = dock.runningApp(for: anchor, in: directory) else {
            DebugLog.event(.preview, "close of \(window.logName) ignored: the app is gone")
            return
        }
        DebugLog.event(.preview, "closing \(window.logName), then listing \(app.logName) again")
        pending?.cancel()
        if let id = window.windowID {
            snapshots.forget(id)
        }
        pending = Task { [weak self] in
            await Task.detached { WindowService.close(window.window) }.value
            do {
                // The app removes the window from its AX list shortly after the press.
                try await Task.sleep(for: .milliseconds(250))
            } catch {
                return
            }
            await self?.show(app, for: anchor, afterClose: true)
        }
    }

    /// `point` is in top-left global coordinates, as the event tap reports it.
    private func pointerMoved(to point: CGPoint) {
        guard let anchor else {
            if let menuIcon = hoverState.suppressed, !Self.hitArea(menuIcon.frame).contains(point) {
                DebugLog.event(.pointer, "left \(menuIcon.logName) after its menu at \(point.logText)")
                hoverState.pointerLeftSuppressed()
                updateTracking()
            }
            reachOrLeaveHovered(point)
            return
        }
        if let next = hoverState.nextIcon(after: anchor), Self.hitArea(next.frame).contains(point) {
            DebugLog.event(.pointer, "reached \(next.logName) from \(anchor.logName) at \(point.logText)")
            schedule(next)
            return
        }
        if !region.holds(point, icon: anchor.frame, panel: panel.isVisible ? panelFrame : nil) {
            hide(
                reason: "the pointer left \(anchor.logName)\(panel.isVisible ? " and the panel" : "") "
                    + "at \(point.logText)")
        }
    }

    /// With no preview pending or shown: the Dock posts nothing when the
    /// pointer reaches the icon from the edge of the Dock's hover area or
    /// from the gap below it, so the pointer position decides.
    private func reachOrLeaveHovered(_ point: CGPoint) {
        guard let item = hoverState.hovered else { return }
        if Self.hitArea(item.frame).contains(point) {
            guard let target = hoverState.pointerReturned() else { return }
            DebugLog.event(.pointer, "reached \(target.logName) at \(point.logText)")
            schedule(target)
        } else if !Self.nearArea(item.frame).contains(point) {
            DebugLog.event(.pointer, "moved away from \(item.logName) at \(point.logText)")
            hoverState.pointerMovedAway()
            updateTracking()
        }
    }

    private func hide(reason: String) {
        if anchor != nil || panel.isVisible {
            DebugLog.event(.preview, "hide: \(reason)")
        }
        pending?.cancel()
        pending = nil
        anchor = nil
        windowState.stop()
        updateTracking()
        pointer.setPanelFrame(nil)
        panel.orderOut(nil)
    }

    /// Pointer moves matter while a preview is pending or shown, while the
    /// pointer is inside the Dock and may return to the hovered icon, and
    /// until the pointer leaves an icon whose menu opened.
    private func updateTracking() {
        pointer.setActive(anchor != nil || hoverState.hovered != nil || hoverState.suppressed != nil)
    }

    /// The panel in top-left global coordinates.
    private var panelFrame: CGRect {
        PanelPlacement.flipped(panel.frame, primaryScreenHeight: NSScreen.primaryHeight)
    }

    private static func hitArea(_ rect: CGRect) -> CGRect {
        rect.insetBy(dx: -PreviewRegion.tolerance, dy: -PreviewRegion.tolerance)
    }

    /// Around the icon, the pointer is still in the Dock's hover area or in
    /// the gap next to the icon. Past it, the pointer has left.
    private static func nearArea(_ rect: CGRect) -> CGRect {
        rect.insetBy(dx: -rect.width / 2, dy: -rect.height / 2)
    }

    /// The pointer in top-left global coordinates.
    private static var pointerLocation: CGPoint {
        PanelPlacement.flipped(
            CGRect(origin: NSEvent.mouseLocation, size: .zero),
            primaryScreenHeight: NSScreen.primaryHeight
        ).origin
    }

    private static func screen(containing rect: CGRect) -> NSScreen? {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        return NSScreen.screens.first { $0.cgFrame.contains(center) }
    }
}

extension NSScreen {
    /// Height of the screen that holds the menu bar, the origin of both
    /// coordinate spaces.
    static var primaryHeight: CGFloat {
        screens.first?.frame.height ?? 0
    }

    /// The screen frame in top-left global coordinates.
    var cgFrame: CGRect {
        PanelPlacement.flipped(frame, primaryScreenHeight: Self.primaryHeight)
    }
}
