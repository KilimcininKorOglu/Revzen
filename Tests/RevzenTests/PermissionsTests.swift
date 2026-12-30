import Testing

@testable import Revzen

/// The grants that the fake macOS reports.
@MainActor
private final class Grants {
    var accessibility: Bool
    var screenRecording = false
    private(set) var reported: [Bool] = []
    let permissions: Permissions

    init(accessibility: Bool) {
        self.accessibility = accessibility
        let box = Box()
        permissions = Permissions(
            reader: .init(
                accessibility: { box.grants?.accessibility ?? accessibility },
                screenRecording: { box.grants?.screenRecording ?? false }
            ))
        box.grants = self
        permissions.watch(every: .milliseconds(1)) { [weak self] in self?.reported.append($0) }
    }

    /// Waits up to 5 seconds for `condition`.
    func until(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<1000 where !condition() {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(condition(), "the condition did not hold", sourceLocation: sourceLocation)
    }

    private final class Box {
        weak var grants: Grants?
    }
}

@MainActor
@Suite("Permissions")
struct PermissionsTests {
    @Test("Accessibility taken away while Revzen runs is reported, and so is a new grant")
    func reportsRevocation() async throws {
        let grants = Grants(accessibility: true)
        defer { grants.permissions.stopWatching() }
        #expect(grants.reported == [true])
        grants.accessibility = false
        try await grants.until { grants.reported == [true, false] }
        grants.accessibility = true
        try await grants.until { grants.reported == [true, false, true] }
    }

    @Test("A change that the Settings window read first is still reported")
    func reportsAfterRefresh() async throws {
        let grants = Grants(accessibility: true)
        defer { grants.permissions.stopWatching() }
        grants.accessibility = false
        grants.permissions.refresh()
        try await grants.until { grants.reported == [true, false] }
    }

    @Test("A Screen Recording grant shows without opening Settings")
    func screenRecordingUpdates() async throws {
        let grants = Grants(accessibility: true)
        defer { grants.permissions.stopWatching() }
        #expect(!grants.permissions.screenRecording)
        grants.screenRecording = true
        try await grants.until { grants.permissions.screenRecording }
        #expect(grants.reported == [true])
    }
}
