import AppKit
import SwiftUI

/// A small floating strip at the bottom of the screen while Desk listens. It never takes
/// focus, so whatever app you're typing in (Claude) stays in front.
@MainActor
final class VoiceHUDPanel {
    private weak var voice: VoiceController?
    private var panel: NSPanel?

    init(voice: VoiceController) { self.voice = voice }

    func setVisible(_ visible: Bool) {
        if visible {
            let panel = panel ?? makePanel()
            self.panel = panel
            position(panel)
            panel.orderFrontRegardless()
        } else {
            panel?.orderOut(nil)
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
                            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        if let voice {
            // Fixed size with the strip pinned to the bottom: the clear area above lets clicks
            // through, and the panel never has to follow the text as it grows.
            let host = NSHostingView(rootView: VoiceHUDView().environment(voice)
                .frame(width: Self.size.width, height: Self.size.height, alignment: .bottom))
            host.sizingOptions = []
            panel.contentView = host
        }
        return panel
    }

    static let size = CGSize(width: 480, height: 240)

    private func position(_ panel: NSPanel) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let size = Self.size
        let visible = screen.visibleFrame
        panel.setFrame(NSRect(x: visible.midX - size.width / 2, y: visible.minY + 28, width: size.width, height: size.height), display: true)
    }
}

struct VoiceHUDView: View {
    @Environment(VoiceController.self) private var voice

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if voice.phase != .idle { status }
            if let notice = voice.notice { noticeRow(notice) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(width: 460, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.08)))
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var status: some View {
        switch voice.phase {
        case .preparingDictation, .preparingMeeting:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Getting the microphone ready…").font(.system(size: 13)).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { voice.cancel() }.buttonStyle(.borderless)
            }
        case .dictating:
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    PulsingDot()
                    Text(voice.sendsToClaude ? "Listening for Claude" : "Listening").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    Spacer()
                    Text(voice.shortcutDisplay.isEmpty ? "esc cancel" : "\(voice.shortcutDisplay) \(voice.sendsToClaude ? "send" : "paste") · esc cancel")
                        .font(.system(size: 11)).foregroundStyle(.tertiary)
                }
                liveText(final: voice.dictatedText, partial: voice.partialText, placeholder: "Start talking…")
                HStack {
                    Spacer()
                    Button("Cancel") { voice.finishDictation(send: false) }.buttonStyle(.borderless)
                    Button(voice.sendsToClaude ? "Send to Claude" : "Paste") { voice.finishDictation(send: true) }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                }
            }
        case .recording:
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    PulsingDot()
                    Text(voice.meetingTitle).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    if let start = voice.meetingStartedAt {
                        TimelineView(.periodic(from: start, by: 1)) { ctx in
                            Text(TranscriptFormatter.clock(ctx.date.timeIntervalSince(start)))
                                .font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button("Stop & Save") { voice.stopMeeting() }
                        .buttonStyle(.borderedProminent).controlSize(.small).tint(.red)
                }
                if let said = copilotLine {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "sparkles").font(.system(size: 11)).foregroundStyle(.tint)
                        Text(said.text).font(.system(size: 12.5, weight: .medium)).lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button("Open") { voice.showLiveMeeting() }.buttonStyle(.borderless).font(.system(size: 11))
                    }
                }
                if let last = lastLine {
                    Text(last).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                }
                if let reason = voice.micOnlyReason {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(reason).font(.system(size: 11)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        if voice.micOnlyNeedsPermission {
                            Button("Open Settings") { RecordingPermissions.openSystemAudioSettings() }
                                .buttonStyle(.borderless).font(.system(size: 11))
                        }
                    }
                }
            }
        case .finishing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(voice.isRecordingMeeting || voice.meetingStartedAt != nil ? "Saving the transcript…" : "Finishing…")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
            }
        case .idle:
            EmptyView()
        }
    }

    /// The copilot's latest answer or heads-up, shown over whatever app is in front.
    private var copilotLine: CopilotLine? {
        voice.copilot?.lines.last { $0.kind == .heads || $0.kind == .answer }
    }

    /// The latest words of the meeting, whoever said them.
    private var lastLine: String? {
        if let partial = voice.meetingPartial.values.first(where: { !$0.isEmpty }) { return partial }
        return voice.meetingSegments.last?.text
    }

    private func liveText(final: String, partial: String, placeholder: String) -> some View {
        Group {
            if final.isEmpty && partial.isEmpty {
                Text(placeholder).foregroundStyle(.tertiary)
            } else {
                Text(final + (final.isEmpty || partial.isEmpty ? "" : " ")) + Text(partial).foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 15))
        .lineLimit(4)
        .truncationMode(.head)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func noticeRow(_ notice: VoiceController.Notice) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: notice.kind == .success ? "checkmark.circle.fill" : notice.kind == .warning ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .foregroundStyle(notice.kind == .success ? .green : notice.kind == .warning ? .orange : .secondary)
            Text(notice.text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if notice.meetingID != nil {
                Button("Open") { voice.openNoticeMeeting() }.buttonStyle(.borderless)
            }
            if let fix = notice.fix {
                Button(fix.label) { voice.applyNoticeFix() }.buttonStyle(.borderless)
            }
            Button { voice.dismissNotice() } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless).foregroundStyle(.secondary)
        }
    }
}

private struct PulsingDot: View {
    @State private var on = false
    var body: some View {
        Circle().fill(.red).frame(width: 9, height: 9)
            .opacity(on ? 1 : 0.35)
            .animation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true), value: on)
            .onAppear { on = true }
            .accessibilityHidden(true)
    }
}
