import Foundation

#if DEBUG
/// An in-memory Gmail: mailboxes with labels and a history log, behaving like the API Desk
/// uses (listing by query, metadata vs. full, history with expiry, modify, labels). Unit tests
/// script it; `DESK_FAKE_MAIL=1` runs the app against it for screenshots.
actor FakeGmailService: GmailService {
    struct Mailbox {
        var messages: [String: GmailMessageResource] = [:]
        var history: [GmailHistoryRecord] = []
        /// Current history ID; every change bumps it.
        var historyID = 1000
        /// History before this ID is gone (`historyExpired`).
        var historyFloor = 0
        var labels: [GmailLabel] = [
            GmailLabel(id: "INBOX", name: "INBOX", type: "system"), GmailLabel(id: "UNREAD", name: "UNREAD", type: "system"),
            GmailLabel(id: "SPAM", name: "SPAM", type: "system"), GmailLabel(id: "TRASH", name: "TRASH", type: "system"),
        ]
        var nextMessage = 1
        var nextLabel = 1

        /// Adds a message (unread, in the inbox by default) and returns its ID.
        mutating func add(from: String, to: String, subject: String, text: String, html: String?, date: Date,
                          labels: [String], attachment: String?) -> String {
            let id = String(format: "%06x", nextMessage)
            nextMessage += 1
            var parts = [GmailPart(partId: "0", mimeType: "text/plain", filename: "",
                                   headers: [GmailHeader(name: "Content-Type", value: "text/plain; charset=\"UTF-8\"")],
                                   body: GmailBodyData(size: text.utf8.count, data: Data(text.utf8).base64URLEncoded()), parts: nil)]
            if let html {
                parts.append(GmailPart(partId: "1", mimeType: "text/html", filename: "",
                                       headers: [GmailHeader(name: "Content-Type", value: "text/html; charset=\"UTF-8\"")],
                                       body: GmailBodyData(size: html.utf8.count, data: Data(html.utf8).base64URLEncoded()), parts: nil))
            }
            if let attachment {
                parts.append(GmailPart(partId: "2", mimeType: "application/pdf", filename: attachment, headers: [],
                                       body: GmailBodyData(attachmentId: "att-\(id)", size: 48_211, data: nil), parts: nil))
            }
            let payload = GmailPart(partId: "", mimeType: attachment == nil ? "multipart/alternative" : "multipart/mixed", filename: "",
                                    headers: [GmailHeader(name: "From", value: from), GmailHeader(name: "To", value: to),
                                              GmailHeader(name: "Subject", value: subject),
                                              GmailHeader(name: "Date", value: date.formatted(.iso8601))],
                                    body: GmailBodyData(size: 0), parts: parts)
            historyID += 1
            let resource = GmailMessageResource(id: id, threadId: "t\(id)", labelIds: labels, snippet: String(text.prefix(120)),
                                                historyId: String(historyID), internalDate: String(Int64(date.timeIntervalSince1970 * 1000)),
                                                payload: payload, sizeEstimate: text.utf8.count)
            messages[id] = resource
            history.append(GmailHistoryRecord(id: String(historyID), messages: [GmailMessageRef(id: id, threadId: resource.threadId)],
                                              messagesAdded: [GmailHistoryMessage(message: Mailbox.stub(resource))]))
            return id
        }

        mutating func change(id: String, add: [String], remove: [String]) {
            guard var m = messages[id] else { return }
            var labels = Set(m.labelIds ?? [])
            let adding = Set(add).subtracting(labels)
            let removing = Set(remove).intersection(labels)
            labels.formUnion(adding)
            labels.subtract(removing)
            m.labelIds = labels.sorted()
            historyID += 1
            m.historyId = String(historyID)
            messages[id] = m
            history.append(GmailHistoryRecord(
                id: String(historyID), messages: [GmailMessageRef(id: id, threadId: m.threadId)],
                labelsAdded: adding.isEmpty ? nil : [GmailHistoryLabelChange(message: Mailbox.stub(m), labelIds: adding.sorted())],
                labelsRemoved: removing.isEmpty ? nil : [GmailHistoryLabelChange(message: Mailbox.stub(m), labelIds: removing.sorted())]))
        }

        /// History entries carry only id, thread and labels, like the real API.
        static func stub(_ m: GmailMessageResource) -> GmailMessageResource {
            GmailMessageResource(id: m.id, threadId: m.threadId, labelIds: m.labelIds)
        }
    }

    struct ModifyCall: Hashable, Sendable {
        var account: String
        var id: String
        var add: [String]
        var remove: [String]
    }

    private(set) var mailboxes: [String: Mailbox] = [:]
    private(set) var modifyCalls: [ModifyCall] = []
    private(set) var metadataFetches = 0
    private(set) var fullFetches = 0
    private(set) var listCalls = 0
    private(set) var historyCalls = 0
    /// Thrown by the next API call, once.
    private var pendingFailure: GmailError?

    init(mailboxes: [String: Mailbox] = [:]) { self.mailboxes = mailboxes }

    // MARK: Scripting

    func addAccount(_ account: String) {
        if mailboxes[account] == nil { mailboxes[account] = Mailbox() }
    }

    /// Adds a message (unread, in the inbox by default) and returns its ID.
    @discardableResult
    func addMessage(account: String, from: String, to: String? = nil, subject: String, text: String, html: String? = nil,
                    date: Date, labels: [String] = [GmailLabelID.unread, GmailLabelID.inbox], attachment: String? = nil) -> String {
        addAccount(account)
        return mailboxes[account]!.add(from: from, to: to ?? account, subject: subject, text: text, html: html, date: date,
                                       labels: labels, attachment: attachment)
    }

    /// As if the user read it in Gmail (or on their phone).
    func markRead(account: String, id: String) { change(account: account, id: id, add: [], remove: [GmailLabelID.unread]) }
    func markUnread(account: String, id: String) { change(account: account, id: id, add: [GmailLabelID.unread], remove: []) }
    func archive(account: String, id: String) { change(account: account, id: id, add: [], remove: [GmailLabelID.inbox]) }

    func deleteMessage(account: String, id: String) {
        guard var box = mailboxes[account], let m = box.messages.removeValue(forKey: id) else { return }
        box.historyID += 1
        box.history.append(GmailHistoryRecord(id: String(box.historyID), messages: [GmailMessageRef(id: id, threadId: m.threadId)],
                                              messagesDeleted: [GmailHistoryMessage(message: stub(m))]))
        mailboxes[account] = box
    }

    /// Makes every history ID so far unavailable, as Gmail does after about a week.
    func expireHistory(account: String) {
        guard var box = mailboxes[account] else { return }
        // The current ID stays valid as a start point (Gmail accepts it); older ones are gone.
        box.historyFloor = box.historyID
        box.history.removeAll()
        mailboxes[account] = box
    }

    func failNext(_ error: GmailError) { pendingFailure = error }

    func labels(account: String, id: String) -> Set<String> { Set(mailboxes[account]?.messages[id]?.labelIds ?? []) }
    func labelNames(account: String) -> [String] { mailboxes[account]?.labels.map(\.name) ?? [] }
    func historyID(account: String) -> String { String(mailboxes[account]?.historyID ?? 0) }

    private func change(account: String, id: String, add: [String], remove: [String]) {
        mailboxes[account]?.change(id: id, add: add, remove: remove)
    }

    private func stub(_ m: GmailMessageResource) -> GmailMessageResource { Mailbox.stub(m) }

    private func takeFailure() throws {
        if let f = pendingFailure { pendingFailure = nil; throw f }
    }

    private func box(_ account: String) throws -> Mailbox {
        guard let box = mailboxes[account] else { throw GmailError.unauthorized }
        return box
    }

    // MARK: GmailService

    func profile(account: String) async throws -> GmailProfile {
        try takeFailure()
        let box = try box(account)
        return GmailProfile(emailAddress: account, messagesTotal: box.messages.count, threadsTotal: box.messages.count, historyId: String(box.historyID))
    }

    func listMessageIDs(account: String, query: String, pageToken: String?) async throws -> GmailIDPage {
        try takeFailure()
        listCalls += 1
        let box = try box(account)
        var required: Set<String> = []
        for term in query.split(separator: " ") {
            switch term {
            case "is:unread": required.insert(GmailLabelID.unread)
            case "in:inbox": required.insert(GmailLabelID.inbox)
            default: break
            }
        }
        let all = box.messages.values
            .filter { m in
                let labels = Set(m.labelIds ?? [])
                return required.isSubset(of: labels) && !labels.contains(GmailLabelID.spam) && !labels.contains(GmailLabelID.trash)
            }
            .sorted { (Int64($0.internalDate ?? "0") ?? 0) > (Int64($1.internalDate ?? "0") ?? 0) }
        let offset = pageToken.flatMap(Int.init) ?? 0
        let page = Array(all.dropFirst(offset).prefix(100))
        let next = offset + page.count < all.count ? String(offset + page.count) : nil
        return GmailIDPage(messages: page.map { GmailMessageRef(id: $0.id, threadId: $0.threadId) }, nextPageToken: next, resultSizeEstimate: all.count)
    }

    func message(account: String, id: String, format: GmailMessageFormat) async throws -> GmailMessageResource {
        try takeFailure()
        let box = try box(account)
        guard let m = box.messages[id] else { throw GmailError.notFound }
        switch format {
        case .full:
            fullFetches += 1
            return m
        case .metadata:
            metadataFetches += 1
            var copy = m
            copy.payload = GmailPart(partId: nil, mimeType: m.payload?.mimeType, filename: nil, headers: m.payload?.headers, body: nil, parts: nil)
            return copy
        }
    }

    func history(account: String, since historyID: String, pageToken: String?) async throws -> GmailHistoryPage {
        try takeFailure()
        historyCalls += 1
        let box = try box(account)
        guard let since = Int(historyID), since >= box.historyFloor else { throw GmailError.historyExpired }
        let records = box.history.filter { (Int($0.id) ?? 0) > since }
        return GmailHistoryPage(history: records.isEmpty ? nil : records, nextPageToken: nil, historyId: String(box.historyID))
    }

    func modify(account: String, id: String, add: [String], remove: [String]) async throws -> GmailMessageResource {
        try takeFailure()
        modifyCalls.append(ModifyCall(account: account, id: id, add: add, remove: remove))
        guard let box = mailboxes[account], box.messages[id] != nil else { throw GmailError.notFound }
        for label in add where !box.labels.contains(where: { $0.id == label }) {
            throw GmailError.http(status: 400, message: "Invalid label: \(label)")
        }
        change(account: account, id: id, add: add, remove: remove)
        return stub(mailboxes[account]!.messages[id]!)
    }

    func labels(account: String) async throws -> [GmailLabel] {
        try takeFailure()
        return try box(account).labels
    }

    func createLabel(account: String, name: String) async throws -> GmailLabel {
        try takeFailure()
        var box = try box(account)
        if let existing = box.labels.first(where: { $0.name == name }) { throw GmailError.http(status: 409, message: "Label name exists or conflicts: \(existing.name)") }
        let label = GmailLabel(id: "Label_\(box.nextLabel)", name: name, type: "user")
        box.nextLabel += 1
        box.labels.append(label)
        mailboxes[account] = box
        return label
    }

    // MARK: Demo content

    /// Two accounts with a morning's worth of unread mail, for screenshots and the owner's
    /// first look before connecting anything real.
    static func demo(now: Date = Date()) -> (mailboxes: [String: Mailbox], accounts: [String]) {
        let me = "louis@example.com"
        let work = "hello@viraltech.example"
        var boxes: [String: Mailbox] = [me: Mailbox(), work: Mailbox()]
        let m = { (minutes: Int) in now.addingTimeInterval(TimeInterval(-minutes * 60)) }
        func add(_ account: String, from: String, subject: String, text: String, html: String? = nil, date: Date, attachment: String? = nil) {
            _ = boxes[account]!.add(from: from, to: account, subject: subject, text: text, html: html, date: date,
                                    labels: [GmailLabelID.unread, GmailLabelID.inbox], attachment: attachment)
        }
        add(me, from: "Marie Tremblay <marie@example.com>", subject: "Dinner Saturday?",
            text: "Hey!\n\nAre you two free Saturday around 7? We could try the new place on Saint-Laurent. Let me know and I'll book.\n\nMarie",
            date: m(14))
        add(work, from: "Stripe <notifications@stripe.example>", subject: "Your October invoice is ready",
            text: "Your invoice for October is ready. Amount due: $412.00. It will be charged to the card on file on November 15.",
            html: "<div style=\"font-family:Helvetica,Arial;color:#222\"><h2 style=\"font-weight:500\">Your October invoice is ready</h2><p>Amount due: <strong>$412.00</strong></p><p>It will be charged to the card on file on <strong>November 15</strong>. You can review the invoice and update your payment method at any time.</p><p style=\"color:#777;font-size:12px\">Stripe, 354 Oyster Point Blvd, South San Francisco</p></div>",
            date: m(47), attachment: "invoice-2026-10.pdf")
        add(work, from: "Priya Natarajan <priya@acmecorp.example>", subject: "Re: Website redesign — revised timeline",
            text: "Hi Louis,\n\nThanks for the updated plan. Two questions from our side:\n\n1. Can the homepage ship before the product pages, or do they need to go together?\n2. Who owns the copy for the pricing page?\n\nWe're fine with the March launch otherwise.\n\nBest,\nPriya",
            date: m(95))
        add(me, from: "Desjardins <info@desjardins.example>", subject: "Votre relevé de novembre est disponible",
            text: "Bonjour,\n\nVotre relevé mensuel est maintenant disponible dans AccèsD. Connectez-vous pour le consulter.\n\nDesjardins",
            date: m(160))
        add(work, from: "GitHub <noreply@github.example>", subject: "[viralTechInc/desk] CI passed on main",
            text: "All checks have passed on main (3ced380): feat: unfinished daily tasks roll over to today.",
            date: m(230))
        add(me, from: "Dr. Chen's office <reception@clinique.example>", subject: "Appointment reminder — Thursday 9:30",
            text: "This is a reminder of your appointment on Thursday November 12 at 9:30. Please arrive ten minutes early. Reply CONFIRM to confirm.",
            date: m(380))
        add(work, from: "Jonas Weber <jonas@studio.example>", subject: "Logo files, final",
            text: "Final files attached — SVG, PNG at 1x/2x/3x, and the brand sheet. Shout if anything's missing.\n\nJonas",
            date: m(26 * 60), attachment: "brand-assets.zip")
        add(me, from: "Substack <no-reply@substack.example>", subject: "The Weekly Notebook: planning a quiet week",
            text: "This week: why a shorter list gets more done, three questions to ask every Sunday, and a reader's desk.",
            html: "<div style=\"max-width:560px;font-family:Georgia,serif;color:#222;line-height:1.55\"><h1 style=\"font-weight:400;font-size:26px\">Planning a quiet week</h1><p>A shorter list gets more done. Not because effort shrinks, but because the choosing has already happened.</p><blockquote>Three questions to ask every Sunday: what has to happen, what would be nice, and what am I pretending matters?</blockquote><p>This week's reader desk comes from Oslo…</p></div>",
            date: m(30 * 60))
        return (boxes, [me, work])
    }
}
#endif
