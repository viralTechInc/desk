import Foundation

/// What chat may do with mail: look. Nothing here marks a message read or changes Gmail.
extension MailStore: MailReading {
    var hasMail: Bool { hasAccounts }

    func unreadMail() -> [MailItem] { messages.map(Self.item) }

    func searchMail(_ text: String) -> [MailItem] {
        search(text).filter { !$0.labels.contains(GmailLabelID.spam) && !$0.labels.contains(GmailLabelID.trash) }.map(Self.item)
    }

    func mail(id: String) -> MailItem? {
        MailItem.parse(id).flatMap { message(MessageKey(account: $0.account, id: $0.messageID)) }.map(Self.item)
    }

    func mailText(id: String) async throws -> (text: String, attachments: [String]) {
        guard let parsed = MailItem.parse(id) else { throw GmailError.notFound }
        let body = try await body(for: MessageKey(account: parsed.account, id: parsed.messageID))
        let plain = body.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (plain.isEmpty ? HTMLSanitizer.plainText(body.html ?? "") : plain, body.attachments.map(\.filename))
    }

    private static func item(_ m: MailMessage) -> MailItem {
        MailItem(account: m.account, messageID: m.key.id, from: m.from.name.map { "\($0) <\(m.from.address)>" } ?? m.from.address,
                 to: m.to, subject: m.displaySubject, snippet: m.snippet, date: m.date, isUnread: m.isUnread)
    }
}

extension HTMLSanitizer {
    /// The words of an HTML message for a model to read, without the parts a sender hid from
    /// view (a common place to put text meant for machines).
    static func plainText(_ html: String) -> String {
        let hidden = #"<(\w+)[^>]*(display\s*:\s*none|visibility\s*:\s*hidden|font-size\s*:\s*0(px)?\s*[;"'])[^>]*>[\s\S]*?</\1>"#
        let shown = sanitize(html).replacingOccurrences(of: hidden, with: "", options: [.regularExpression, .caseInsensitive])
        return MIMEParser.plainText(fromHTML: shown)
    }
}
