import Foundation
import Observation
import RevzenCore

/// Checks GitHub for a new release and drives the update window.
///
/// The background check runs at launch and then hourly, but asks GitHub only
/// when `UpdateSchedule` says a day has passed since the last answer. Only a manual check reports
/// "up to date" and errors; a background check shows the window only when a
/// new release exists.
@MainActor
@Observable
final class UpdateService {
    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(GitHubRelease, SemanticVersion)
        case downloading(GitHubRelease, SemanticVersion)
        case ready(URL, SemanticVersion)
        case installing(SemanticVersion)
        case failed(String)
    }

    static let lastCheckKey = "updates.lastCheck"
    static let pollInterval: Duration = .seconds(60 * 60)

    private(set) var state = State.idle
    /// The time of the last check that GitHub answered.
    private(set) var lastCheck: Date?
    /// The progress of the running download, nil outside `downloading`.
    private(set) var progress: UpdateProgress?

    @ObservationIgnored var onPresent: (() -> Void)?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let dependencies: Dependencies
    @ObservationIgnored private var isAutoCheckEnabled: () -> Bool = { false }
    @ObservationIgnored private var poller: Task<Void, Never>?
    /// A manual check arrived while a scheduled check was running.
    @ObservationIgnored private var joinedManual = false

    init(defaults: UserDefaults = .standard, dependencies: Dependencies = .live) {
        self.defaults = defaults
        self.dependencies = dependencies
        lastCheck = defaults.object(forKey: Self.lastCheckKey) as? Date
    }

    /// Starts the hourly poll. The setting is read on every poll, so a
    /// change in Settings applies without a restart.
    func start(isAutoCheckEnabled: @escaping () -> Bool) {
        self.isAutoCheckEnabled = isAutoCheckEnabled
        dependencies.cleanUp()
        poller = Task { [weak self] in
            while !Task.isCancelled {
                self?.checkIfDue()
                try? await Task.sleep(for: Self.pollInterval)
            }
        }
    }

    func stop() {
        poller?.cancel()
        poller = nil
    }

    /// The "Check for Updates" command: ignores the daily schedule and
    /// always shows the result.
    func checkNow() {
        Task { await check(manual: true) }
    }

    func dismiss() {
        state = .idle
    }

    /// The window closed with its title bar button. A shown result ends as
    /// with "Later" or "OK". A running step continues and shows its result.
    func windowClosed() {
        switch state {
        case .available, .upToDate, .failed: state = .idle
        case .idle, .checking, .downloading, .ready, .installing: break
        }
    }

    private var isBusy: Bool {
        switch state {
        case .checking, .downloading, .available, .ready, .installing: true
        case .idle, .upToDate, .failed: false
        }
    }
}

extension UpdateService {
    private func checkIfDue() {
        guard isAutoCheckEnabled(), UpdateSchedule.isDue(lastCheck: lastCheck, now: dependencies.now()) else { return }
        Task { await check(manual: false) }
    }

    private func check(manual: Bool) async {
        if !manual, case .ready(_, let staged) = state {
            await remind(of: staged)
            return
        }
        guard !isBusy else {
            if manual { joinRunningStep() }
            return
        }
        state = .checking
        DebugLog.event(.update, "checking GitHub (\(manual ? "manual" : "scheduled"))")
        if manual { onPresent?() }
        do {
            let release = try await latestRelease()
            apply(release, manual: takeManual(manual))
        } catch {
            DebugLog.error(.update, "update check failed: \(error.localizedDescription)")
            state = takeManual(manual) ? .failed(error.localizedDescription) : .idle
        }
    }

    /// Asks GitHub and records the time of the answer. A failed check does
    /// not count: at login the network is often not up yet, and the next
    /// hourly poll then asks again.
    private func latestRelease() async throws -> GitHubRelease {
        let release = try await dependencies.latestRelease()
        let now = dependencies.now()
        lastCheck = now
        defaults.set(now, forKey: Self.lastCheckKey)
        return release
    }

    /// The daily check while a verified update waits for its install: shows
    /// that update again, or offers a release that is newer. The state stays
    /// `ready` during the request, so an install can start meanwhile.
    private func remind(of staged: SemanticVersion) async {
        DebugLog.event(.update, "checking GitHub (scheduled, \(staged) waits for its install)")
        do {
            let release = try await latestRelease()
            guard case .ready(_, staged) = state else { return }
            if ReleaseVerification.isNewer(release.version, than: staged), let latest = release.version {
                DebugLog.event(.update, "\(latest) replaces the waiting \(staged)")
                state = .available(release, latest)
            }
            onPresent?()
        } catch {
            DebugLog.error(.update, "update check failed: \(error.localizedDescription)")
        }
    }

    /// Shows the window of the running step. A manual check that joins a
    /// scheduled check gets the result of that check.
    private func joinRunningStep() {
        if state == .checking { joinedManual = true }
        onPresent?()
    }

    /// True when this check or a manual check that joined it shows the result.
    private func takeManual(_ manual: Bool) -> Bool {
        defer { joinedManual = false }
        return manual || joinedManual
    }

    private func apply(_ release: GitHubRelease, manual: Bool) {
        guard ReleaseVerification.isNewer(release.version, than: dependencies.currentVersion()), let latest = release.version else {
            DebugLog.event(.update, "latest release \(release.tagName), up to date")
            state = manual ? .upToDate : .idle
            return
        }
        DebugLog.event(.update, "\(latest) is available")
        state = .available(release, latest)
        // Also for a manual check: its window can be closed by now, and an
        // offer that nobody sees would block every later scheduled check.
        onPresent?()
    }
}

extension UpdateService {
    /// Downloads and verifies the release shown in the window.
    func download() {
        guard case .available(let release, let version) = state else { return }
        if let problem = dependencies.placeProblem() {
            DebugLog.event(.update, "\(version) not downloaded: \(problem)")
            state = .failed(problem)
            return
        }
        state = .downloading(release, version)
        progress = nil
        perform("download") { [self] in
            // A report that arrives after the step ended is dropped.
            let app = try await dependencies.prepare(release, version) { [weak self] step in
                guard let self, case .downloading = state else { return }
                progress = step
            }
            progress = nil
            DebugLog.event(.update, "\(version) verified and staged at \(app.path)")
            state = .ready(app, version)
            onPresent?()
        }
    }

    func installAndRelaunch() {
        guard case .ready(let app, let version) = state else { return }
        DebugLog.event(.update, "installing \(app.path) and relaunching")
        // One install at a time: the window shows progress, not the button.
        state = .installing(version)
        perform("install") { [self] in
            do {
                // The cache folder is writable by every process of the user,
                // so the staged app is checked again right before the swap.
                try dependencies.verifyStaged(app, version)
                try await dependencies.install(app)
            } catch AppReplacer.Failure.cancelled {
                DebugLog.event(.update, "administrator prompt cancelled, \(version) stays ready to install")
                state = .ready(app, version)
            }
        }
    }

    /// Runs one update step; a failure shows in the window, also when the
    /// user closed it during the step.
    private func perform(_ step: String, _ work: @escaping @MainActor () async throws -> Void) {
        Task {
            do {
                try await work()
            } catch {
                DebugLog.error(.update, "update \(step) failed: \(error.localizedDescription)")
                progress = nil
                state = .failed(error.localizedDescription)
                onPresent?()
            }
        }
    }
}
