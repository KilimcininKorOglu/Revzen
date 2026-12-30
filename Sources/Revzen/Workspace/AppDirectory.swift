import AppKit
import RevzenCore
import Synchronization

/// A running app as the event tap thread sees it.
struct RunningApp: Sendable, Equatable {
    let pid: pid_t
    let bundleID: String?
    let bundleURL: URL
}

/// Running apps, the frontmost app and the user's settings, readable from
/// any thread. The main actor keeps it current from `NSWorkspace`
/// notifications, so the event tap never touches AppKit.
final class AppDirectory: Sendable {
    private struct State {
        /// Every running copy of each app, in launch order, the order in
        /// which the Dock lists their icons.
        var appsByURL: [URL: [RunningApp]] = [:]
        var frontmostPID: pid_t?
        var settings = RevzenSettings()
        /// Counts app activations, so a click can tell whether the app
        /// stayed frontmost since an earlier click.
        var activationGeneration = 0
    }

    private let state = Mutex(State())

    /// The running copies of the app at `url`, in launch order.
    func apps(forBundleURL url: URL) -> [RunningApp] {
        let key = url.standardizedFileURL
        return state.withLock { $0.appsByURL[key] ?? [] }
    }

    /// The copy of the app with `pid`, when it has a Dock icon.
    func app(pid: pid_t) -> RunningApp? {
        state.withLock { state in state.appsByURL.values.lazy.flatMap { $0 }.first { $0.pid == pid } }
    }

    func isFrontmost(_ pid: pid_t) -> Bool {
        state.withLock { $0.frontmostPID == pid }
    }

    var frontmostPID: pid_t? {
        state.withLock { $0.frontmostPID }
    }

    var activationGeneration: Int {
        state.withLock { $0.activationGeneration }
    }

    func isExcluded(_ app: RunningApp) -> Bool {
        guard let bundleID = app.bundleID else { return false }
        return state.withLock { $0.settings.excludedBundleIDs.contains(bundleID) }
    }

    /// The user's settings as the event tap thread sees them.
    var settings: RevzenSettings {
        state.withLock { $0.settings }
    }

    func apply(_ settings: RevzenSettings) {
        state.withLock { $0.settings = settings }
    }

    @MainActor
    func reload(from workspace: NSWorkspace) {
        refreshApps(from: workspace)
        let frontmost = workspace.frontmostApplication?.processIdentifier
        state.withLock {
            $0.frontmostPID = frontmost
            $0.activationGeneration += 1
        }
    }

    /// Reads the running apps again. macOS posts no launch notification for
    /// an `LSUIElement` app, and none when such an app gets a Dock icon
    /// later, so an icon without a known app asks for this. The frontmost
    /// app and the activation count stay as they are.
    @MainActor
    func refreshApps(from workspace: NSWorkspace) {
        let apps = workspace.runningApplications.compactMap(Self.record)
        state.withLock { $0.appsByURL = Dictionary(grouping: apps, by: \.bundleURL) }
    }

    @MainActor
    func didLaunch(_ app: NSRunningApplication) {
        guard let record = Self.record(app) else { return }
        state.withLock { state in
            guard !(state.appsByURL[record.bundleURL] ?? []).contains(record) else { return }
            state.appsByURL[record.bundleURL, default: []].append(record)
        }
    }

    @MainActor
    func didTerminate(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        state.withLock { state in
            state.appsByURL = state.appsByURL.compactMapValues { copies in
                let remaining = copies.filter { $0.pid != pid }
                return remaining.isEmpty ? nil : remaining
            }
            if state.frontmostPID == pid { state.frontmostPID = nil }
        }
    }

    @MainActor
    func didActivate(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        state.withLock {
            $0.frontmostPID = pid
            $0.activationGeneration += 1
        }
    }

    @MainActor
    private static func record(_ app: NSRunningApplication) -> RunningApp? {
        guard app.activationPolicy == .regular, let url = app.bundleURL else { return nil }
        return RunningApp(pid: app.processIdentifier, bundleID: app.bundleIdentifier, bundleURL: url.standardizedFileURL)
    }
}

/// Feeds `NSWorkspace` notifications into an `AppDirectory`.
@MainActor
final class WorkspaceObserver {
    private var tokens: [NSObjectProtocol] = []
    /// Reports each new Dock process. The Dock is an `LSUIElement` app, and
    /// macOS posts no launch notification for those.
    private var dockLaunch: NSKeyValueObservation?

    init(directory: AppDirectory, dock: DockAX, onDockRelaunch: @escaping @MainActor () -> Void) {
        let workspace = NSWorkspace.shared
        directory.reload(from: workspace)
        dock.attach()
        let center = workspace.notificationCenter
        let didLaunch: @MainActor (NSRunningApplication) -> Void = { app in
            DebugLog.event(.workspace, "launched \(app.logName)")
            directory.didLaunch(app)
        }
        let didTerminate: @MainActor (NSRunningApplication) -> Void = { app in
            DebugLog.event(.workspace, "terminated \(app.logName)")
            directory.didTerminate(app)
        }
        let didActivate: @MainActor (NSRunningApplication) -> Void = { app in
            DebugLog.event(.workspace, "activated \(app.logName)")
            directory.didActivate(app)
        }
        let handlers: [(Notification.Name, @MainActor (NSRunningApplication) -> Void)] = [
            (NSWorkspace.didLaunchApplicationNotification, didLaunch),
            (NSWorkspace.didTerminateApplicationNotification, didTerminate),
            (NSWorkspace.didActivateApplicationNotification, didActivate)
        ]
        tokens = handlers.map { name, handler in
            center.addObserver(forName: name, object: nil, queue: .main) { note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                    return
                }
                MainActor.assumeIsolated { handler(app) }
            }
        }
        dockLaunch = workspace.observe(\.runningApplications, options: .new) { _, change in
            guard change.newValue?.contains(where: { $0.bundleIdentifier == DockAX.bundleID }) == true else { return }
            Task { @MainActor in
                DebugLog.event(.workspace, "the Dock launched")
                dock.attach()
                onDockRelaunch()
            }
        }
    }

    func invalidate() {
        dockLaunch?.invalidate()
        dockLaunch = nil
        tokens.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        tokens = []
    }
}
