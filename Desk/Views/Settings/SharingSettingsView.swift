import SwiftUI

/// Settings → Sharing: the folder this Desk publishes to, my name, and who else is there.
struct SharingSettingsView: View {
    @Environment(SharingService.self) private var sharing
    @Environment(DeviceSync.self) private var sync
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var sharing = sharing
        let _ = sharing.revision
        Form {
            SyncDevicesSection(sync: sync)

            Section("Share my desk") {
                if let folder = sharing.folderURL {
                    LabeledContent("Shared folder") {
                        Text(folder.path(percentEncoded: false))
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                            .textSelection(.enabled).lineLimit(3).multilineTextAlignment(.trailing)
                    }
                    TextField("My name", text: $sharing.displayName)
                        .accessibilityIdentifier("sharing.name")
                    LabeledContent("Status") {
                        if let err = sharing.lastError {
                            Text(err).font(.system(size: 11)).foregroundStyle(Theme.danger).multilineTextAlignment(.trailing)
                        } else if let at = sharing.lastPublished {
                            Text("Published \(at.formatted(date: .omitted, time: .shortened))").foregroundStyle(.secondary)
                        } else {
                            Text("Publishing…").foregroundStyle(.secondary)
                        }
                    }
                    HStack {
                        Button("Change Folder…") { sharing.chooseFolder() }
                        Button("Publish Now") { sharing.publishNow() }
                        Spacer()
                        Button("Stop Sharing", role: .destructive) { sharing.stopSharing() }
                    }
                    Toggle("Share my calendar events", isOn: $sharing.shareCalendarEvents)
                        .accessibilityIdentifier("sharing.calendar")
                    Text("Desk keeps one file in that folder — \(sharing.ownFileURL?.lastPathComponent ?? "") — with your notes, blocks and routines\(sharing.shareCalendarEvents ? ", plus the events on your enabled calendars for the weeks around today," : "") rewritten a moment after anything changes. Nothing else leaves this Mac.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("See each other's desks").font(.headline)
                        Text("Choose a folder you both can see. The simplest is a folder in iCloud Drive: in Finder, right‑click it → Share → Collaborate, and invite your partner's Apple ID. Then each of you picks that folder here.")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("No server is involved — the folder's own sync moves two small files. Each Desk only writes its own file and reads the other's.")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let err = sharing.lastError {
                            Text(err).font(.system(size: 11)).foregroundStyle(Theme.danger)
                        }
                        Button("Choose Shared Folder…") { sharing.chooseFolder() }
                            .keyboardShortcut(.defaultAction)
                            .accessibilityIdentifier("sharing.choose")
                    }
                    .padding(.vertical, 4)
                }
            }

            if sharing.isSharing {
                Section("Partners in the folder") {
                    if sharing.partners.isEmpty {
                        Text("Nobody yet. Once your partner picks the same folder in their Desk, their desk appears here and as a switch in the toolbar.")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        ForEach(sharing.partners) { p in
                            HStack {
                                Image(systemName: "person").foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(p.name)
                                    Text("Updated \(p.updatedAt.formatted(date: .abbreviated, time: .shortened)) · \(p.document.summary)")
                                        .font(.system(size: 11)).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Show") { appState.showPartner(p.id) }
                            }
                        }
                    }
                    Toggle("Show partners' blocks and events on my schedule", isOn: $sharing.showPartnerBlocks)
                    Text("Their blocks and calendar events appear outlined next to yours, so you can see when they're busy. Nothing you do can change them.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// Settings → Sharing → Sync my devices: the same planner on this Mac and the owner's
/// other devices, through a folder only they can see.
private struct SyncDevicesSection: View {
    @Bindable var sync: DeviceSync

    var body: some View {
        Section("Sync my devices") {
            if !sync.isAvailable {
                Text("Not available: this Desk is running on a temporary planner.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            } else if let join = sync.pendingJoin {
                joinConfirmation(join)
            } else if sync.isOn, let folder = sync.folderURL {
                LabeledContent("Sync folder") {
                    Text(folder.path(percentEncoded: false))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .textSelection(.enabled).lineLimit(3).multilineTextAlignment(.trailing)
                }
                TextField("This Mac’s name", text: $sync.deviceName)
                    .accessibilityIdentifier("sync.name")
                LabeledContent("Status") { status }
                ForEach(sync.devices) { device in
                    HStack {
                        Image(systemName: "laptopcomputer.and.iphone").foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.name)
                            Text("Last change \(device.updatedAt.formatted(date: .abbreviated, time: .shortened)) · \(device.summary)")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                }
                HStack {
                    Button("Change Folder…") { chooseFolder() }
                    Button("Sync Now") { sync.syncSoon(after: .zero) }
                    Spacer()
                    Button("Stop Syncing", role: .destructive) { sync.stop() }
                }
                Text("Desk keeps one file per device in that folder and merges the others into this planner: the latest change to a block, a note or a task wins, and what you delete is deleted everywhere. Meeting transcripts stay on this Mac. Stopping keeps the planner on every device as it is.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("The same planner on your Mac and iPhone").font(.headline)
                    Text("Choose a folder only you can see, for example a new “Desk Sync” folder in iCloud Drive. Then, in Desk on your iPhone, tap the + beside your avatar (with a partner connected, touch and hold the avatars and choose Sharing…) and pick the same folder under Sync my devices.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("No server is involved. Don’t use the folder you share with a partner: the sync file holds everything, projects included. The first time two devices meet, Desk saves a backup of each, then merges them — nothing is replaced.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let err = sync.lastError {
                        Text(err).font(.system(size: 11)).foregroundStyle(Theme.danger)
                    }
                    Button("Choose Sync Folder…") { chooseFolder() }
                        .accessibilityIdentifier("sync.choose")
                }
                .padding(.vertical, 4)
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        if let err = sync.lastError {
            Text(err).font(.system(size: 11)).foregroundStyle(Theme.danger).multilineTextAlignment(.trailing)
        } else if sync.waiting > 0 {
            Text("Waiting for iCloud to download \(sync.waiting) file\(sync.waiting == 1 ? "" : "s")…").foregroundStyle(.secondary)
        } else if let at = sync.lastSynced {
            Text("Synced \(at.formatted(date: .omitted, time: .shortened))").foregroundStyle(.secondary)
        } else {
            Text("Syncing…").foregroundStyle(.secondary)
        }
    }

    private func joinConfirmation(_ join: DeviceSync.JoinPreview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Merge with what’s in “\(join.folderName)”?").font(.headline)
            ForEach(join.devices) { device in
                Text("\(device.name): \(device.summary), last change \(device.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.system(size: 12))
            }
            if join.waiting > 0 {
                Text("\(join.waiting) file\(join.waiting == 1 ? " is" : "s are") still downloading from iCloud and will be merged when \(join.waiting == 1 ? "it arrives" : "they arrive").")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Text("Desk first saves a backup of this Mac’s planner, then merges the two: blocks, notes and tasks from both are kept. Only merge with your own devices.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Merge and Sync") { sync.confirmJoin() }
                    .keyboardShortcut(.defaultAction)
                Button("Cancel", role: .cancel) { sync.cancelJoin() }
            }
        }
        .padding(.vertical, 4)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.title = "Choose Sync Folder"
        panel.message = "Pick a folder only your own devices can see, for example a new folder in iCloud Drive."
        panel.prompt = "Sync Here"
        if let current = sync.folderURL {
            panel.directoryURL = current
        } else {
            panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        sync.chooseFolder(url)
    }
}
