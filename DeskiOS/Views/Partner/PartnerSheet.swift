import SwiftUI
import UniformTypeIdentifiers

/// Sharing: your name (for the avatar) and the folder the Macs share their desks through.
/// The phone only reads that folder.
struct PartnerSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var picksFolder = false

    var body: some View {
        @Bindable var partners = model.partners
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
                    if let folder = partners.folderName {
                        LabeledContent("Folder", value: folder)
                        Button("Choose Another Folder…") { picksFolder = true }
                        Button("Stop Reading This Folder", role: .destructive) {
                            partners.disconnect()
                            model.owner = .me
                        }
                    } else {
                        Button("Choose Shared Folder…") { picksFolder = true }
                    }
                    if let problem = partners.lastError {
                        Text(problem)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("Shared folder")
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
            .refreshable { partners.reload() }
            .navigationTitle("Sharing")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                        .labelStyle(.iconOnly)
                }
            }
            .fileImporter(isPresented: $picksFolder, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result { partners.connect(to: url) }
            }
        }
        .tint(DeskTheme.accentBlue)
    }
}
