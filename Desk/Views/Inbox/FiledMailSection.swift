import SwiftUI

/// "Mail" on a project page: the messages filed into it, newest filing first. Shown only when
/// there is something to show, so projects without mail look as they always did.
struct FiledMailSection: View {
    @Environment(MailStore.self) private var mail
    @Environment(AppState.self) private var appState
    let projectID: UUID
    let projectTitle: String
    /// How many rows before the rest collapses into "and n more".
    var limit = 5

    var body: some View {
        let _ = mail.revision
        let messages = mail.filedMessages(in: projectID)
        if !messages.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    SectionLabel(text: "Mail")
                    Text("\(messages.count)")
                        .font(Theme.caption)
                        .monospacedDigit()
                        .foregroundStyle(Theme.inkFaint)
                }
                .padding(.bottom, 4)
                ForEach(messages.prefix(limit)) { message in
                    FiledMailRow(message: message, projectID: projectID, projectTitle: projectTitle)
                }
                if messages.count > limit {
                    Button("and \(messages.count - limit) more in the Inbox") {
                        appState.showInbox(selecting: messages[limit].key)
                    }
                    .buttonStyle(.plain)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.inkMuted)
                    .padding(.top, 6)
                    .padding(.leading, 18)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("project.mail")
        }
    }
}

private struct FiledMailRow: View {
    @Environment(MailStore.self) private var mail
    @Environment(AppState.self) private var appState
    let message: MailMessage
    let projectID: UUID
    let projectTitle: String
    @State private var hovering = false

    var body: some View {
        Button {
            appState.showInbox(selecting: message.key)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                AccountDot(account: mail.account(for: message.key))
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 3 }
                Text(message.from.display)
                    .font(Theme.bodyMedium)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .frame(maxWidth: 180, alignment: .leading)
                Text(message.displaySubject)
                    .font(Theme.body)
                    .foregroundStyle(Theme.inkMuted)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(MailDates.listLabel(message.date, now: Date()))
                    .font(Theme.caption)
                    .monospacedDigit()
                    .foregroundStyle(Theme.inkFaint)
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 8)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(hovering ? Theme.hairline.opacity(0.5) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Open in Gmail") { mail.openInGmail(message) }
            Divider()
            Button("Remove from This Project") {
                Task { await mail.unfile(message.key, from: projectID, titled: projectTitle) }
            }
        }
        .help("Open in the Inbox · right-click for more")
        .accessibilityLabel("\(message.from.display), \(message.displaySubject)")
        .accessibilityIdentifier("project.mail.\(message.key.id)")
    }
}
