import Foundation
import RevzenCore
import Testing

@testable import Revzen

/// Holds a fake step until the test lets it finish, so a test can act while
/// the step is still running.
@MainActor
private final class Gate<Value: Sendable> {
    private var waiting: [CheckedContinuation<Value, any Error>] = []
    private(set) var calls = 0

    func wait() async throws -> Value {
        calls += 1
        return try await withCheckedThrowingContinuation { waiting.append($0) }
    }

    var isWaiting: Bool { !waiting.isEmpty }

    func finish(_ result: sending Result<Value, any Error>) {
        guard !waiting.isEmpty else { return }  // `until` reported it
        let next = waiting.removeFirst()
        next.resume(with: result)
    }
}

@MainActor
private final class ErrorBox {
    var error: (any Error)?
}

/// The progress callback the service passed to the fake download.
@MainActor
private final class ReportBox {
    var report: UpdateInstaller.ProgressReport?
}

/// The time the service sees.
@MainActor
private final class Clock {
    var now = Date()
}

/// Why the app cannot be replaced where it is.
@MainActor
private final class PlaceBox {
    var problem: String?
}

private struct StepFailure: Error, LocalizedError {
    var errorDescription: String? { "step failed" }
}

/// An update service with fake network, file and app actions.
@MainActor
private final class Harness {
    let release = Gate<GitHubRelease>()
    let prepare = Gate<URL>()
    let install = Gate<Void>()
    let verifyError = ErrorBox()
    let reports = ReportBox()
    let clock = Clock()
    let place = PlaceBox()
    private(set) var presented = 0
    private let temporary = TemporaryDefaults()
    let service: UpdateService

    static let staged = URL(fileURLWithPath: "/tmp/Revzen.app")
    static let current = SemanticVersion(major: 1, minor: 0, patch: 0)
    static let newer = SemanticVersion(major: 1, minor: 1, patch: 0)

    init() {
        let dependencies = UpdateService.Dependencies(
            latestRelease: { [release] in try await release.wait() },
            currentVersion: { Self.current },
            prepare: { [prepare, reports] _, _, report in
                reports.report = report
                return try await prepare.wait()
            },
            verifyStaged: { [verifyError] _, _ in if let error = verifyError.error { throw error } },
            install: { [install] _ in try await install.wait() },
            cleanUp: {},
            now: { [clock] in clock.now },
            placeProblem: { [place] in place.problem }
        )
        service = UpdateService(defaults: temporary.defaults, dependencies: dependencies)
        service.onPresent = { [unowned self] in presented += 1 }
    }

    func finish() {
        service.stop()
        temporary.remove()
    }

    /// Lets the service tasks run until `condition` holds.
    func until(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
        for _ in 0..<10_000 where !condition() {
            await Task.yield()
        }
        #expect(condition(), "the condition did not hold", sourceLocation: sourceLocation)
    }

    static func release(_ tag: String) throws -> GitHubRelease {
        let json = """
            {"tag_name": "\(tag)", "body": "", "html_url": "https://github.com/KilimcininKorOglu/Revzen/releases/tag/\(tag)",
             "assets": []}
            """
        return try JSONDecoder().decode(GitHubRelease.self, from: Data(json.utf8))
    }

    /// Waits until the service asks `gate`, then answers.
    func answer<Value>(_ gate: Gate<Value>, _ result: sending Result<Value, any Error>) async {
        await until { gate.isWaiting }
        gate.finish(result)
    }

    /// Runs a manual check that finds `newer` and waits for `.available`.
    func reachAvailable() async throws {
        service.checkNow()
        await answer(release, .success(try Self.release("v\(Self.newer)")))
        await until { if case .available = service.state { true } else { false } }
    }

    func reachReady() async throws {
        try await reachAvailable()
        service.download()
        await answer(prepare, .success(Self.staged))
        await until { service.state == .ready(Self.staged, Self.newer) }
    }

    /// Chooses "Later" on the ready update, then runs the scheduled check of
    /// the next day up to its GitHub request.
    func reachReminder() async throws {
        try await reachReady()
        service.windowClosed()
        clock.now += 25 * 60 * 60
        service.start { true }
        await until { release.calls == 2 }
    }
}

@MainActor
@Suite("UpdateService with a postponed update")
struct PostponedUpdateTests {
    @Test("The next daily check shows the ready update again")
    func remindsDaily() async throws {
        let harness = Harness()
        defer { harness.finish() }
        try await harness.reachReminder()
        let shown = harness.presented
        await harness.answer(harness.release, .success(try Harness.release("v1.1.0")))
        await harness.until { harness.presented == shown + 1 }
        #expect(harness.service.state == .ready(Harness.staged, Harness.newer))
    }

    @Test("The daily check offers a release that is newer than the ready update")
    func offersNewerRelease() async throws {
        let harness = Harness()
        defer { harness.finish() }
        try await harness.reachReminder()
        let shown = harness.presented
        let latest = try Harness.release("v1.2.0")
        await harness.answer(harness.release, .success(latest))
        await harness.until { harness.service.state == .available(latest, SemanticVersion(major: 1, minor: 2, patch: 0)) }
        #expect(harness.presented == shown + 1)
    }

    @Test("A failed daily check keeps the ready update and stays silent")
    func failedCheckKeepsReady() async throws {
        let harness = Harness()
        defer { harness.finish() }
        try await harness.reachReminder()
        let (shown, checked) = (harness.presented, harness.service.lastCheck)
        await harness.answer(harness.release, .failure(StepFailure()))
        for _ in 0..<100 { await Task.yield() }
        #expect(harness.service.state == .ready(Harness.staged, Harness.newer))
        #expect(harness.presented == shown)
        #expect(harness.service.lastCheck == checked)
    }

    @Test("An install that starts during the daily check is not replaced by its result")
    func installWins() async throws {
        let harness = Harness()
        defer { harness.finish() }
        try await harness.reachReminder()
        harness.service.installAndRelaunch()
        await harness.answer(harness.release, .success(try Harness.release("v1.2.0")))
        for _ in 0..<100 { await Task.yield() }
        #expect(harness.service.state == .installing(Harness.newer))
        await harness.answer(harness.install, .success(()))
    }
}

@MainActor
@Suite("UpdateService")
struct UpdateServiceTests {
    @Test("A scheduled check that finds a newer release shows the window")
    func scheduledFindsRelease() async throws {
        let harness = Harness()
        defer { harness.finish() }
        harness.service.start { true }
        await harness.answer(harness.release, .success(try Harness.release("v1.1.0")))
        await harness.until { if case .available = harness.service.state { true } else { false } }
        #expect(harness.presented == 1)
    }

    @Test("Up to date: a manual check says so, a scheduled check stays silent")
    func upToDate() async throws {
        let manual = Harness()
        defer { manual.finish() }
        manual.service.checkNow()
        await manual.answer(manual.release, .success(try Harness.release("v1.0.0")))
        await manual.until { manual.service.state == .upToDate }

        let scheduled = Harness()
        defer { scheduled.finish() }
        scheduled.service.start { true }
        await scheduled.answer(scheduled.release, .success(try Harness.release("v1.0.0")))
        await scheduled.until { scheduled.service.state == .idle }
        #expect(scheduled.presented == 0)
    }

    @Test("A failed check shows its error only to a manual check")
    func failedCheck() async throws {
        let harness = Harness()
        defer { harness.finish() }
        harness.service.checkNow()
        await harness.answer(harness.release, .failure(StepFailure()))
        await harness.until { harness.service.state == .failed("step failed") }
    }

    @Test("A failed scheduled check does not count, so the next hourly poll asks again")
    func failedCheckStaysDue() async throws {
        let harness = Harness()
        defer { harness.finish() }
        harness.service.start { true }
        await harness.answer(harness.release, .failure(StepFailure()))
        await harness.until { harness.service.state == .idle }
        #expect(harness.service.lastCheck == nil)

        harness.service.checkNow()
        await harness.answer(harness.release, .success(try Harness.release("v1.0.0")))
        await harness.until { harness.service.state == .upToDate }
        #expect(harness.service.lastCheck != nil)
    }

    @Test("A manual check during a scheduled check gets the result of that check")
    func manualJoinsScheduled() async throws {
        let harness = Harness()
        defer { harness.finish() }
        harness.service.start { true }
        await harness.until { harness.release.isWaiting }
        harness.service.checkNow()
        await harness.until { harness.presented == 1 }
        harness.release.finish(.failure(StepFailure()))
        await harness.until { harness.service.state == .failed("step failed") }
        #expect(harness.release.calls == 1)
    }

    @Test("A download that fails after the window closed brings the window back")
    func failedDownloadShows() async throws {
        let harness = Harness()
        defer { harness.finish() }
        try await harness.reachAvailable()
        harness.service.download()
        harness.service.windowClosed()
        let shown = harness.presented
        await harness.answer(harness.prepare, .failure(StepFailure()))
        await harness.until { harness.service.state == .failed("step failed") }
        #expect(harness.presented == shown + 1)
    }

    @Test("A manual check that finds a release after the window closed brings the window back")
    func foundReleaseShowsAfterClose() async throws {
        let harness = Harness()
        defer { harness.finish() }
        harness.service.checkNow()
        await harness.until { harness.release.isWaiting }
        harness.service.windowClosed()
        let shown = harness.presented
        harness.release.finish(.success(try Harness.release("v1.1.0")))
        await harness.until { if case .available = harness.service.state { true } else { false } }
        #expect(harness.presented == shown + 1)
    }

    @Test("Download reports show in the window and end with the download")
    func downloadProgress() async throws {
        let harness = Harness()
        defer { harness.finish() }
        try await harness.reachAvailable()
        harness.service.download()
        await harness.until { harness.prepare.isWaiting }
        #expect(harness.service.progress == nil)
        let report = try #require(harness.reports.report)
        report(.downloading(received: 512, expected: 1024))
        #expect(harness.service.progress?.fraction == 0.5)
        report(.verifying)
        #expect(harness.service.progress == .verifying)
        harness.prepare.finish(.success(Harness.staged))
        await harness.until { harness.service.state == .ready(Harness.staged, Harness.newer) }
        #expect(harness.service.progress == nil)
        report(.downloading(received: 1024, expected: 1024))
        #expect(harness.service.progress == nil)
    }

    @Test("Closing the window on an offered release ends it, so later checks run")
    func closedOfferEnds() async throws {
        let harness = Harness()
        defer { harness.finish() }
        try await harness.reachAvailable()
        harness.service.windowClosed()
        #expect(harness.service.state == .idle)
        harness.service.checkNow()
        await harness.until { harness.release.calls == 2 }
    }

    @Test("On a disk image, the update says what to do and neither downloads nor installs")
    func diskImage() async throws {
        let harness = Harness()
        defer { harness.finish() }
        harness.place.problem = "move the app first"
        try await harness.reachAvailable()
        harness.service.download()
        for _ in 0..<100 { await Task.yield() }
        #expect(harness.service.state == .failed("move the app first"))
        #expect(harness.prepare.calls == 0)
        #expect(harness.install.calls == 0)
    }

    @Test("A second install request during an install starts no second install")
    func oneInstallAtATime() async throws {
        let harness = Harness()
        defer { harness.finish() }
        try await harness.reachReady()
        harness.service.installAndRelaunch()
        #expect(harness.service.state == .installing(Harness.newer))
        await harness.until { harness.install.isWaiting }
        harness.service.installAndRelaunch()
        for _ in 0..<100 { await Task.yield() }
        #expect(harness.install.calls == 1)
        harness.install.finish(.success(()))
    }

    @Test("A cancelled password prompt keeps the update ready to install")
    func cancelKeepsReady() async throws {
        let harness = Harness()
        defer { harness.finish() }
        try await harness.reachReady()
        harness.service.installAndRelaunch()
        await harness.answer(harness.install, .failure(AppReplacer.Failure.cancelled))
        await harness.until { harness.service.state == .ready(Harness.staged, Harness.newer) }
    }

    @Test("A staged app that fails the second check is not installed")
    func failedRecheckStopsInstall() async throws {
        let harness = Harness()
        defer { harness.finish() }
        try await harness.reachReady()
        harness.verifyError.error = StepFailure()
        harness.service.installAndRelaunch()
        await harness.until { harness.service.state == .failed("step failed") }
        #expect(harness.install.calls == 0)
    }
}
