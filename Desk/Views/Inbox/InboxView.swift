import SwiftUI

/// Inbox: every connected account's unread mail in one list on the left, the open message on
/// the right. Reading a message (with modify access) marks it read in Gmail, so it leaves the
/// list; replying happens in Gmail; filing keeps it on a project page.
struct InboxView: View {
    @Environment(AppState.self) private var appState
    @Environment(MailStore.self) private var mail

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(showsNavigation: false) { InboxHeading() }

            Group {
                if !mail.isConfigured || !mail.hasAccounts {
                    InboxSetupState()
                } else {
                    HStack(spacing: 0) {
                        MessageList()
                            .frame(width: Theme.inboxListWidth)
                        Hairline(vertical: true)
                        MessageReader()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .background(Theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
            .padding(.horizontal, Theme.margin)
            .padding(.bottom, Theme.pageBottom)
        }
        .onAppear { if mail.hasAccounts { mail.syncAllSoon() } }
        .onChange(of: mail.revision) {
            // The open message vanished from the mailbox (deleted, or its account disconnected).
            if let key = appState.selectedMessageKey, mail.message(key) == nil { appState.selectedMessageKey = nil }
        }
    }
}

struct InboxHeading: View {
    @Environment(MailStore.self) private var mail

    var body: some View {
        let count = mail.messages.count
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text("Inbox")
                .font(Theme.weekHeading)
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("inboxHeading")
            if mail.hasAccounts {
                Text(subtitle(count: count))
                    .font(Theme.caption)
                    .foregroundStyle(Theme.inkMuted)
                    .accessibilityIdentifier("inbox.subtitle")
                Button { mail.syncAllSoon() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(IconButtonStyle())
                    .disabled(mail.isSyncing)
                    .help("Check for new mail (⌥⌘R)")
                    .accessibilityLabel("Check for new mail")
            }
        }
    }

    private func subtitle(count: Int) -> String {
        if mail.isSyncing { return "Checking…" }
        let accounts = mail.accounts.count
        var parts = [count == 0 ? "Nothing unread" : "\(count) unread"]
        parts.append("\(accounts) account\(accounts == 1 ? "" : "s")")
        if let at = mail.lastSync { parts.append("checked \(at.formatted(date: .omitted, time: .shortened))") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - List

/// The unread list, newest first across accounts. The open message stays listed until you move
/// on, even once reading it marked it read.
struct MessageList: View {
    @Environment(AppState.self) private var appState
    @Environment(MailStore.self) private var mail
    @Environment(PlannerStore.self) private var store
    @State private var search = ""

    var body: some View {
        let _ = mail.revision
        let rows = listedMessages
        VStack(spacing: 0) {
            SearchField(text: $search)
                .padding(.horizontal, 14)
                .padding(.top, 14)
                .padding(.bottom, 8)

            if rows.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: search.isEmpty ? "tray" : "magnifyingglass")
                        .font(.system(size: 22, weight: .light))
                        .foregroundStyle(Theme.inkFaint)
                    Text(search.isEmpty ? "Nothing unread" : "No messages match")
                        .font(Theme.bodyMedium)
                        .foregroundStyle(Theme.inkMuted)
                    if search.isEmpty, let at = mail.lastSync {
                        Text("Checked \(at.formatted(date: .omitted, time: .shortened))")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.inkFaint)
                    }
                    if let error = firstError {
                        Text(error)
                            .font(Theme.caption)
                            .foregroundStyle(Theme.danger)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 20)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.bottom, 40)
                .accessibilityIdentifier("inbox.empty")
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        LazyVStack(spacing: 1) {
                            ForEach(rows) { message in
                                MessageRow(
                                    message: message,
                                    account: mail.account(for: message.key),
                                    selected: appState.selectedMessageKey == message.key,
                                    filed: !mail.projects(for: message.key).isEmpty,
                                    onSelect: { appState.selectedMessageKey = message.key })
                                .id(message.key)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.bottom, 12)
                    }
                    .onChange(of: appState.inboxStep.token) {
                        step(appState.inboxStep.delta, in: rows)
                        if let key = appState.selectedMessageKey { proxy.scrollTo(key) }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("inbox.list")
    }

    /// Search results when searching; otherwise the unread list plus the open message pinned
    /// in place when it has just left it.
    private var listedMessages: [MailMessage] {
        let query = search.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty { return mail.search(query) }
        var rows = mail.messages
        if let key = appState.selectedMessageKey, !rows.contains(where: { $0.key == key }), let pinned = mail.message(key) {
            let index = rows.firstIndex { $0.date < pinned.date } ?? rows.endIndex
            rows.insert(pinned, at: index)
        }
        return rows
    }

    private var firstError: String? {
        mail.accounts.compactMap { mail.statuses[$0.id]?.error }.first
    }

    /// J / K move the selection.
    private func step(_ delta: Int, in rows: [MailMessage]) {
        guard !rows.isEmpty else { return }
        guard let key = appState.selectedMessageKey, let i = rows.firstIndex(where: { $0.key == key }) else {
            appState.selectedMessageKey = (delta >= 0 ? rows.first : rows.last)?.key
            return
        }
        let next = min(max(i + delta, 0), rows.count - 1)
        appState.selectedMessageKey = rows[next].key
    }
}

private struct SearchField: View {
    @Binding var text: String
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.inkFaint)
            TextField("", text: $text, prompt: Text("Search mail").foregroundStyle(Theme.inkFaint))
                .textFieldStyle(.plain)
                .font(Theme.caption)
                .foregroundStyle(Theme.ink)
                .accessibilityLabel("Search mail")
                .accessibilityIdentifier("inbox.search")
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 11)) }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.inkFaint)
                    .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.canvas))
        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}

struct MessageRow: View {
    @Environment(AppState.self) private var appState
    @Environment(MailStore.self) private var mail
    @Environment(PlannerStore.self) private var store
    let message: MailMessage
    let account: MailAccount?
    let selected: Bool
    let filed: Bool
    let onSelect: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: onSelect) {
            HStack(alignment: .top, spacing: 10) {
                AccountDot(account: account)
                    .padding(.top, 6)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(message.from.display)
                            .font(message.isUnread ? Theme.bodyMedium : Theme.body)
                            .foregroundStyle(message.isUnread ? Theme.ink : Theme.inkMuted)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(MailDates.listLabel(message.date, now: Date()))
                            .font(Theme.caption)
                            .monospacedDigit()
                            .foregroundStyle(Theme.inkFaint)
                    }
                    HStack(spacing: 6) {
                        Text(message.displaySubject)
                            .font(Theme.body)
                            .foregroundStyle(message.isUnread ? Theme.ink : Theme.inkMuted)
                            .lineLimit(1)
                        if filed {
                            Image(systemName: "folder")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Theme.inkFaint)
                                .help("Filed into a project")
                        }
                    }
                    if !message.snippet.isEmpty {
                        Text(message.snippet)
                            .font(Theme.caption)
                            .foregroundStyle(Theme.inkMuted)
                            .lineLimit(2)
                    }
                }
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 10)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(selected ? Theme.selection : (hovering ? Theme.hairline.opacity(0.5) : .clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .contextMenu { MessageActionsMenu(message: message) }
        .help(account.map { "\($0.email)" } ?? "")
        .accessibilityLabel("\(message.from.display), \(message.displaySubject)")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier("message.\(message.key.id)")
    }
}

/// Context-menu / reader actions shared by rows and the reader.
struct MessageActionsMenu: View {
    @Environment(AppState.self) private var appState
    @Environment(MailStore.self) private var mail
    @Environment(PlannerStore.self) private var store
    let message: MailMessage

    var body: some View {
        let account = mail.account(for: message.key)
        let filedInto = Set(mail.projects(for: message.key))
        Button("Reply in Gmail") { mail.openInGmail(message) }
        Button("Open in Gmail") { mail.openInGmail(message) }
        Divider()
        FileIntoMenu(message: message, filedInto: filedInto)
        if account?.canModify == true {
            Divider()
            Button(message.isUnread ? "Mark as Read" : "Mark as Unread") {
                Task { await mail.setRead(message.isUnread, message.key) }
            }
        }
    }
}

/// "File into" submenu: every project, grouped by folder; already-filed ones are ticked and
/// filing again removes the link.
struct FileIntoMenu: View {
    @Environment(MailStore.self) private var mail
    @Environment(PlannerStore.self) private var store
    @Environment(AppActions.self) private var actions
    let message: MailMessage
    let filedInto: Set<UUID>

    var body: some View {
        let _ = store.revision
        let loose = store.projectRecords(in: nil)
        let folders = store.folderRecords()
        Menu("File into Project") {
            ForEach(loose) { project in item(project) }
            ForEach(folders) { folder in
                let inside = store.projectRecords(in: folder.id)
                if !inside.isEmpty {
                    Section(folder.name) { ForEach(inside) { project in item(project) } }
                }
            }
            if store.projectCount == 0 {
                Text("No projects yet")
            }
            Divider()
            Button("New Project with This Message…") {
                guard let project = store.createProject(title: message.displaySubject) else { return }
                Task { await mail.file(message.key, into: project.id, titled: project.displayTitle) }
            }
        }
    }

    private func item(_ project: ProjectRecord) -> some View {
        let on = filedInto.contains(project.id)
        return Button {
            Task {
                if on { await mail.unfile(message.key, from: project.id, titled: project.displayTitle) }
                else { await mail.file(message.key, into: project.id, titled: project.displayTitle) }
            }
        } label: {
            if on { Label(project.displayTitle, systemImage: "checkmark") } else { Text(project.displayTitle) }
        }
    }
}

/// Small coloured disc identifying the account; the full address is in the row's help.
struct AccountDot: View {
    let account: MailAccount?
    var size: CGFloat = 8
    var body: some View {
        Circle()
            .fill(Theme.accountColor(account?.colorIndex ?? 0))
            .frame(width: size, height: size)
            .accessibilityLabel(account?.email ?? "")
    }
}

/// Address with its colour, for the reader byline and Settings.
struct AccountChip: View {
    let account: MailAccount?
    var body: some View {
        HStack(spacing: 5) {
            AccountDot(account: account, size: 7)
            Text(account?.email ?? "")
                .font(Theme.caption)
                .foregroundStyle(Theme.inkMuted)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(Capsule().fill(Theme.hairline.opacity(0.6)))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Empty / setup

struct InboxSetupState: View {
    @Environment(AppState.self) private var appState
    @Environment(MailStore.self) private var mail

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "tray.and.arrow.down")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(Theme.inkFaint)
            Text(mail.isConfigured ? "Connect a Google account" : "Your mail, one list")
                .font(Theme.bodyMedium)
                .foregroundStyle(Theme.ink)
            Text("Desk lists the unread messages from every Gmail account you connect, newest first. Open one to read it here and it leaves the list; reply in Gmail; file it into a project to keep it with your notes.")
                .font(Theme.caption)
                .foregroundStyle(Theme.inkMuted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 400)
            if !mail.isConfigured {
                Text("One-time setup: a Google Cloud OAuth client of type “Desktop app” with the Gmail API enabled. Settings → Accounts walks you through it.")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.inkFaint)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 400)
            }
            Button(mail.isConfigured ? "Open Accounts…" : "Set Up Accounts…") { appState.openSettings(tab: "accounts") }
                .buttonStyle(QuietButtonStyle(prominent: true))
                .padding(.top, 4)
                .accessibilityIdentifier("inbox.setup")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(Theme.padding)
    }
}

enum MailDates {
    /// "10:42" today, "Nov 3" this year, "Nov 3, 2025" otherwise.
    static func listLabel(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) { return date.formatted(.dateTime.month(.abbreviated).day()) }
        return date.formatted(.dateTime.year().month(.abbreviated).day())
    }
}
