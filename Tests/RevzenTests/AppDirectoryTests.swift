import AppKit
import Testing

@testable import Revzen

@MainActor
@Suite("AppDirectory")
struct AppDirectoryTests {
    @Test("An app without a launch notification is known after a refresh, and no click memory is dropped")
    func refreshFindsUnannouncedApp() throws {
        // Finder always runs in a login session and always has a Dock icon.
        let finder = try #require(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first)
        let url = try #require(finder.bundleURL)
        let directory = AppDirectory()
        let generation = directory.activationGeneration
        #expect(directory.apps(forBundleURL: url).isEmpty)
        directory.refreshApps(from: .shared)
        #expect(directory.apps(forBundleURL: url).map(\.pid) == [finder.processIdentifier])
        #expect(directory.activationGeneration == generation)
    }
}
