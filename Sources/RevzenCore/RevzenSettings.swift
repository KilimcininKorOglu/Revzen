import Foundation

/// User preferences. Launch at login is not stored here, because
/// `SMAppService` owns that state.
public struct RevzenSettings: Codable, Sendable, Equatable {
    public static let hoverDelayRange: ClosedRange<Int> = 0...2000
    public static let defaultHoverDelayMs = 100

    /// A click on the active app's Dock icon minimizes or restores a window.
    public var minimizeOnClick: Bool
    /// Hovering a Dock icon shows the windows of the app.
    public var showPreviews: Bool
    /// Scrolling over a Dock icon switches between the windows of the app.
    public var switchOnScroll: Bool
    /// Delay between hovering a Dock icon and showing the preview.
    public var hoverDelayMs: Int {
        didSet { hoverDelayMs = Self.clampedDelay(hoverDelayMs) }
    }
    /// Apps that Revzen leaves alone: no click handling, preview or scroll.
    public var excludedBundleIDs: Set<String>
    /// Show windows that are on another Space in the preview.
    public var showOtherSpaces: Bool
    /// Check GitHub for a new release in the background once a day.
    public var autoCheckUpdates: Bool
    /// Write every Dock, pointer, preview and window event to the debug log.
    /// Not stored: any process of the user can write the stored settings, and
    /// the log records content that Revzen reads with its Accessibility
    /// grant, so the log starts off at every launch.
    public var debugLogging: Bool

    public init(
        minimizeOnClick: Bool = true,
        showPreviews: Bool = true,
        switchOnScroll: Bool = true,
        hoverDelayMs: Int = RevzenSettings.defaultHoverDelayMs,
        excludedBundleIDs: Set<String> = [],
        showOtherSpaces: Bool = false,
        autoCheckUpdates: Bool = true,
        debugLogging: Bool = false
    ) {
        self.minimizeOnClick = minimizeOnClick
        self.showPreviews = showPreviews
        self.switchOnScroll = switchOnScroll
        self.hoverDelayMs = Self.clampedDelay(hoverDelayMs)
        self.excludedBundleIDs = excludedBundleIDs
        self.showOtherSpaces = showOtherSpaces
        self.autoCheckUpdates = autoCheckUpdates
        self.debugLogging = debugLogging
    }

    /// The stored fields. `debugLogging` is left out, and a stored value
    /// from an older build is ignored.
    enum CodingKeys: String, CodingKey {
        case minimizeOnClick, showPreviews, switchOnScroll
        case hoverDelayMs, excludedBundleIDs, showOtherSpaces, autoCheckUpdates
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            // Settings saved before the feature switches existed have none.
            minimizeOnClick: try container.decodeIfPresent(Bool.self, forKey: .minimizeOnClick) ?? true,
            showPreviews: try container.decodeIfPresent(Bool.self, forKey: .showPreviews) ?? true,
            switchOnScroll: try container.decodeIfPresent(Bool.self, forKey: .switchOnScroll) ?? true,
            hoverDelayMs: try container.decode(Int.self, forKey: .hoverDelayMs),
            excludedBundleIDs: try container.decode(Set<String>.self, forKey: .excludedBundleIDs),
            showOtherSpaces: try container.decode(Bool.self, forKey: .showOtherSpaces),
            // Settings saved before 1.0.0 have no such field.
            autoCheckUpdates: try container.decodeIfPresent(Bool.self, forKey: .autoCheckUpdates) ?? true
        )
    }

    private static func clampedDelay(_ value: Int) -> Int {
        min(max(value, hoverDelayRange.lowerBound), hoverDelayRange.upperBound)
    }
}

/// Persists `RevzenSettings` as one JSON value in `UserDefaults`.
public struct SettingsStore {
    public static let key = "settings.v1"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Returns the stored settings, or the defaults when nothing is stored yet.
    /// Throws when a stored value exists but does not decode.
    public func load() throws -> RevzenSettings {
        guard let data = defaults.data(forKey: Self.key) else {
            return RevzenSettings()
        }
        return try JSONDecoder().decode(RevzenSettings.self, from: data)
    }

    public func save(_ settings: RevzenSettings) throws {
        defaults.set(try JSONEncoder().encode(settings), forKey: Self.key)
    }
}
