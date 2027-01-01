import AppKit
import Carbon.HIToolbox
import IOKit.pwr_mgt
import ScreenCaptureKit
import Vision

/// The words read off a window, and those along its top edge (where private windows say so).
struct ScreenWords: Sendable {
    var text: String
    var topLines: [String]
}

/// How the recorder looks at the Mac; tests give it a made-up one.
@MainActor
struct ScreenEyes {
    var glance: @MainActor () -> ScreenGlance?
    /// Seconds since the keyboard or mouse was last touched.
    var idle: () -> TimeInterval
    /// A video or a call is keeping the display on, so sitting still isn't being away.
    var isWatching: @MainActor () -> Bool
    /// A password field has the keyboard.
    var isTypingSecret: () -> Bool
    var isAllowed: () -> Bool
    var read: @Sendable (ScreenGlance) async -> ScreenWords?

    static let live = ScreenEyes(
        glance: ScreenLook.glance,
        idle: { CGEventType(rawValue: ~0).map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) } ?? 0 },
        isWatching: ScreenLook.isDisplayHeldOn,
        isTypingSecret: { IsSecureEventInputEnabled() },
        isAllowed: { RecordingPermissions.systemAudioAllowed },
        read: { await ScreenLook.read($0) })
}

enum ScreenLook {
    @MainActor
    static func glance() -> ScreenGlance? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        var glance = ScreenGlance(app: app.localizedName ?? app.bundleIdentifier ?? "Unknown app", bundleID: app.bundleIdentifier,
                                  pid: app.processIdentifier)
        // Front to back, so the first ordinary window of the front app is the one in use.
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for window in windows {
            guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == app.processIdentifier,
                  (window[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let width = (bounds["Width"] as? NSNumber)?.doubleValue, width > 200,
                  let height = (bounds["Height"] as? NSNumber)?.doubleValue, height > 120 else { continue }
            glance.window = (window[kCGWindowNumber as String] as? NSNumber)?.uint32Value
            glance.title = window[kCGWindowName as String] as? String
            break
        }
        return glance
    }

    @MainActor
    static func isDisplayHeldOn() -> Bool {
        var status: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsStatus(&status) == kIOReturnSuccess,
              let held = status?.takeRetainedValue() as? [String: Any] else { return false }
        return ((held["PreventUserIdleDisplaySleep"] as? NSNumber)?.intValue ?? 0) > 0
    }

    /// Takes a picture of that one window, reads it on this Mac, and lets the picture go: it's
    /// never written anywhere.
    nonisolated static func read(_ glance: ScreenGlance) async -> ScreenWords? {
        guard let id = glance.window,
              let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
              let window = content.windows.first(where: { $0.windowID == id && $0.owningApplication?.processID == glance.pid }),
              !ScreenPrivacy.isPrivateWindow(title: window.title, bundleID: glance.bundleID) else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let scale = min(CGFloat(filter.pointPixelScale), 2_600 / max(filter.contentRect.width, 1))
        let config = SCStreamConfiguration()
        config.width = Int(filter.contentRect.width * scale)
        config.height = Int(filter.contentRect.height * scale)
        config.showsCursor = false
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { return nil }
        return words(in: image)
    }

    nonisolated static func words(in image: CGImage) -> ScreenWords? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.automaticallyDetectsLanguage = true
        guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { return nil }
        var lines: [String] = [], top: [String] = []
        for found in request.results ?? [] {
            guard let best = found.topCandidates(1).first, best.confidence >= 0.4 else { continue }
            if found.boundingBox.minY > 0.85 { top.append(best.string) }
            // Lone icons and digits read as letters say nothing.
            if best.string.count >= 4 { lines.append(best.string) }
        }
        return ScreenWords(text: ScreenPrivacy.redact(lines.joined(separator: "\n")), topLines: top)
    }
}
