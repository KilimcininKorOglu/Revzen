import Testing

@testable import RevzenCore

@Suite("AppMove")
struct AppMoveTests {
    struct Case: Sendable, CustomTestStringConvertible {
        let destination: AppMove.Destination
        let action: AppMove.Action
        var testDescription: String { "\(destination) -> \(action)" }
    }

    private static let bundleID = "com.example.app"
    private static let running = SemanticVersion(major: 1, minor: 4, patch: 0)

    private static func installed(_ minor: Int, _ bundleID: String? = bundleID) -> AppMove.Destination {
        .item(bundleID: bundleID, version: SemanticVersion(major: 1, minor: minor, patch: 0))
    }

    static let cases = [
        Case(destination: .empty, action: .copy),
        Case(destination: installed(3), action: .replaceOlder),
        Case(destination: .item(bundleID: bundleID, version: nil), action: .replaceOlder),
        Case(destination: installed(4), action: .openInstalled),
        Case(destination: installed(5), action: .openInstalled),
        Case(destination: installed(3, "com.example.other"), action: .refuse),
        Case(destination: installed(3, nil), action: .refuse)
    ]

    @Test("On a read-only volume, a newer or foreign item in Applications is never replaced", arguments: cases)
    func readOnlyVolume(_ test: Case) {
        let action = AppMove.action(
            isReadOnlyVolume: true, destination: test.destination, bundleID: Self.bundleID, version: Self.running)
        #expect(action == test.action)
    }

    @Test("An app on a writable volume stays where it is", arguments: cases)
    func writableVolume(_ test: Case) {
        let action = AppMove.action(
            isReadOnlyVolume: false, destination: test.destination, bundleID: Self.bundleID, version: Self.running)
        #expect(action == .none)
    }
}
