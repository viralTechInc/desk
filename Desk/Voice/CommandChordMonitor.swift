import AppKit

/// Watches for both Command keys held at once (left ⌘ + right ⌘), in any app. Seeing keys
/// typed in other apps needs Accessibility permission, the same one Desk uses to paste.
@MainActor
final class CommandChordMonitor {
    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var bothDown = false

    /// Device-dependent modifier bits (IOKit's NX_DEVICELCMDKEYMASK / NX_DEVICERCMDKEYMASK).
    nonisolated static let leftCommand: UInt = 0x08
    nonisolated static let rightCommand: UInt = 0x10

    var isInstalled: Bool { localMonitor != nil }

    func install() {
        uninstall()
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let raw = event.modifierFlags.rawValue
            MainActor.assumeIsolated { self?.update(raw) }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let raw = event.modifierFlags.rawValue
            MainActor.assumeIsolated { self?.update(raw) }
            return event
        }
    }

    func uninstall() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
        bothDown = false
    }

    /// Both ⌘ keys down, and no other modifier (so ⌘⇧… shortcuts never trigger it).
    nonisolated static func isChord(_ raw: UInt) -> Bool {
        let both = leftCommand | rightCommand
        let others = NSEvent.ModifierFlags([.shift, .option, .control]).rawValue
        return raw & both == both && raw & others == 0
    }

    private func update(_ raw: UInt) {
        let now = Self.isChord(raw)
        guard now != bothDown else { return }
        bothDown = now
        if now { onPress?() } else { onRelease?() }
    }
}
