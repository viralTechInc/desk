import SwiftUI

/// Settings → Accounts: the Google OAuth client the owner created, the access level to ask
/// for, and the connected Gmail accounts with their sync state.
struct AccountsSettingsView: View {
    @Environment(MailStore.self) private var mail
    @State private var showClientHelp = false

    var body: some View {
        @Bindable var mail = mail
        Form {
            Section {
                TextField("Client ID", text: $mail.clientID, prompt: Text("…apps.googleusercontent.com"))
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("accounts.clientID")
                SecureField("Client secret", text: $mail.clientSecret, prompt: Text("GOCSPX-…"))
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("accounts.clientSecret")
                DisclosureGroup("How to create one", isExpanded: $showClientHelp) {
                    VStack(alignment: .leading, spacing: 6) {
                        helpLine("1.", "In Google Cloud Console make a project and enable the **Gmail API** (APIs & Services → Library).")
                        helpLine("2.", "OAuth consent screen: user type **External**, app name “Desk”. Keep it in **Testing** and add every address you will connect as a **Test user** — Gmail scopes are restricted, and Testing mode is what lets them work without Google's app review.")
                        helpLine("3.", "Credentials → Create credentials → **OAuth client ID** → application type **Desktop app**. Paste its ID and secret above. They stay on this Mac (the secret in the Keychain).")
                        helpLine("4.", "Google Workspace accounts: if Google answers “admin_policy_enforced”, the admin has to mark this client ID as Trusted under Security → API controls → Manage third-party app access.")
                        Button("Open Google Cloud Console") {
                            NSWorkspace.shared.open(URL(string: "https://console.cloud.google.com/apis/credentials")!)
                        }
                        .padding(.top, 2)
                    }
                    .padding(.vertical, 4)
                }
                .font(.system(size: 12))
            } header: {
                Text("Google OAuth client")
            } footer: {
                Text("Desk talks to Google only, as the app you register here. Google shows that name on the sign-in page.")
            }

            Section("Access") {
                Toggle("Let Desk mark messages read and add labels", isOn: $mail.requestModifyScope)
                    .accessibilityIdentifier("accounts.modify")
                Text(mail.requestModifyScope
                     ? "Opening a message in Desk marks it read in Gmail, so it leaves the list; filing adds a “Desk/<project>” label. (Scope gmail.modify. Desk never sends, deletes or moves mail.)"
                     : "Read-only (scope gmail.readonly): Desk only reads. A message leaves the list once it is read in Gmail or on your phone.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if mail.accounts.contains(where: { $0.canModify != mail.requestModifyScope }) {
                    Text("Applies to accounts connected from now on. Reconnect an account to change its access.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }

            Section {
                if mail.accounts.isEmpty {
                    Text("No accounts yet. Connecting opens Google's sign-in in your browser; nothing is typed into Desk.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(mail.accounts) { account in
                    AccountRow(account: account, status: mail.statuses[account.id] ?? MailAccountStatus())
                }
                HStack {
                    Button(mail.isConnecting ? "Waiting for Google…" : "Connect Google Account…") {
                        Task { await mail.connectAccount() }
                    }
                    .disabled(!mail.isConfigured || mail.isConnecting)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("accounts.connect")
                    if mail.isConnecting { ProgressView().controlSize(.small) }
                    Spacer()
                    if !mail.accounts.isEmpty {
                        Button("Check Now") { mail.syncAllSoon() }.disabled(mail.isSyncing)
                    }
                }
                if !mail.isConfigured {
                    Text("Paste the client ID first.").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if let error = mail.connectError {
                    Label {
                        Text(error).font(.system(size: 11)).foregroundStyle(Theme.danger)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.danger)
                    }
                    .accessibilityIdentifier("accounts.error")
                    if let fix = mail.connectFailure?.fixURL {
                        HStack {
                            Button(fix.title) { NSWorkspace.shared.open(fix.url) }
                                .accessibilityIdentifier("accounts.fix")
                            Button("Try Again") { Task { await mail.connectAccount() } }
                                .disabled(mail.isConnecting)
                        }
                    }
                }
            } header: {
                Text("Accounts")
            } footer: {
                Text("Desk keeps the unread messages (and the ones you open or file) in Mail.sqlite beside your planner, and each account's sign-in in the Keychain. Disconnecting removes both and tells Google to forget the grant.")
            }
        }
        .formStyle(.grouped)
    }

    private func helpLine(_ number: String, _ markdown: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(number).foregroundStyle(.secondary).frame(width: 16, alignment: .trailing)
            Text(.init(markdown)).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct AccountRow: View {
    @Environment(MailStore.self) private var mail
    let account: MailAccount
    let status: MailAccountStatus
    @State private var confirmDisconnect = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AccountDot(account: account, size: 9)
                .padding(.top, 5)
            VStack(alignment: .leading, spacing: 3) {
                Text(account.email).font(.system(size: 13, weight: .medium))
                Text(detail)
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                if let error = status.error {
                    Text(error).font(.system(size: 11)).foregroundStyle(Theme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            Spacer()
            if needsReconnect || (mail.requestModifyScope && !account.canModify) {
                Button(needsReconnect ? "Reconnect" : "Upgrade Access") {
                    Task { await mail.connectAccount(loginHint: account.email) }
                }
                .disabled(mail.isConnecting)
                .help(needsReconnect ? "Sign in to this account again" : "Reconnect with permission to mark read and label")
            }
            Button("Disconnect", role: .destructive) { confirmDisconnect = true }
                .confirmationDialog("Disconnect \(account.email)?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
                    Button("Disconnect", role: .destructive) { Task { await mail.disconnect(account) } }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Desk forgets its copy of this account's messages and its filings into projects. Nothing changes in Gmail.")
                }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("accounts.row.\(account.email)")
    }

    private var needsReconnect: Bool {
        guard let error = status.error else { return false }
        return error == GmailError.unauthorized.errorDescription || error == GmailError.noTokens.errorDescription
    }

    private var detail: String {
        var parts = [account.canModify ? "Read & modify" : "Read-only"]
        if status.isSyncing { parts.append("checking…") }
        else if let at = status.lastSync { parts.append("\(status.unreadCount) unread · checked \(at.formatted(date: .omitted, time: .shortened))") }
        else { parts.append("not checked yet") }
        return parts.joined(separator: " · ")
    }
}
