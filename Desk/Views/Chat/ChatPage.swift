import SwiftUI

/// Chat: a conversation with Claude, ChatGPT or a local model, where the person decides what
/// from their Desk goes along. The column on the left picks items (About me, projects, whole
/// folders, meetings, library files) and how far the model may reach; the bar above the
/// message field shows exactly what will be sent with the next message.
struct ChatPage: View {
    @Environment(AssistantModel.self) private var chat
    @Environment(PlannerStore.self) private var store
    @State private var previewing = false

    var body: some View {
        let _ = store.revision
        let context = ChatContext(store: store, library: LibraryWorkspace(root: chat.libraryURL))
        HStack(spacing: 0) {
            ChatSourcesPanel(context: context)
                .frame(width: 290)
                .overlay(alignment: .trailing) { Hairline(vertical: true) }
            AssistantView(
                model: chat,
                sharing: { chat.picked.compactMap { context.piece($0) } },
                composerAccessory: AnyView(SharingBar(context: context, previewing: $previewing)))
                .background(Theme.surface)
        }
        .sheet(isPresented: $previewing) {
            SharingPreview(context: context)
        }
    }
}

/// The left column: what the model may reach, and the items to share.
private struct ChatSourcesPanel: View {
    let context: ChatContext
    @Environment(AssistantModel.self) private var chat
    @Environment(PlannerStore.self) private var store
    @State private var query = ""
    @State private var groups: [ChatContext.ChoiceGroup] = []
    @State private var collapsed: Set<String> = []

    var body: some View {
        @Bindable var chat = chat
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Chat")
                    .font(Theme.weekHeading)
                    .foregroundStyle(Theme.ink)
                    .accessibilityAddTraits(.isHeader)
                SectionLabel(text: "What it can reach")
                Picker("What it can reach", selection: $chat.access) {
                    ForEach(ChatAccess.allCases) { access in
                        Label(access.label, systemImage: access.symbol).tag(access)
                    }
                }
                .labelsHidden()
                .accessibilityIdentifier("chat.access")
                Text(chat.access.detail)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    SectionLabel(text: "Share with this chat")
                    Spacer()
                    if !chat.picked.isEmpty {
                        Button("Clear") { chat.picked = [] }
                            .buttonStyle(.plain)
                            .font(Theme.caption)
                            .foregroundStyle(Theme.accent)
                    }
                }
                .padding(.top, 6)
                TextField("Search projects, notes, files", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("chat.search")
            }
            .padding(.horizontal, 16)
            .padding(.top, Theme.headerTop + 12)
            .padding(.bottom, 10)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if groups.isEmpty {
                        Text(query.isEmpty ? "Nothing to share yet. Projects, meetings and files in your Desk Library show here." : "Nothing matches.")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.inkMuted)
                            .padding(.vertical, 12)
                    }
                    ForEach(groups) { group in
                        groupHeader(group)
                        if !collapsed.contains(group.id) || !query.isEmpty {
                            ForEach(group.choices) { choice in row(choice) }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 16)
            }
        }
        .background(Theme.canvas)
        .onAppear(perform: refresh)
        .onChange(of: query) { refresh() }
        .onChange(of: store.revision) { refresh() }
    }

    private func refresh() {
        groups = context.groups(matching: query)
    }

    private func groupHeader(_ group: ChatContext.ChoiceGroup) -> some View {
        Button {
            if collapsed.contains(group.id) { collapsed.remove(group.id) } else { collapsed.insert(group.id) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: collapsed.contains(group.id) && query.isEmpty ? "chevron.right" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .frame(width: 10)
                Image(systemName: group.symbol).font(.system(size: 11))
                Text(group.title).font(Theme.sectionLabel).textCase(.uppercase)
                Spacer()
                Text("\(group.choices.count)").font(Theme.caption.monospacedDigit())
            }
            .foregroundStyle(Theme.inkMuted)
            .padding(.horizontal, 6)
            .padding(.top, 12)
            .padding(.bottom, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func row(_ choice: ChatContext.Choice) -> some View {
        let on = chat.isPicked(choice.source)
        return Button { chat.togglePicked(choice.source) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: on ? "checkmark.square.fill" : "square")
                    .foregroundStyle(on ? Theme.accent : Theme.inkFaint)
                VStack(alignment: .leading, spacing: 1) {
                    Text(choice.title)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    Text(choice.detail)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.inkMuted)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on ? Theme.selection : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }
}

/// Above the message field: the picked items, which of them go with the next message, and
/// a way to read exactly what will be sent.
private struct SharingBar: View {
    let context: ChatContext
    @Binding var previewing: Bool
    @Environment(AssistantModel.self) private var chat

    var body: some View {
        let pieces = chat.picked.compactMap { context.piece($0) }
        let fresh = pieces.filter { !chat.wasSent($0) }
        let characters = fresh.reduce(0) { $0 + $1.characters }
        if !chat.picked.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(chat.picked, id: \.self) { source in
                            chip(source, piece: pieces.first { $0.source == source })
                        }
                    }
                }
                HStack(spacing: 8) {
                    Text(summary(fresh: fresh.count, sent: pieces.count - fresh.count, characters: characters))
                        .font(Theme.caption)
                        .foregroundStyle(Theme.inkMuted)
                    if characters > 400_000 {
                        Label("That's a lot; it may be slow or costly.", systemImage: "exclamationmark.triangle")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.danger)
                    }
                    Spacer()
                    Button("Preview what's sent") { previewing = true }
                        .buttonStyle(.plain)
                        .font(Theme.caption)
                        .foregroundStyle(Theme.accent)
                        .accessibilityIdentifier("chat.preview")
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
        }
    }

    private func summary(fresh: Int, sent: Int, characters: Int) -> String {
        var parts: [String] = []
        if fresh > 0 {
            parts.append("\(fresh) item\(fresh == 1 ? "" : "s") go with your next message (about \(Self.tokens(characters)) tokens)")
        }
        if sent > 0 { parts.append("\(sent) already in this chat") }
        return parts.isEmpty ? "" : parts.joined(separator: " · ")
    }

    static func tokens(_ characters: Int) -> String {
        let t = max(1, characters / 4)
        return t >= 1_000 ? "\((t + 500) / 1_000)k" : "\(t)"
    }

    private func chip(_ source: ChatSource, piece: ChatPiece?) -> some View {
        let sent = piece.map { chat.wasSent($0) } ?? false
        return HStack(spacing: 5) {
            Image(systemName: sent ? "checkmark.circle" : "arrow.up.circle")
                .foregroundStyle(sent ? Theme.inkMuted : Theme.accent)
            Text(piece?.title ?? "Removed item")
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 180)
            Button {
                chat.togglePicked(source)
            } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.inkMuted)
            .help(sent ? "Stop sharing (it stays in what was already sent; start a new chat to drop it)" : "Don't share")
        }
        .font(.system(size: 12))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(Theme.selection))
        .help(sent ? "Already sent in this chat" : "Goes with your next message")
    }
}

/// The exact text that goes in front of the next message.
private struct SharingPreview: View {
    let context: ChatContext
    @Environment(AssistantModel.self) private var chat
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let pieces = chat.picked.compactMap { context.piece($0) }.filter { !chat.wasSent($0) }
        let text = ChatContext.preamble(pieces)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("What goes with your next message").font(.headline)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            if let config = chat.selected {
                Text(config.isLocal ?? config.kind.isLocalByDefault
                     ? "Sent to \(config.name) (\(config.model)), which runs on your own machine."
                     : "Sent to \(config.name) (\(config.model)) over the internet.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Text(chat.access == .pickedOnly
                 ? "Nothing else from your Desk is sent: the model has no way to open other items."
                 : "\(chat.access.label): the model can also open items on its own during the chat. Choose “Only what I pick” to prevent that.")
                .font(.callout)
                .foregroundStyle(.secondary)
            ScrollView {
                Text(text.isEmpty ? "Nothing new. Items already sent in this chat aren't sent again unless they change." : text + "(your message)")
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.canvas))
        }
        .padding(20)
        .frame(minWidth: 620, minHeight: 480)
    }
}
