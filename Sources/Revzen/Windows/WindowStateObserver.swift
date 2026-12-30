import ApplicationServices

/// Reports when a window of one app is minimized or restored, by a Dock
/// click, the yellow button or the app itself, so an open preview can show it.
@MainActor
final class WindowStateObserver {
    /// An observer crosses from the task that registers it to the main actor.
    private struct Registration: @unchecked Sendable {
        let observer: AXObserver
    }

    private let onChange: @MainActor () -> Void
    private var pid: pid_t?
    private var registration: Registration?
    /// Counts the observed apps, so a late registration is dropped.
    private var generation = 0

    init(onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
    }

    /// Observes the app instead of the previous one. The registration waits
    /// for the app to answer, so it runs off the main actor.
    func observe(_ pid: pid_t) {
        guard pid != self.pid else { return }
        stop()
        self.pid = pid
        let expected = generation
        let bits = UInt(bitPattern: Unmanaged.passUnretained(self).toOpaque())
        Task {
            let made = await Task.detached { Self.register(pid, refcon: bits) }.value
            guard let made, generation == expected else { return }
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(made.observer), .commonModes)
            registration = made
        }
    }

    func stop() {
        generation += 1
        pid = nil
        if let registration {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(registration.observer), .commonModes)
        }
        registration = nil
    }

    private nonisolated static func register(_ pid: pid_t, refcon: UInt) -> Registration? {
        var created: AXObserver?
        guard AXObserverCreate(pid, windowStateCallback, &created) == .success, let created else {
            DebugLog.error(.window, "creating the window observer failed for pid \(pid)")
            return nil
        }
        let app = AXElement.application(pid, timeout: AXElement.actionTimeout)
        for name in [kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification] {
            app.applyTimeout()
            let result = AXObserverAddNotification(created, app.raw, name as CFString, UnsafeMutableRawPointer(bitPattern: refcon))
            guard result == .success else {
                DebugLog.error(.window, "observing \(name) failed for pid \(pid): AXError \(result.rawValue)")
                return nil
            }
        }
        return Registration(observer: created)
    }

    fileprivate func changed(_ name: String) {
        DebugLog.event(.window, "\(name) of pid \(pid.map(String.init) ?? "none")")
        onChange()
    }
}

private func windowStateCallback(
    observer: AXObserver, element: AXUIElement, notification: CFString, refcon: UnsafeMutableRawPointer?
) {
    // See dockHoverCallback: the run loop source is on the main run loop.
    let bits = UInt(bitPattern: refcon)
    let name = notification as String
    MainActor.assumeIsolated {
        guard let refcon = UnsafeMutableRawPointer(bitPattern: bits) else { return }
        Unmanaged<WindowStateObserver>.fromOpaque(refcon).takeUnretainedValue().changed(name)
    }
}
