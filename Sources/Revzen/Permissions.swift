import AppKit
import ApplicationServices
import CoreGraphics
import Observation

/// Tracks the two TCC grants Revzen needs: Accessibility for the event tap and
/// window control, Screen Recording for window previews.
@MainActor
@Observable
final class Permissions {
    /// Reads the grants from macOS. Tests replace the reads.
    struct Reader {
        var accessibility: @MainActor () -> Bool = { AXIsProcessTrusted() }
        var screenRecording: @MainActor () -> Bool = { CGPreflightScreenCaptureAccess() }
    }

    private(set) var accessibility: Bool
    private(set) var screenRecording: Bool

    @ObservationIgnored private let reader: Reader
    @ObservationIgnored private var pollTask: Task<Void, Never>?

    init(reader: Reader = Reader()) {
        self.reader = reader
        accessibility = reader.accessibility()
        screenRecording = reader.screenRecording()
    }

    func refresh() {
        let (newAccessibility, newScreenRecording) = (reader.accessibility(), reader.screenRecording())
        guard (newAccessibility, newScreenRecording) != (accessibility, screenRecording) else { return }
        DebugLog.event(.app, "permissions: accessibility=\(newAccessibility) screenRecording=\(newScreenRecording)")
        accessibility = newAccessibility
        screenRecording = newScreenRecording
    }

    func requestAccessibility() {
        // The literal is the value of kAXTrustedCheckOptionPrompt, a C global
        // that Swift 6 does not accept as concurrency-safe.
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options) {
            openPrivacyPane("Privacy_Accessibility")
        }
    }

    func requestScreenRecording() {
        if !CGRequestScreenCaptureAccess() {
            openPrivacyPane("Privacy_ScreenCapture")
        }
    }

    /// Keeps both grants current and reports the Accessibility grant: now
    /// when it exists, and then each time it is given or taken away. macOS
    /// sends no notification for either, so this polls.
    func watch(every interval: Duration = .seconds(1), onAccessibility: @escaping @MainActor (Bool) -> Void) {
        pollTask?.cancel()
        refresh()
        // Kept apart from `accessibility`, which the Settings window can
        // refresh before this loop sees the change.
        var reported = accessibility
        if reported {
            onAccessibility(true)
        }
        pollTask = Task { [weak self] in
            while true {
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    return  // cancelled by stopWatching()
                }
                guard let self else { return }
                self.refresh()
                if self.accessibility != reported {
                    reported = self.accessibility
                    onAccessibility(reported)
                }
            }
        }
    }

    func stopWatching() {
        pollTask?.cancel()
        pollTask = nil
    }

    private func openPrivacyPane(_ anchor: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") else {
            preconditionFailure("invalid System Settings URL for \(anchor)")
        }
        NSWorkspace.shared.open(url)
    }
}
