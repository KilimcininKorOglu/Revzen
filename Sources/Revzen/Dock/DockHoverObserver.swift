import ApplicationServices

/// Reports the Dock icon under the pointer. The Dock marks the hovered icon
/// as the selected child of its icon list and posts
/// `kAXSelectedChildrenChangedNotification` on each change.
@MainActor
final class DockHoverObserver {
    private let dock: DockAX
    private let onHover: @MainActor (DockItem?) -> Void
    private var observer: AXObserver?
    private var list: AXElement?
    private var retry: Task<Void, Never>?

    private static let retryInterval: Duration = .milliseconds(500)
    private static let retryCount = 40

    init(dock: DockAX, onHover: @escaping @MainActor (DockItem?) -> Void) {
        self.dock = dock
        self.onHover = onHover
    }

    /// Registers with the current Dock process. Call again after the Dock
    /// relaunches. A Dock that just launched has no icon list yet, so a
    /// failed registration is tried again for a while.
    func start() {
        stop()
        if let problem = register() {
            DebugLog.event(.hover, "\(problem), trying again")
            retry = Task { [weak self] in await self?.registerLater() }
        }
    }

    private func registerLater() async {
        var problem: String?
        for _ in 0..<Self.retryCount {
            do {
                try await Task.sleep(for: Self.retryInterval)
            } catch {
                return  // cancelled by stop()
            }
            problem = register()
            guard problem != nil else {
                dock.refreshBand()
                return
            }
        }
        DebugLog.error(.hover, "\(problem ?? "no attempt was made"), hover previews are off")
    }

    /// Returns nil on success, otherwise the reason of the failure.
    private func register() -> String? {
        guard let pid = dock.pid, let list = dock.iconList() else {
            return "the Dock icon list is not available"
        }
        var created: AXObserver?
        guard AXObserverCreate(pid, dockHoverCallback, &created) == .success, let created else {
            return "creating the Dock AX observer failed"
        }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let result = AXObserverAddNotification(created, list.raw, kAXSelectedChildrenChangedNotification as CFString, refcon)
        guard result == .success else {
            return "observing Dock hover failed: AXError \(result.rawValue)"
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .commonModes)
        observer = created
        self.list = list
        DebugLog.event(.hover, "observing Dock hover, pid \(pid)")
        return nil
    }

    func stop() {
        retry?.cancel()
        retry = nil
        if let observer, let list {
            AXObserverRemoveNotification(observer, list.raw, kAXSelectedChildrenChangedNotification as CFString)
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observer = nil
        list = nil
    }

    fileprivate func selectionChanged() {
        dock.refreshBand()
        let hovered = list?.elements(kAXSelectedChildrenAttribute).first.flatMap(DockAX.item(from:))
        DebugLog.event(.hover, "Dock selection: \(hovered?.logName ?? "none")")
        onHover(hovered)
    }
}

private func dockHoverCallback(
    observer: AXObserver, element: AXUIElement, notification: CFString, refcon: UnsafeMutableRawPointer?
) {
    // A raw pointer is not Sendable. Its bit pattern crosses into the main
    // actor closure instead; the run loop source is on the main run loop.
    let bits = UInt(bitPattern: refcon)
    MainActor.assumeIsolated {
        guard let refcon = UnsafeMutableRawPointer(bitPattern: bits) else { return }
        Unmanaged<DockHoverObserver>.fromOpaque(refcon).takeUnretainedValue().selectionChanged()
    }
}
