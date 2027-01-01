import SwiftUI
import AppKit

/// Settings → Screen: on or off, what's never looked at, when and by what the recap is
/// written, and how long the details are kept.
struct ScreenSettingsView: View {
    @Environment(ScreenRecorder.self) private var screen
    @State private var isAllowed = RecordingPermissions.systemAudioAllowed
    @State private var confirmDelete = false
    @State private var cloudPick: ProviderConfig?

    var body: some View {
        @Bindable var screen = screen
        let providers = screen.providers()
        Form {
            Section("Screen recap") {
                Toggle("Note what's on screen through the day", isOn: Binding(get: { screen.isOn }, set: { $0 ? screen.turnOn() : screen.turnOff() }))
                    .disabled(!screen.isAvailable)
                note("Every few seconds Desk notes the app and window in front. Once a minute it reads the words in that window, on this Mac, and throws the picture away. It works while Desk is open, even behind other windows.")
                LabeledContent("Screen & System Audio Recording") {
                    if isAllowed {
                        Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        HStack(spacing: 6) {
                            Button("Open Settings") { RecordingPermissions.openSystemAudioSettings() }
                            Button("Reopen Desk") { RecordingPermissions.reopenDesk() }
                        }
                    }
                }
                if !isAllowed {
                    note("Turn on Desk in the list that opens, then click Reopen Desk. Without it Desk only knows which app is in front.")
                }
            }
            Section("Never look at") {
                ForEach(screen.privateApps) { app in
                    LabeledContent(app.name) {
                        Button("Remove") { screen.removePrivateApp(app) }
                    }
                }
                Menu("Add an App") {
                    ForEach(runningApps) { app in Button(app.name) { screen.addPrivateApp(app) } }
                    Divider()
                    Button("Choose Another…") { chooseApp() }
                }
                note("Only the time is counted, without saying which app it was. Adding an app also clears what was already noted from it; recaps already written stay. Private browser windows and password fields are skipped when Desk can tell, but it can miss one: pause first when it matters.")
            }
            Section("The recap") {
                Picker("Write it at", selection: $screen.recapMinutes) {
                    ForEach(Array(stride(from: 12 * 60, through: 23 * 60 + 30, by: 30)), id: \.self) { Text(TimeFormat.clock($0)).tag($0) }
                }
                Picker("Written by", selection: Binding(get: { screen.modelChoice }, set: { pick($0, providers) })) {
                    Text("A model on this Mac (automatic)").tag(ScreenRecorder.ModelChoice.automatic)
                    Text("Apple Intelligence").tag(ScreenRecorder.ModelChoice.apple)
                    ForEach(providers) { config in
                        Text(screen.makeProvider(config).info.isLocal ? config.name : "\(config.name) (cloud)")
                            .tag(ScreenRecorder.ModelChoice.provider(config.id))
                    }
                }
                switch screen.resolveModel() {
                case .success(let model):
                    note(model.isLocal ? "\(model.name) writes it. Nothing leaves your own machines."
                         : "\(model.name) is sent each day's log: times, window titles, and some of the words on screen.")
                case .failure(let problem):
                    Text(problem.message).font(.system(size: 11)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                note("Models are added on the Chat page.")
            }
            Section("Kept on this Mac") {
                Picker("Forget titles and words after", selection: $screen.keepDays) {
                    Text("1 day").tag(1)
                    Text("7 days").tag(7)
                    Text("14 days").tag(14)
                    Text("30 days").tag(30)
                }
                note("The time per app and the written recaps stay until you delete them. None of it is synced, shared, or in backups.")
                Button("Delete Everything…", role: .destructive) { confirmDelete = true }
            }
        }
        .formStyle(.grouped)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            isAllowed = RecordingPermissions.systemAudioAllowed
        }
        .confirmationDialog("Delete every screen recap?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Everything", role: .destructive) { screen.deleteAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every day's times, words and written recap are removed from this Mac. This can't be undone.")
        }
        .alert("Send your day to \(cloudPick?.name ?? "")?", isPresented: Binding(get: { cloudPick != nil }, set: { if !$0 { cloudPick = nil } }),
               presenting: cloudPick) { config in
            Button("Use \(config.name)") { screen.choose(.provider(config.id)) }
            Button("Cancel", role: .cancel) {}
        } message: { config in
            Text("\(config.name) doesn't run on this Mac. To write each recap it's sent the day's log: times, window titles, and some of the words that were on screen. Apps on the never list are left out.")
        }
    }

    /// A cloud model is only chosen after saying what it will be sent.
    private func pick(_ choice: ScreenRecorder.ModelChoice, _ providers: [ProviderConfig]) {
        if case .provider(let id) = choice, let config = providers.first(where: { $0.id == id }), !screen.makeProvider(config).info.isLocal {
            cloudPick = config
        } else {
            screen.choose(choice)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private var runningApps: [PrivateApp] {
        let taken = Set(screen.privateApps.map(\.bundleID) + [Bundle.main.bundleIdentifier ?? ""])
        return NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap { app in
            guard let id = app.bundleIdentifier, !taken.contains(id) else { return nil }
            return PrivateApp(bundleID: id, name: app.localizedName ?? id)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Never Look At It"
        guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier else { return }
        screen.addPrivateApp(PrivateApp(bundleID: id, name: url.deletingPathExtension().lastPathComponent))
    }
}
