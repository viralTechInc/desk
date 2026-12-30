import SwiftUI
import WebKit

/// The right-hand pane of the inbox: the open message, read-only.
struct MessageReader: View {
    @Environment(AppState.self) private var appState
    @Environment(MailStore.self) private var mail

    var body: some View {
        let _ = mail.revision
        if let key = appState.selectedMessageKey, let message = mail.message(key) {
            MessageDetail(message: message)
                .id(key)
        } else {
            VStack(spacing: 8) {
                Text(mail.messages.isEmpty ? "All caught up" : "Choose a message")
                    .font(Theme.bodyMedium)
                    .foregroundStyle(Theme.ink)
                Text(mail.messages.isEmpty
                     ? "New mail shows up here within a minute while Desk is open."
                     : "Opening a message marks it read\(mail.accounts.allSatisfy(\.canModify) ? "" : " when the account allows it") and it leaves the list once you move on.")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.inkMuted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 340)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(Theme.padding)
            .accessibilityIdentifier("reader.empty")
        }
    }
}

struct MessageDetail: View {
    @Environment(MailStore.self) private var mail
    @Environment(PlannerStore.self) private var store
    @Environment(AppState.self) private var appState
    let message: MailMessage

    @State private var body_: MailBody?
    @State private var loadError: String?
    @State private var allowRemoteImages = false

    var body: some View {
        let _ = mail.revision
        let account = mail.account(for: message.key)
        let filed = mail.projects(for: message.key)
        VStack(alignment: .leading, spacing: 0) {
            Text(message.displaySubject)
                .font(.system(size: 22, weight: .regular, design: .serif))
                .foregroundStyle(Theme.ink)
                .textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("reader.subject")

            HStack(spacing: 8) {
                Text(message.from.display)
                    .font(Theme.bodyMedium)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                if message.from.name != nil {
                    Text(message.from.address)
                        .font(Theme.caption)
                        .foregroundStyle(Theme.inkMuted)
                        .lineLimit(1)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 8)
                Text(message.date.formatted(date: .abbreviated, time: .shortened))
                    .font(Theme.caption)
                    .foregroundStyle(Theme.inkMuted)
            }
            .padding(.top, 10)

            HStack(spacing: 8) {
                AccountChip(account: account)
                if !message.to.isEmpty {
                    Text("to \(message.to)")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.inkFaint)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(.top, 6)

            HStack(spacing: 6) {
                Button("Reply in Gmail") { mail.openInGmail(message) }
                    .buttonStyle(QuietButtonStyle(prominent: true))
                    .accessibilityIdentifier("reader.reply")
                Menu {
                    FileIntoMenuItems(message: message, filedInto: Set(filed))
                } label: {
                    Label("File into Project", systemImage: "folder")
                }
                .menuStyle(.button)
                .buttonStyle(QuietButtonStyle())
                .fixedSize()
                .accessibilityIdentifier("reader.file")
                Button {
                    var task = TaskItem(text: message.displaySubject)
                    task.mail = TaskMailLink(account: message.account, id: message.key.id, subject: message.displaySubject)
                    store.addTask(task, to: .day(appState.today))
                    appState.showTask(task.id, in: .day(appState.today))
                } label: { Label("Make a To-do", systemImage: "checklist") }
                    .buttonStyle(QuietButtonStyle())
                    .help("Add this email to today's to-dos and open it")
                    .accessibilityIdentifier("reader.todo")
                if account?.canModify == true {
                    Button(message.isUnread ? "Mark as Read" : "Mark as Unread") {
                        Task { await mail.setRead(message.isUnread, message.key) }
                    }
                    .buttonStyle(QuietButtonStyle())
                }
                Spacer()
                Button { mail.openInGmail(message) } label: { Image(systemName: "arrow.up.right.square") }
                    .buttonStyle(IconButtonStyle())
                    .help("Open in Gmail")
                    .accessibilityLabel("Open in Gmail")
            }
            .padding(.top, 14)

            if !filed.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "folder")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.inkFaint)
                    ForEach(filed, id: \.self) { id in
                        if let project = store.projectRecord(id) {
                            Button {
                                appState.showProjects(selecting: id)
                            } label: {
                                Text(project.displayTitle)
                                    .font(Theme.caption)
                                    .foregroundStyle(Theme.inkMuted)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Theme.hairline.opacity(0.6)))
                            }
                            .buttonStyle(.plain)
                            .help("Open the project")
                        }
                    }
                }
                .padding(.top, 10)
                .accessibilityIdentifier("reader.filed")
            }

            Hairline()
                .padding(.top, 14)
                .padding(.bottom, 12)

            Group {
                if let body = body_ {
                    MessageBodyView(content: body, allowRemoteImages: $allowRemoteImages)
                } else if let loadError {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Couldn't load this message")
                            .font(Theme.bodyMedium)
                            .foregroundStyle(Theme.ink)
                        Text(loadError)
                            .font(Theme.caption)
                            .foregroundStyle(Theme.danger)
                        if !message.snippet.isEmpty {
                            Text(message.snippet)
                                .font(Theme.body)
                                .foregroundStyle(Theme.inkMuted)
                                .padding(.top, 8)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    Text(message.snippet)
                        .font(Theme.body)
                        .foregroundStyle(Theme.inkFaint)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .accessibilityLabel("Loading message")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(Theme.padding)
        .task(id: message.key) {
            async let open: Void = mail.didOpen(message.key)
            do {
                body_ = try await mail.body(for: message.key)
            } catch {
                loadError = MailStore.describe(error)
            }
            await open
        }
    }
}

/// The items of the "File into" menu, without the enclosing `Menu` (the reader's button is one).
struct FileIntoMenuItems: View {
    @Environment(MailStore.self) private var mail
    @Environment(PlannerStore.self) private var store
    let message: MailMessage
    let filedInto: Set<UUID>

    var body: some View {
        let _ = store.revision
        let loose = store.projectRecords(in: nil)
        let folders = store.folderRecords()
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

/// Body: HTML in a locked-down web view (no scripts, no network unless images are allowed),
/// plain text rendered through the same page styles, attachments listed by name.
struct MessageBodyView: View {
    let content: MailBody
    @Binding var allowRemoteImages: Bool

    private var hasRemoteImages: Bool {
        guard let html = content.html else { return false }
        return html.range(of: #"<img[^>]+src\s*=\s*["']?\s*https?:"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if hasRemoteImages && !allowRemoteImages {
                HStack(spacing: 8) {
                    Image(systemName: "photo")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.inkFaint)
                    Text("Images from the sender are hidden.")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.inkMuted)
                    Button("Show Images") { allowRemoteImages = true }
                        .buttonStyle(QuietButtonStyle())
                    Spacer()
                }
                .padding(.bottom, 8)
            }
            HTMLMessageView(document: document)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .accessibilityIdentifier("reader.body")
            if !content.attachments.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "paperclip")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.inkFaint)
                    ForEach(Array(content.attachments.enumerated()), id: \.offset) { _, attachment in
                        Text("\(attachment.filename) · \(ByteCountFormatter.string(fromByteCount: Int64(attachment.size), countStyle: .file))")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.inkMuted)
                            .lineLimit(1)
                    }
                    Spacer()
                    Text("Attachments open in Gmail")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.inkFaint)
                }
                .padding(.top, 10)
            }
        }
    }

    private var document: String {
        if let html = content.html, !html.isEmpty {
            return HTMLSanitizer.document(body: HTMLSanitizer.sanitize(html), allowRemoteImages: allowRemoteImages)
        }
        return HTMLSanitizer.document(body: HTMLSanitizer.fragment(fromPlainText: content.text ?? ""), allowRemoteImages: false, plainText: true)
    }
}

/// WKWebView with JavaScript off and a non-persistent data store. Links open in the default
/// browser; nothing else may navigate.
struct HTMLMessageView: NSViewRepresentable {
    let document: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.isFraudulentWebsiteWarningEnabled = true
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = false
        view.allowsMagnification = true
        view.setAccessibilityLabel("Message body")
        context.coordinator.load(document, into: view)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.load(document, into: view)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        private var loaded: String?

        func load(_ document: String, into view: WKWebView) {
            guard loaded != document else { return }
            loaded = document
            view.loadHTMLString(document, baseURL: nil)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url {
                if ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") { NSWorkspace.shared.open(url) }
                decisionHandler(.cancel)
                return
            }
            // The document itself (about:blank); anything else is a redirect we don't follow.
            decisionHandler(navigationAction.request.url?.scheme == "about" ? .allow : .cancel)
        }
    }
}
