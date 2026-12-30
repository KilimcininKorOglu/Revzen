import Foundation
import Testing

@testable import RevzenCore

/// A class, so that `deinit` removes the UserDefaults suite of each test
/// and no plist stays in ~/Library/Preferences.
@Suite("RevzenSettings")
final class RevzenSettingsTests {
    private let temporary = TemporaryDefaults()

    deinit {
        temporary.remove()
    }

    private func makeStore() -> (SettingsStore, UserDefaults) {
        (SettingsStore(defaults: temporary.defaults), temporary.defaults)
    }

    @Test("A fresh install starts with the documented defaults")
    func freshInstallUsesDefaults() throws {
        let (store, _) = makeStore()
        let settings = try store.load()
        #expect(settings.hoverDelayMs == RevzenSettings.defaultHoverDelayMs)
        #expect(settings.excludedBundleIDs.isEmpty)
        #expect(settings.showOtherSpaces == false)
        #expect(settings.autoCheckUpdates)
        #expect(settings.debugLogging == false)
    }

    @Test("Saved settings survive a relaunch, and debug logging starts off again")
    func roundTrip() throws {
        let (store, _) = makeStore()
        var saved = RevzenSettings(
            hoverDelayMs: 750,
            excludedBundleIDs: ["com.apple.Terminal"],
            showOtherSpaces: true,
            autoCheckUpdates: false,
            debugLogging: true
        )
        try store.save(saved)
        saved.debugLogging = false
        #expect(try store.load() == saved)
    }

    @Test("A debugLogging value written into the stored settings does not turn the log on")
    func storedDebugLoggingIsIgnored() throws {
        let (store, defaults) = makeStore()
        let json = #"{"hoverDelayMs":100,"excludedBundleIDs":[],"showOtherSpaces":false,"debugLogging":true}"#
        defaults.set(Data(json.utf8), forKey: SettingsStore.key)
        #expect(try store.load().debugLogging == false)
        try store.save(RevzenSettings(debugLogging: true))
        let stored = try #require(defaults.data(forKey: SettingsStore.key).flatMap { String(bytes: $0, encoding: .utf8) })
        #expect(!stored.contains("debugLogging"))
    }

    @Test(
        "The hover delay stays inside the slider range, whatever the source",
        arguments: [
            (-50, 0), (0, 0), (1200, 1200), (99_999, 2000)
        ])
    func hoverDelayIsClamped(input: Int, expected: Int) {
        var settings = RevzenSettings(hoverDelayMs: input)
        #expect(settings.hoverDelayMs == expected)
        settings.hoverDelayMs = input
        #expect(settings.hoverDelayMs == expected)
    }

    @Test("A stored delay outside the range is clamped on load")
    func decodedDelayIsClamped() throws {
        let (store, defaults) = makeStore()
        let json = #"{"hoverDelayMs":-10,"excludedBundleIDs":[],"showOtherSpaces":false}"#
        defaults.set(Data(json.utf8), forKey: SettingsStore.key)
        #expect(try store.load().hoverDelayMs == 0)
    }

    @Test("Settings saved by an older build get the automatic check on and debug logging off")
    func olderSettingsEnableAutoCheck() throws {
        let (store, defaults) = makeStore()
        let json = #"{"hoverDelayMs":300,"excludedBundleIDs":["com.apple.Terminal"],"showOtherSpaces":true}"#
        defaults.set(Data(json.utf8), forKey: SettingsStore.key)
        let settings = try store.load()
        #expect(settings.autoCheckUpdates)
        #expect(settings.debugLogging == false)
        #expect(settings.hoverDelayMs == 300)
    }

    @Test("Each Dock feature stays off after a relaunch, without turning off the others")
    func featuresAreStored() throws {
        let (store, _) = makeStore()
        let choices = [
            RevzenSettings(minimizeOnClick: false), RevzenSettings(showPreviews: false), RevzenSettings(switchOnScroll: false)
        ]
        for saved in choices {
            try store.save(saved)
            #expect(try store.load() == saved)
        }
    }

    @Test("After an update from a build without the feature switches, every Dock feature stays on")
    func olderSettingsKeepFeatures() throws {
        let (store, defaults) = makeStore()
        let json = #"{"hoverDelayMs":300,"excludedBundleIDs":[],"showOtherSpaces":true,"autoCheckUpdates":false}"#
        defaults.set(Data(json.utf8), forKey: SettingsStore.key)
        let settings = try store.load()
        #expect(settings.minimizeOnClick && settings.showPreviews && settings.switchOnScroll)
    }

    @Test("A corrupt stored value is reported, not silently replaced by defaults")
    func corruptValueThrows() {
        let (store, defaults) = makeStore()
        defaults.set(Data("not json".utf8), forKey: SettingsStore.key)
        #expect(throws: DecodingError.self) { try store.load() }
    }
}
