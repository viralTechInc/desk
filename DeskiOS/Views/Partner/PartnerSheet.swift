import SwiftUI
import UniformTypeIdentifiers

/// Sharing: your name (for the avatar), "Sync my devices" (this planner and the Mac's kept
/// the same through a folder of your own), and the folder partners share their desks
/// through, which the phone only reads.
struct PartnerSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var picksFolder = false
    /// What the Files sheet is choosing a folder for (one sheet serves both).
    @State private var pickingSyncFolder = false

    var body: some View {
        @Bindable var partners = model.partners
        @Bindable var sync = model.sync
        NavigationStack {
            DeskForm {
                Section {
                    TextField("Your name", text: $partners.myName)
                        .textContentType(.name)
                        .autocorrectionDisabled()
                } header: {
                    Text("You")
                } footer: {
                    Text("Used for the initials on your avatar.")
                }

                Section {
                    if !sync.isAvailable {
                        Text("Not available here: this is a sample planner.")
                            .foregroundStyle(DeskTheme.textSecondary)
                    } else if let join = sync.pendingJoin {
                        ForEach(join.devices) { device in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(device.name)
                                    .foregroundStyle(DeskTheme.textPrimary)
                                Text("\(device.summary) · last change \(device.updatedAt.formatted(.relative(presentation: .named)))")
                                    .font(.footnote)
                                    .foregroundStyle(DeskTheme.textSecondary)
                            }
                        }
                        if join.waiting > 0 {
                            Text("\(join.waiting) file\(join.waiting == 1 ? " is" : "s are") still downloading from iCloud.")
                                .font(.footnote)
                                .foregroundStyle(DeskTheme.textSecondary)
                        }
                        Button("Merge and Sync") { sync.confirmJoin() }
                        Button("Cancel", role: .cancel) { sync.cancelJoin() }
                    } else if sync.isOn, let folder = sync.folderURL {
                        LabeledContent("Folder", value: folder.lastPathComponent)
                        TextField("This iPhone’s name", text: $sync.deviceName)
                            .autocorrectionDisabled()
                        LabeledContent("Status", value: syncStatus)
                        ForEach(sync.devices) { device in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(device.name)
                                    .foregroundStyle(DeskTheme.textPrimary)
                                Text("Last change \(device.updatedAt.formatted(.relative(presentation: .named)))")
                                    .font(.footnote)
                                    .foregroundStyle(DeskTheme.textSecondary)
                            }
                        }
                        Button("Sync Now") { sync.syncSoon(after: .zero) }
                        Button("Choose Another Folder…") { pickFolder(forSync: true) }
                        Button("Stop Syncing", role: .destructive) { sync.stop() }
                    } else {
                        Button("Choose Sync Folder…") { pickFolder(forSync: true) }
                    }
                    if let problem = sync.lastError {
                        Text(problem)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("Sync my devices")
                } footer: {
                    if sync.pendingJoin != nil {
                        Text("Desk first saves a backup of this iPhone’s planner, then merges the two: blocks, notes and tasks from both are kept. Only merge with your own devices.")
                    } else if sync.isOn {
                        Text("The same planner here and on your other devices: the latest change to a block, a note or a task wins, and what you delete is deleted everywhere. The iPhone syncs while Desk is open.")
                    } else {
                        Text("Keeps this planner and the one in Desk on your Mac the same. Pick the folder chosen on the Mac under Settings → Sharing → Sync my devices: a folder only you can see, not one shared with a partner.")
                    }
                }

                Section {
                    if let folder = partners.folderName {
                        LabeledContent("Folder", value: folder)
                        Button("Choose Another Folder…") { pickFolder(forSync: false) }
                        Button("Stop Reading This Folder", role: .destructive) {
                            partners.disconnect()
                            model.owner = .me
                        }
                    } else {
                        Button("Choose Shared Folder…") { pickFolder(forSync: false) }
                    }
                    if let problem = partners.lastError {
                        Text(problem)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("A partner’s desk")
                } footer: {
                    Text("Pick the folder chosen in Desk on the Mac under Settings → Sharing, usually one in iCloud Drive. Desk on iPhone reads the desks in it and never changes them.")
                }

                if partners.isConnected {
                    Section {
                        if partners.desks.isEmpty {
                            Text("No desks in this folder yet.")
                                .foregroundStyle(DeskTheme.textSecondary)
                        }
                        ForEach(partners.desks) { desk in
                            Button {
                                partners.selectedID = desk.id
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(desk.name)
                                            .foregroundStyle(DeskTheme.textPrimary)
                                        Text("Updated \(desk.updatedAt.formatted(.relative(presentation: .named)))")
                                            .font(.footnote)
                                            .foregroundStyle(DeskTheme.textSecondary)
                                    }
                                    Spacer()
                                    if partners.partner?.id == desk.id {
                                        Image(systemName: "checkmark")
                                            .fontWeight(.semibold)
                                            .foregroundStyle(DeskTheme.accentBlue)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    } header: {
                        Text("Desk to show")
                    }
                }
            }
            .refreshable {
                partners.reload()
                await sync.syncNow()
            }
            .navigationTitle("Sharing")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                        .labelStyle(.iconOnly)
                }
            }
            .fileImporter(isPresented: $picksFolder, allowedContentTypes: [.folder]) { result in
                guard case .success(let url) = result else { return }
                if pickingSyncFolder { sync.chooseFolder(url) } else { partners.connect(to: url) }
            }
        }
        .tint(DeskTheme.accentBlue)
    }

    private func pickFolder(forSync: Bool) {
        pickingSyncFolder = forSync
        picksFolder = true
    }

    private var syncStatus: String {
        let sync = model.sync
        if sync.lastError != nil { return "Needs attention" }
        if sync.waiting > 0 { return "Waiting for iCloud" }
        if let at = sync.lastSynced { return "Synced \(at.formatted(date: .omitted, time: .shortened))" }
        return "Syncing…"
    }
}
