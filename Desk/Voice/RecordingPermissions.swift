import AppKit
import AVFoundation
import CoreGraphics
import ScreenCaptureKit

/// The two macOS permissions meeting recording needs, and the ways back when one is missing.
///
/// Screen & System Audio Recording is the tricky one: macOS reads it once, when Desk starts.
/// Turning the switch on in System Settings while Desk is open changes nothing for the copy
/// that's running, so "start again" fails the same way until Desk is quit and reopened.
@MainActor
enum RecordingPermissions {
    /// Whether this running copy of Desk may record the Mac's audio. Stays false after the
    /// switch is turned on, until Desk is reopened.
    static var systemAudioAllowed: Bool { CGPreflightScreenCaptureAccess() }

    /// The microphone was refused (as opposed to never asked).
    static var microphoneRefused: Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        return status == .denied || status == .restricted
    }

    /// Whether an error from ScreenCaptureKit means "not allowed" (rather than, say, no display).
    nonisolated static func isNotAllowed(_ error: any Error) -> Bool {
        let error = error as NSError
        return error.domain == SCStreamErrorDomain && error.code == SCStreamError.Code.userDeclined.rawValue
    }

    static func openSystemAudioSettings() {
        open([
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture",
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ScreenCapture",
        ])
    }

    static func openMicrophoneSettings() {
        open([
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone",
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Microphone",
        ])
    }

    /// Starts a fresh copy of Desk and quits this one, so macOS reads the permissions again.
    static func reopenDesk() {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, _ in
            Task { @MainActor in NSApp.terminate(nil) }
        }
    }

    private static func open(_ pages: [String]) {
        for page in pages {
            if let url = URL(string: page), NSWorkspace.shared.open(url) { return }
        }
    }
}
