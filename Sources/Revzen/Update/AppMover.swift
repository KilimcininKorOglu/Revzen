import AppKit
import RevzenCore

/// Offers to move Revzen to Applications when it runs from a disk image.
@MainActor
enum AppMover {
    private static let destination = URL(fileURLWithPath: "/Applications/\(AppInfo.name).app", isDirectory: true)

    /// True on a disk image, and for an app that macOS runs from a temporary
    /// read-only path (App Translocation).
    static var isOnReadOnlyVolume: Bool {
        do {
            return try Bundle.main.bundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly ?? false
        } catch {
            DebugLog.error(.app, "could not read the volume of Revzen: \(error.localizedDescription)")
            return false
        }
    }

    /// Why an update cannot be installed here, or nil when it can.
    static var updateProblem: String? {
        guard isOnReadOnlyVolume else { return nil }
        return "Revzen runs from a disk image. Quit Revzen, open it again and choose \"Move to Applications\"."
    }

    /// Asks the user, then moves. True when Revzen quits to open again from
    /// Applications.
    static func offerMove() async -> Bool {
        let action = AppMove.action(
            isReadOnlyVolume: isOnReadOnlyVolume, destination: installed(), bundleID: AppInfo.bundleID, version: AppInfo.version)
        DebugLog.event(.app, "running from \(Bundle.main.bundleURL.path), move to Applications: \(action)")
        guard let alert = alert(for: action) else { return false }
        // An accessory app does not come forward on its own.
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        do {
            try await move(copies: action != .openInstalled)
            return true
        } catch AppReplacer.Failure.cancelled {
            DebugLog.event(.app, "administrator prompt cancelled, Revzen was not moved")
        } catch {
            ErrorReporter.present("Revzen could not move to Applications", error: error)
        }
        return false
    }

    private static func installed() -> AppMove.Destination {
        guard FileManager.default.fileExists(atPath: destination.path) else { return .empty }
        let bundle = Bundle(url: destination)
        let version = bundle?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return .item(bundleID: bundle?.bundleIdentifier, version: version.flatMap(SemanticVersion.init))
    }

    private static func alert(for action: AppMove.Action) -> NSAlert? {
        let alert = NSAlert()
        let reason = "Revzen runs from a disk image. It cannot update itself or open at login from there."
        switch action {
        case .none, .refuse:
            return nil
        case .copy:
            alert.messageText = "Move Revzen to Applications?"
            alert.informativeText = reason
            alert.addButton(withTitle: "Move to Applications")
        case .replaceOlder:
            alert.messageText = "Move Revzen to Applications?"
            alert.informativeText = "\(reason) The older Revzen in Applications is replaced."
            alert.addButton(withTitle: "Move to Applications")
        case .openInstalled:
            alert.messageText = "Revzen is already in Applications"
            alert.informativeText = reason
            alert.addButton(withTitle: "Open from Applications")
        }
        alert.addButton(withTitle: "Not Now")
        return alert
    }

    /// The copy loses the download mark of macOS, because a marked app can
    /// run from a read-only path again. So Revzen checks the signature and
    /// the notarization first, as for an update. Nothing can change the app
    /// between the check and the copy, because its volume is read-only.
    private static func move(copies: Bool) async throws {
        let source = Bundle.main.bundleURL
        if copies {
            guard let version = AppInfo.version else { throw UpdateFailure.wrongApp("version \(AppInfo.versionString)") }
            try CodeCheck.verify(app: source, version: version)
        }
        try await quitOtherCopies()
        if copies {
            try await AppReplacer.copy(source, to: destination)
        }
        try AppReplacer.relaunch(destination)
    }

    /// `open` would bring a running copy forward instead of the new one, and
    /// two copies would both handle each Dock click.
    private static func quitOtherCopies() async throws {
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: AppInfo.bundleID)
            .filter { $0 != .current }
        for other in others { other.terminate() }
        for _ in 0..<50 where others.contains(where: { !$0.isTerminated }) {
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}
