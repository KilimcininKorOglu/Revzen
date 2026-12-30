import ApplicationServices
import CoreGraphics
import Dispatch
import RevzenCore
import Synchronization

/// Turns a click on a Dock icon into the Windows taskbar behavior: a click
/// minimizes the focused window, and the next click restores it. The click
/// acts on release: a press that moves or stays down goes to the Dock, which
/// drags the icon or opens its menu.
/// Runs on the event tap thread.
final class DockClickHandler: Sendable {
    private let dock: DockAX
    private let directory: AppDirectory
    /// What a short click does.
    private enum Click {
        case minimize(AXElement, pid: pid_t, generation: Int)
        case restore(AXElement, pid: pid_t)
    }

    /// A swallowed mouse down must take its mouse up with it, or the Dock
    /// sees a release without a press.
    private let press = Mutex(DockPress<Click>())
    /// Watches a held press for a drag or a long press.
    private let pressWatch = DispatchQueue(label: "com.kilimcininkoroglu.revzen.press-watch", qos: .userInteractive)
    /// AX writes block until the target app answers, so they run off the tap thread.
    private let actions = DispatchQueue(label: "com.kilimcininkoroglu.revzen.window-actions", qos: .userInteractive)
    /// Waits for the window macOS focuses after a minimize. A separate queue,
    /// so the wait never delays a restore on `actions`.
    private let focusWatch = DispatchQueue(label: "com.kilimcininkoroglu.revzen.focus-watch", qos: .utility)
    /// The window each app's last Dock click minimized, so the next click
    /// restores it instead of minimizing the window macOS focused next.
    private let clickMinimized = Mutex(ClickMinimizeMemory<AXElement>())

    /// Runs before the window is minimized, while it is still capturable.
    private let beforeMinimize: @Sendable (AXElement, pid_t) async -> Void
    /// Runs when a click opens the Dock menu of an app icon, and when the
    /// Dock gets a held press.
    private let onMenuClick: @Sendable () -> Void

    init(
        dock: DockAX,
        directory: AppDirectory,
        beforeMinimize: @escaping @Sendable (AXElement, pid_t) async -> Void,
        onMenuClick: @escaping @Sendable () -> Void
    ) {
        self.dock = dock
        self.directory = directory
        self.beforeMinimize = beforeMinimize
        self.onMenuClick = onMenuClick
    }

    func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        switch type {
        case .leftMouseDown where event.getIntegerValueField(.eventSourceUserData) == Self.postedMark:
            return !press.withLock { $0.postedPressArrived() }
        case .leftMouseDown where event.flags.contains(.maskControl), .rightMouseDown:
            // Control-click and right click open the Dock menu. The Dock keeps the click.
            if type == .leftMouseDown { _ = press.withLock { $0.began(nil) } }
            if let item = dock.appItem(at: event.location) {
                DebugLog.event(.click, "menu click on \(item.logName) at \(event.location.logText), preview hides")
                onMenuClick()
            }
            return false
        case .leftMouseDown:
            return pressed(event)
        case .leftMouseUp:
            guard let click = press.withLock({ $0.released() }) else { return false }
            perform(click)
            return true
        default:
            return false
        }
    }

    /// True when Revzen holds the press back from the Dock.
    private func pressed(_ event: CGEvent) -> Bool {
        guard let item = dock.appItem(at: event.location) else {
            _ = press.withLock { $0.began(nil) }
            windowPressed(at: event.location)
            return false
        }
        let click = click(on: item, flags: event.flags)
        let token = press.withLock { click == nil ? $0.passedToDock() : $0.began(click) }
        watchPress(token, at: event.location, deadline: .now() + Self.longPress)
        return click != nil
    }
}

// MARK: - A held press

extension DockClickHandler {
    /// Marks the press that Revzen posts for the Dock ("Rvzn").
    private static let postedMark: Int64 = 0x5276_7A6E
    /// A click is shorter than this. The Dock opens the menu of an icon
    /// some time after it gets the press.
    private static let longPress: DispatchTimeInterval = .milliseconds(400)
    /// The pointer moves this far, in points, before a press is a drag.
    private static let dragDistance: CGFloat = 4

    /// Gives the press to the Dock once the pointer moves or the button
    /// stays down. A press that the Dock got at once only hides the preview
    /// then, because the Dock drags the icon or opens its menu. The pointer
    /// is read here, because a tap for drag events would put every drag of
    /// the system through Revzen.
    private func watchPress(_ token: Int, at start: CGPoint, deadline: DispatchTime) {
        pressWatch.asyncAfter(deadline: .now() + .milliseconds(15)) { [self] in
            guard press.withLock({ $0.isHeld(token) || $0.isPassed(token) }) else { return }
            let point = CGEvent(source: nil)?.location ?? start
            let moved = hypot(point.x - start.x, point.y - start.y) > Self.dragDistance
            guard moved || DispatchTime.now() >= deadline else {
                watchPress(token, at: start, deadline: deadline)
                return
            }
            let (mustPost, isPassed) = press.withLock { ($0.handOver(token), $0.isPassed(token)) }
            guard mustPost || isPassed else { return }
            DebugLog.event(.click, "press \(moved ? "moved" : "held"), the Dock \(mustPost ? "gets" : "has") it, preview hides")
            onMenuClick()
            if mustPost { Self.postPress(at: start) }
        }
    }

    private static func postPress(at point: CGPoint) {
        guard let event = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left)
        else {
            DebugLog.error(.click, "the press for the Dock could not be created")
            return
        }
        event.flags = []
        event.setIntegerValueField(.mouseEventClickState, value: 1)
        event.setIntegerValueField(.eventSourceUserData, value: postedMark)
        event.post(tap: .cghidEventTap)
    }

    private func perform(_ click: Click) {
        switch click {
        case .minimize(let window, let pid, let generation): minimize(window, pid: pid, generation: generation)
        case .restore(let window, let pid): restore(window, pid: pid)
        }
    }
}

// MARK: - Clicks

extension DockClickHandler {
    /// The action of a short click, or nil when the Dock handles the press.
    private func click(on item: DockItem, flags: CGEventFlags) -> Click? {
        guard directory.settings.minimizeOnClick else { return nil }
        // Modified clicks keep their Dock meaning, for example
        // Command-click reveals the app in Finder.
        guard flags.isDisjoint(with: .revzenModifiers) else {
            DebugLog.event(.click, "\(item.logName): modified click, the Dock handles it")
            return nil
        }
        guard let app = dock.runningApp(for: item, in: directory) else {
            DebugLog.event(.click, "\(item.logName): not running, the Dock launches it")
            return nil
        }
        let excluded = directory.isExcluded(app)
        let isFrontmost = directory.isFrontmost(app.pid)
        let generation = directory.activationGeneration
        // The AX reads are skipped when the answer cannot change the action.
        let active = !excluded && isFrontmost
        let focused = active ? WindowService.focusedWindow(of: app.pid) : nil
        let restorable = active ? clickMinimizedWindow(of: app.pid, generation: generation, focused: focused) : nil
        let state = AppWindowState(
            isFrontmost: isFrontmost,
            hasFocusedWindow: focused != nil,
            hasClickMinimizedWindow: restorable != nil
        )
        let action = ClickPolicy.action(for: state, isExcluded: excluded)
        DebugLog.event(
            .click,
            "\(app.logName): frontmost=\(isFrontmost) excluded=\(excluded) "
                + "focusedWindow=\(focused != nil) clickMinimized=\(restorable != nil) -> \(action)")
        switch action {
        case .passThrough:
            return nil
        case .minimizeFocused:
            return focused.map { .minimize($0, pid: app.pid, generation: generation) }
        case .restoreClickMinimized:
            return restorable.map { .restore($0, pid: app.pid) }
        }
    }

    /// The window that the previous click minimized, or minimizes right now,
    /// while it is still minimized and the user did not move to another
    /// window of the app. A window that the user restored some other way is
    /// forgotten.
    private func clickMinimizedWindow(of pid: pid_t, generation: Int, focused: AXElement?) -> AXElement? {
        guard let window = clickMinimized.withLock({ $0.window(of: pid, generation: generation) }) else { return nil }
        // A quick second click comes before the window reports minimized.
        guard clickMinimized.withLock({ $0.isMinimizing(pid) }) || window.bool(kAXMinimizedAttribute) == true else {
            clickMinimized.withLock { $0.forget(pid) }
            return nil
        }
        guard !clickMinimized.withLock({ $0.focusMoved(of: pid, focused: focused) }) else {
            DebugLog.event(.click, "pid \(pid): another window was focused after the minimize, it is minimized instead")
            clickMinimized.withLock { $0.forget(pid) }
            return nil
        }
        return window
    }

    /// The AX write waits for the snapshot. By then a later click can have
    /// restored or replaced the window, so the job runs only for the latest
    /// click. The check runs on `actions`, in order with the restore job.
    private func minimize(_ window: AXElement, pid: pid_t, generation: Int) {
        let token = clickMinimized.withLock { $0.record(window, pid: pid, generation: generation) }
        Task { [self] in
            await beforeMinimize(window, pid)
            actions.async { [self] in
                guard clickMinimized.withLock({ $0.isLatest(token, for: pid) }) else {
                    DebugLog.event(.click, "pid \(pid): minimize dropped, a later click restored or replaced the window")
                    return
                }
                WindowService.minimize(window, pid: pid)
                watchFocus(after: window, pid: pid, token: token, deadline: .now() + Self.focusWait)
            }
        }
    }

    /// The longest wait for macOS to focus another window after a minimize.
    /// Measured: about 400 ms, the length of the minimize animation.
    private static let focusWait: DispatchTimeInterval = .seconds(2)

    /// Records when the window is minimized, and the window that macOS
    /// focuses after that, or nil when it focuses none before the deadline.
    /// Stops when a later click replaced this one.
    private func watchFocus(after minimized: AXElement, pid: pid_t, token: Int, deadline: DispatchTime) {
        guard clickMinimized.withLock({ $0.isLatest(token, for: pid) }) else { return }
        if minimized.withTimeout(AXElement.actionTimeout).bool(kAXMinimizedAttribute) == true {
            clickMinimized.withLock { $0.recordMinimized(pid: pid, token: token) }
        }
        let focused = AXElement.application(pid, timeout: AXElement.actionTimeout).element(kAXFocusedWindowAttribute)
        if let focused, focused != minimized {
            clickMinimized.withLock { $0.recordFocusAfterMinimize(focused, pid: pid, token: token) }
            DebugLog.event(.click, "pid \(pid): macOS focused another window after the minimize")
            return
        }
        guard DispatchTime.now() < deadline else {
            clickMinimized.withLock { $0.recordFocusAfterMinimize(nil, pid: pid, token: token) }
            DebugLog.event(.click, "pid \(pid): no other window was focused after the minimize")
            return
        }
        focusWatch.asyncAfter(deadline: .now() + .milliseconds(50)) { [self] in
            watchFocus(after: minimized, pid: pid, token: token, deadline: deadline)
        }
    }

    private func restore(_ window: AXElement, pid: pid_t) {
        clickMinimized.withLock { $0.forget(pid) }
        actions.async { WindowService.focus(AppWindow(element: window, pid: pid, isMinimized: true)) }
    }
}

// MARK: - A window the user chose

extension DockClickHandler {
    /// A press outside the Dock icons. In a window of the frontmost app it
    /// means that the user works there now, so the next click on the icon
    /// minimizes that window. Nothing is read unless a restore waits, and
    /// the hit test runs off the tap thread.
    private func windowPressed(at point: CGPoint) {
        guard let pid = directory.frontmostPID, let token = restorableToken(of: pid) else { return }
        focusWatch.async { [self] in
            guard let hit = AXElement.systemWide(timeout: AXElement.actionTimeout).element(at: point), hit.pid == pid,
                hit.string(kAXRoleAttribute) == kAXWindowRole || hit.element(kAXWindowAttribute) != nil
            else { return }
            endRestore(for: pid, token: token, reason: "a window was clicked")
        }
    }

    /// The user chose a window of the app in the preview.
    func windowSelected(of pid: pid_t) {
        guard let token = restorableToken(of: pid) else { return }
        endRestore(for: pid, token: token, reason: "a window was selected in the preview")
    }

    private func restorableToken(of pid: pid_t) -> Int? {
        let generation = directory.activationGeneration
        return clickMinimized.withLock { $0.restorableToken(of: pid, generation: generation) }
    }

    private func endRestore(for pid: pid_t, token: Int, reason: String) {
        clickMinimized.withLock { $0.endRestore(for: pid, token: token) }
        DebugLog.event(.click, "pid \(pid): \(reason), the next click minimizes")
    }
}

extension CGEventFlags {
    static let revzenModifiers: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
}
