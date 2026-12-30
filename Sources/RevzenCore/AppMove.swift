/// Decides what happens when the app runs from a volume that nothing can
/// write to, such as the disk image it was downloaded in. It cannot update
/// itself there, and launch at login points to a path that disappears.
public enum AppMove {
    /// What is at the place of the app in the Applications folder.
    public enum Destination: Sendable, Equatable {
        case empty
        case item(bundleID: String?, version: SemanticVersion?)
    }

    public enum Action: Sendable, Equatable {
        /// The app can stay where it is.
        case none
        case copy
        /// Copy over an older or unreadable version of this app.
        case replaceOlder
        /// Applications already has this version or a newer one.
        case openInstalled
        /// Another item has the name of the app. It is never replaced.
        case refuse
    }

    public static func action(
        isReadOnlyVolume: Bool,
        destination: Destination,
        bundleID: String,
        version: SemanticVersion?
    ) -> Action {
        guard isReadOnlyVolume else { return .none }
        guard case .item(let installedID, let installed) = destination else { return .copy }
        guard installedID == bundleID else { return .refuse }
        let isOlder = installed == nil || ReleaseVerification.isNewer(version, than: installed)
        return isOlder ? .replaceOlder : .openInstalled
    }
}
