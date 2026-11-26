import Testing
import Foundation
@testable import Desk

@Suite("Mail sync", .serialized)
@MainActor
struct MailSyncTests {
    nonisolated static let now = Date(timeIntervalSince1970: 1_762_600_000)
    nonisolated static func minutesAgo(_ m: Int) -> Date { now.addingTimeInterval(TimeInterval(-m * 60)) }

    struct Harness {
        let service: FakeGmailService
        let store: MailStore
        let tokens: MemoryTokenStore
        let defaults: UserDefaults
        var requestedScopes: [[String]] { requested.value }
        let requested: Box<[[String]]>
    }

    final class Box<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: T
        init(_ value: T) { stored = value }
        var value: T { lock.withLock { stored } }
        func update(_ change: (inout T) -> Void) { lock.withLock { change(&stored) } }
    }

    func harness(accounts: [String], canModify: Bool = true) async throws -> Harness {
        let service = FakeGmailService()
        for a in accounts { await service.addAccount(a) }
        let tokens = MemoryTokenStore()
        let suite = "desk.tests.mail.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set("test-client.apps.googleusercontent.com", forKey: MailStore.Keys.clientID)
        var list: [MailAccount] = []
        for (i, a) in accounts.enumerated() {
            try tokens.save(OAuthTokens(accessToken: "t", refreshToken: "r", expiresAt: .distantFuture,
                                        scopes: [canModify ? GmailScope.modify : GmailScope.readOnly]), for: a)
            list.append(MailAccount(email: a, canModify: canModify, addedAt: Self.now, colorIndex: i))
        }
        MailStore.writeAccounts(list, to: defaults)
        let requested = Box<[[String]]>([])
        let store = MailStore(cache: try MailCache.inMemory(), service: service, tokens: tokens, defaults: defaults,
                              now: { Self.now }, openURL: { _ in },
                              signIn: { _, scopes, hint in
                                  requested.update { $0.append(scopes) }
                                  let email = hint ?? "new@example.com"
                                  await service.addAccount(email)
                                  return GoogleOAuth.SignIn(email: email, tokens: OAuthTokens(accessToken: "a", refreshToken: "r",
                                                                                               expiresAt: .distantFuture, scopes: Set(scopes)))
                              },
                              revoke: { _ in })
        return Harness(service: service, store: store, tokens: tokens, defaults: defaults, requested: requested)
    }

    let me = "me@example.com"
    let work = "work@example.com"

    // MARK: Listing

    @Test func fullSyncListsUnreadInboxMailNewestFirstAcrossAccounts() async throws {
        let h = try await harness(accounts: [me, work])
        let older = await h.service.addMessage(account: me, from: "Marie Tremblay <marie@example.com>", subject: "Dinner?",
                                               text: "Saturday at 7?", date: Self.minutesAgo(120))
        let newer = await h.service.addMessage(account: work, from: "priya@acme.example", subject: "Re: Timeline",
                                               text: "Two questions…", date: Self.minutesAgo(10))
        let read = await h.service.addMessage(account: me, from: "a@b.c", subject: "Already read", text: "x",
                                              date: Self.minutesAgo(5), labels: [GmailLabelID.inbox])
        let archived = await h.service.addMessage(account: work, from: "n@ews.example", subject: "Newsletter", text: "x",
                                                  date: Self.minutesAgo(1), labels: [GmailLabelID.unread])
        await h.store.syncAll()

        #expect(h.store.messages.map(\.key.id) == [newer, older])
        #expect(h.store.messages.map(\.account) == [work, me])
        let first = try #require(h.store.messages.first)
        #expect(first.from.address == "priya@acme.example" && first.from.name == nil)
        #expect(first.subject == "Re: Timeline" && first.snippet == "Two questions…" && first.threadID == "t\(newer)")
        let second = h.store.messages[1]
        #expect(second.from.name == "Marie Tremblay" && second.from.address == "marie@example.com")
        #expect(h.store.message(MessageKey(account: me, id: read)) == nil)
        #expect(h.store.message(MessageKey(account: work, id: archived)) == nil)
        #expect(h.store.statuses[me]?.unreadCount == 1 && h.store.statuses[work]?.unreadCount == 1)
        #expect(h.store.statuses[me]?.lastSync == Self.now && h.store.statuses[me]?.error == nil)
        // Only the listed messages were fetched, each once.
        #expect(await h.service.metadataFetches == 2)
        #expect(await h.service.listCalls == 2)
    }

    @Test func historyCatchUpAddsNewMailAndDropsWhatWasReadArchivedOrDeleted() async throws {
        let h = try await harness(accounts: [me])
        let a = await h.service.addMessage(account: me, from: "a@x.y", subject: "A", text: "a", date: Self.minutesAgo(40))
        let b = await h.service.addMessage(account: me, from: "b@x.y", subject: "B", text: "b", date: Self.minutesAgo(30))
        let c = await h.service.addMessage(account: me, from: "c@x.y", subject: "C", text: "c", date: Self.minutesAgo(20))
        let d = await h.service.addMessage(account: me, from: "d@x.y", subject: "D", text: "d", date: Self.minutesAgo(10))
        await h.store.syncAll()
        #expect(h.store.messages.map(\.key.id) == [d, c, b, a])
        let fetchesAfterFull = await h.service.metadataFetches

        // Meanwhile, in Gmail: one new message, one read, one archived, one deleted.
        let e = await h.service.addMessage(account: me, from: "e@x.y", subject: "E", text: "e", date: Self.minutesAgo(1))
        await h.service.markRead(account: me, id: a)
        await h.service.archive(account: me, id: b)
        await h.service.deleteMessage(account: me, id: c)
        await h.store.syncAll()

        #expect(h.store.messages.map(\.key.id) == [e, d])
        #expect(await h.service.listCalls == 1, "incremental sync must not relist")
        #expect(await h.service.historyCalls == 1)
        // e (new), a and b (label changes on cached messages) were fetched; c was not.
        #expect(await h.service.metadataFetches == fetchesAfterFull + 3)
        #expect(h.store.message(MessageKey(account: me, id: c)) == nil)
        #expect(h.store.message(MessageKey(account: me, id: a))?.isUnread == false)
        #expect(h.store.message(MessageKey(account: me, id: b))?.inInbox == false)

        // Nothing happened: a sync costs one history call and nothing else.
        await h.store.syncAll()
        #expect(await h.service.metadataFetches == fetchesAfterFull + 3)
        #expect(h.store.messages.map(\.key.id) == [e, d])
    }

    @Test func unreadAgainInGmailComesBack() async throws {
        let h = try await harness(accounts: [me])
        let a = await h.service.addMessage(account: me, from: "a@x.y", subject: "A", text: "a", date: Self.minutesAgo(40))
        await h.store.syncAll()
        await h.service.markRead(account: me, id: a)
        await h.store.syncAll()
        #expect(h.store.messages.isEmpty)
        await h.service.markUnread(account: me, id: a)
        await h.store.syncAll()
        #expect(h.store.messages.map(\.key.id) == [a])
    }

    @Test func expiredHistoryFallsBackToAFullListing() async throws {
        let h = try await harness(accounts: [me])
        let a = await h.service.addMessage(account: me, from: "a@x.y", subject: "A", text: "a", date: Self.minutesAgo(40))
        let b = await h.service.addMessage(account: me, from: "b@x.y", subject: "B", text: "b", date: Self.minutesAgo(30))
        await h.store.syncAll()
        #expect(h.store.messages.count == 2)

        await h.service.markRead(account: me, id: a)
        let c = await h.service.addMessage(account: me, from: "c@x.y", subject: "C", text: "c", date: Self.minutesAgo(1))
        await h.service.expireHistory(account: me)
        await h.store.syncAll()

        #expect(await h.service.listCalls == 2)
        #expect(h.store.messages.map(\.key.id) == [c, b])
        #expect(h.store.statuses[me]?.error == nil)
        // The new position works for the next incremental sync.
        await h.service.markRead(account: me, id: b)
        await h.store.syncAll()
        #expect(h.store.messages.map(\.key.id) == [c])
        #expect(await h.service.listCalls == 2)
    }

    @Test func syncErrorsAreReportedPerAccountAndClearOnSuccess() async throws {
        let h = try await harness(accounts: [me, work])
        await h.service.addMessage(account: work, from: "w@x.y", subject: "W", text: "w", date: Self.minutesAgo(3))
        await h.service.failNext(.unauthorized)
        await h.store.sync(accountID: me)
        await h.store.sync(accountID: work)
        #expect(h.store.statuses[me]?.error == GmailError.unauthorized.errorDescription)
        #expect(h.store.statuses[work]?.error == nil)
        #expect(h.store.messages.count == 1)
        await h.store.sync(accountID: me)
        #expect(h.store.statuses[me]?.error == nil)
    }

    // MARK: Reading

    @Test func openingAMessageMarksItReadInGmailAndItLeavesTheList() async throws {
        let h = try await harness(accounts: [me])
        let a = await h.service.addMessage(account: me, from: "a@x.y", subject: "A", text: "a", date: Self.minutesAgo(40))
        let b = await h.service.addMessage(account: me, from: "b@x.y", subject: "B", text: "b", date: Self.minutesAgo(30))
        await h.store.syncAll()
        let key = MessageKey(account: me, id: a)

        await h.store.didOpen(key)
        #expect(h.store.messages.map(\.key.id) == [b])
        #expect(await h.service.modifyCalls == [FakeGmailService.ModifyCall(account: me, id: a, add: [], remove: [GmailLabelID.unread])])
        #expect(await h.service.labels(account: me, id: a) == [GmailLabelID.inbox])
        // Still known (the reader keeps showing it), just not unread.
        #expect(h.store.message(key)?.isUnread == false)
        // Opening again does nothing more; marking unread brings it back.
        await h.store.didOpen(key)
        #expect(await h.service.modifyCalls.count == 1)
        await h.store.setRead(false, key)
        #expect(h.store.messages.map(\.key.id) == [b, a])
        #expect(await h.service.labels(account: me, id: a).contains(GmailLabelID.unread))
    }

    @Test func readOnlyAccountsNeverWriteAndWaitForGmail() async throws {
        let h = try await harness(accounts: [me], canModify: false)
        let a = await h.service.addMessage(account: me, from: "a@x.y", subject: "A", text: "a", date: Self.minutesAgo(40))
        await h.store.syncAll()
        let key = MessageKey(account: me, id: a)
        await h.store.didOpen(key)
        await h.store.setRead(true, key)
        #expect(await h.service.modifyCalls.isEmpty)
        #expect(h.store.messages.map(\.key.id) == [a])
        // Read on the phone → gone after the next sync.
        await h.service.markRead(account: me, id: a)
        await h.store.syncAll()
        #expect(h.store.messages.isEmpty)
    }

    @Test func bodiesAreFetchedOnceAndParsed() async throws {
        let h = try await harness(accounts: [me])
        let a = await h.service.addMessage(account: me, from: "a@x.y", subject: "Invoice", text: "Plain body with café",
                                           html: "<p>HTML <b>body</b></p>", date: Self.minutesAgo(1), attachment: "invoice.pdf")
        await h.store.syncAll()
        let key = MessageKey(account: me, id: a)
        let body = try await h.store.body(for: key)
        #expect(body.text == "Plain body with café")
        #expect(body.html == "<p>HTML <b>body</b></p>")
        #expect(body.attachments.map(\.filename) == ["invoice.pdf"])
        #expect(await h.service.fullFetches == 1)
        _ = try await h.store.body(for: key)
        #expect(await h.service.fullFetches == 1)
        // The reader never changes the list state through a body fetch.
        #expect(h.store.messages.map(\.key.id) == [a])
    }

    // MARK: Filing

    @Test func filingLinksTheMessageToTheProjectAndLabelsItInGmail() async throws {
        let h = try await harness(accounts: [me])
        let a = await h.service.addMessage(account: me, from: "a@x.y", subject: "Brief", text: "a", date: Self.minutesAgo(1))
        let b = await h.service.addMessage(account: me, from: "b@x.y", subject: "Other", text: "b", date: Self.minutesAgo(2))
        await h.store.syncAll()
        let key = MessageKey(account: me, id: a)
        let website = UUID(), garden = UUID()

        await h.store.file(key, into: website, titled: "Website redesign")
        #expect(h.store.projects(for: key) == [website])
        #expect(h.store.filedMessages(in: website).map(\.key.id) == [a])
        #expect(h.store.filedMessages(in: garden).isEmpty)
        #expect(await h.service.labelNames(account: me).contains("Desk"))
        #expect(await h.service.labelNames(account: me).contains("Desk/Website redesign"))
        let labelled = await h.service.labels(account: me, id: a)
        #expect(labelled.contains { $0.hasPrefix("Label_") })

        // A second project reuses "Desk" and creates its own label; the first message is untouched.
        await h.store.file(MessageKey(account: me, id: b), into: garden, titled: "Garden / spring")
        #expect(await h.service.labelNames(account: me).contains("Desk/Garden - spring"))
        #expect(await h.service.labelNames(account: me).filter { $0 == "Desk" }.count == 1)

        // Filing is local first: a read message stays filed, and reading doesn't unfile.
        await h.store.didOpen(key)
        #expect(h.store.filedMessages(in: website).map(\.key.id) == [a])
        #expect(h.store.messages.map(\.key.id) == [b])

        await h.store.unfile(key, from: website, titled: "Website redesign")
        #expect(h.store.projects(for: key).isEmpty)
        #expect(await h.service.labels(account: me, id: a).contains { $0.hasPrefix("Label_") } == false)
    }

    @Test func filingOnAReadOnlyAccountStaysLocal() async throws {
        let h = try await harness(accounts: [me], canModify: false)
        let a = await h.service.addMessage(account: me, from: "a@x.y", subject: "Brief", text: "a", date: Self.minutesAgo(1))
        await h.store.syncAll()
        let project = UUID()
        await h.store.file(MessageKey(account: me, id: a), into: project, titled: "Website")
        #expect(h.store.filedMessages(in: project).count == 1)
        #expect(await h.service.modifyCalls.isEmpty)
        #expect(await h.service.labelNames(account: me).contains("Desk") == false)
    }

    @Test func filingsIntoDeletedProjectsArePrunedAndFiledMailSurvivesPruning() async throws {
        let h = try await harness(accounts: [me])
        let a = await h.service.addMessage(account: me, from: "a@x.y", subject: "Keep", text: "a", date: Self.minutesAgo(1))
        let b = await h.service.addMessage(account: me, from: "b@x.y", subject: "Drop", text: "b", date: Self.minutesAgo(2))
        await h.store.syncAll()
        let kept = UUID(), gone = UUID()
        await h.store.file(MessageKey(account: me, id: a), into: kept, titled: "Kept")
        await h.store.file(MessageKey(account: me, id: b), into: gone, titled: "Gone")
        h.store.projectIDs = { [kept] }
        await h.store.syncAll()
        #expect(h.store.filedMessages(in: kept).count == 1)
        #expect(h.store.filedMessages(in: gone).isEmpty)

        // Read, unfiled mail is forgotten after a month; filed mail is kept.
        await h.service.markRead(account: me, id: a)
        await h.service.markRead(account: me, id: b)
        await h.store.syncAll()
        try h.store.cache.prune(fetchedBefore: Self.now.addingTimeInterval(1))
        #expect(h.store.message(MessageKey(account: me, id: a)) != nil)
        #expect(h.store.message(MessageKey(account: me, id: b)) == nil)
    }

    @Test func labelNamesAreSafeForGmail() {
        #expect(MailStore.labelName(forProjectTitle: "Website redesign") == "Desk/Website redesign")
        #expect(MailStore.labelName(forProjectTitle: " a/b/c ") == "Desk/a-b-c")
        #expect(MailStore.labelName(forProjectTitle: "   ") == "Desk/Untitled project")
    }

    // MARK: Accounts

    @Test func connectingSavesTokensAddsTheAccountAndSyncsIt() async throws {
        let h = try await harness(accounts: [])
        await h.service.addAccount("new@example.com")
        await h.service.addMessage(account: "new@example.com", from: "x@y.z", subject: "Hello", text: "hi", date: Self.minutesAgo(1))
        #expect(!h.store.hasAccounts)

        await h.store.connectAccount()
        #expect(h.store.connectError == nil)
        #expect(h.store.accounts.map(\.email) == ["new@example.com"])
        #expect(h.store.accounts.first?.canModify == true)
        #expect(try h.tokens.tokens(for: "new@example.com")?.refreshToken == "r")
        #expect(h.store.messages.map(\.subject) == ["Hello"])
        #expect(h.requestedScopes == [[GmailScope.modify]])
        // Remembered across launches.
        let again = MailStore(cache: try MailCache.inMemory(), service: h.service, tokens: h.tokens, defaults: h.defaults, now: { Self.now })
        #expect(again.accounts.map(\.email) == ["new@example.com"])

        // Read-only asked for → read-only scope, and the account records it.
        h.store.requestModifyScope = false
        await h.store.connectAccount(loginHint: "ro@example.com")
        #expect(h.requestedScopes.last == [GmailScope.readOnly])
        #expect(h.store.account(id: "ro@example.com")?.canModify == false)
        #expect(h.store.accounts.map(\.colorIndex) == [0, 1])
    }

    @Test func connectFailuresAreExplained() async throws {
        let h = try await harness(accounts: [])
        h.store.clientID = ""
        await h.store.connectAccount()
        #expect(h.store.connectError == GmailError.notConfigured.errorDescription)
        #expect(!h.store.hasAccounts)
        #expect(OAuthError.from(googleCode: "admin_policy_enforced", description: nil) == .adminPolicy)
        #expect(OAuthError.adminPolicy.errorDescription?.contains("Manage third-party app access") == true)
        #expect(OAuthError.from(googleCode: "access_denied", description: nil) == .accessDenied)
        #expect(OAuthError.accessDenied.errorDescription?.contains("Test users") == true)
        #expect(OAuthError.accessDenied.fixURL?.url.host == "console.cloud.google.com")
        #expect(OAuthError.adminPolicy.fixURL?.url.host == "admin.google.com")
        #expect(OAuthError.timedOut.fixURL == nil)
    }

    @Test func disconnectingForgetsMessagesFilingsAndTokens() async throws {
        let h = try await harness(accounts: [me, work])
        let a = await h.service.addMessage(account: me, from: "a@x.y", subject: "A", text: "a", date: Self.minutesAgo(1))
        await h.service.addMessage(account: work, from: "w@x.y", subject: "W", text: "w", date: Self.minutesAgo(2))
        await h.store.syncAll()
        let project = UUID()
        await h.store.file(MessageKey(account: me, id: a), into: project, titled: "P")
        #expect(h.store.messages.count == 2)

        await h.store.disconnect(h.store.account(id: me)!)
        #expect(h.store.accounts.map(\.email) == [work])
        #expect(try h.tokens.tokens(for: me) == nil)
        #expect(h.store.messages.map(\.account) == [work])
        #expect(h.store.filedMessages(in: project).isEmpty)
        #expect(h.store.statuses[me] == nil)
    }

    // MARK: Search

    @Test func searchCoversSubjectSenderSnippetAndFetchedBodies() async throws {
        let h = try await harness(accounts: [me])
        let a = await h.service.addMessage(account: me, from: "Stripe <billing@stripe.example>", subject: "Your invoice is ready",
                                           text: "Amount due 412 dollars, charged on the fifteenth.", date: Self.minutesAgo(1))
        let b = await h.service.addMessage(account: me, from: "Marie <marie@x.y>", subject: "Dîner samedi",
                                           text: "On essaie le nouveau resto?", date: Self.minutesAgo(2))
        await h.store.syncAll()
        #expect(h.store.search("invoice").map(\.key.id) == [a])
        #expect(h.store.search("stripe").map(\.key.id) == [a])
        #expect(h.store.search("diner").map(\.key.id) == [b], "diacritics are ignored")
        #expect(h.store.search("fifteenth").map(\.key.id) == [a], "the snippet carries the start of the text")
        #expect(h.store.search("nothing-here").isEmpty)
        #expect(h.store.search("\"quoted (weird)").isEmpty, "odd punctuation never throws")
        // A word deep in a body is found once the body has been fetched.
        let long = await h.service.addMessage(account: me, from: "c@x.y", subject: "Long", text: String(repeating: "filler ", count: 40) + "zanzibar",
                                              date: Self.minutesAgo(3))
        await h.store.syncAll()
        #expect(h.store.search("zanzibar").isEmpty)
        _ = try await h.store.body(for: MessageKey(account: me, id: long))
        #expect(h.store.search("zanzibar").map(\.key.id) == [long])
    }
}

@Suite("Mail parsing")
struct MailParsingTests {
    @Test func addressesInEveryCommonShape() {
        let quoted = MailAddress.parse("\"Doe, Jane\" <jane@example.com>")
        #expect(quoted.name == "Doe, Jane" && quoted.address == "jane@example.com")
        let plain = MailAddress.parse("Jane Doe <jane@example.com>")
        #expect(plain.name == "Jane Doe" && plain.display == "Jane Doe")
        let bare = MailAddress.parse("jane@example.com")
        #expect(bare.name == nil && bare.display == "jane@example.com")
        let bracketed = MailAddress.parse("<jane@example.com>")
        #expect(bracketed.name == nil && bracketed.address == "jane@example.com")
        let encoded = MailAddress.parse("=?UTF-8?B?TWFyaWUgVHJlbWJsYXk=?= <marie@example.com>")
        #expect(encoded.name == "Marie Tremblay")
        let list = MailAddress.parseList("\"Doe, Jane\" <jane@example.com>, bob@example.com")
        #expect(list.map(\.address) == ["jane@example.com", "bob@example.com"])
    }

    @Test func encodedWordsAndEntities() {
        #expect(MIMEParser.decodeEncodedWords("=?UTF-8?Q?Caf=C3=A9_au_lait?=") == "Café au lait")
        #expect(MIMEParser.decodeEncodedWords("=?ISO-8859-1?Q?R=E9sum=E9?= re=C3=A7u") == "Résumé re=C3=A7u")
        #expect(MIMEParser.decodeEncodedWords("=?UTF-8?B?QQ==?= =?UTF-8?B?Qg==?=") == "AB", "whitespace between words is dropped")
        #expect(MIMEParser.decodeEncodedWords("plain subject") == "plain subject")
        #expect(MIMEParser.decodeEntities("Tom &amp; Jerry&#39;s &eacute;t&#xE9; &nbsp;x") == "Tom & Jerry's été \u{00A0}x")
    }

    @Test func htmlToTextAndSanitising() {
        let html = "<html><head><style>p{}</style></head><body><h1>Title</h1><p>One<br>two</p><script>alert(1)</script><a href=\"javascript:x()\" onclick=\"y()\">link</a><iframe src=\"https://e.vil\"></iframe></body></html>"
        #expect(MIMEParser.plainText(fromHTML: html) == "Title\nOne\ntwo\nlink")
        let safe = HTMLSanitizer.sanitize(html)
        #expect(!safe.contains("<script") && !safe.contains("<iframe") && !safe.contains("onclick") && !safe.contains("javascript:"))
        #expect(safe.contains("<a href=\"#\""))
        let doc = HTMLSanitizer.document(body: safe, allowRemoteImages: false)
        #expect(doc.contains("Content-Security-Policy") && doc.contains("img-src data: cid:;"))
        #expect(HTMLSanitizer.document(body: "", allowRemoteImages: true).contains("img-src data: cid: https: http:;"))
        let fragment = HTMLSanitizer.fragment(fromPlainText: "see <https://example.com/a?b=1> & more")
        #expect(fragment.contains("&lt;<a href=\"https://example.com/a?b=1\">https://example.com/a?b=1</a>&gt; &amp; more"))
    }

    @Test func mimeBodyPicksTextHTMLAndAttachments() {
        let text = GmailPart(partId: "0", mimeType: "text/plain", filename: "", headers: [GmailHeader(name: "Content-Type", value: "text/plain; charset=\"ISO-8859-1\"")],
                             body: GmailBodyData(size: 5, data: Data([0x43, 0x61, 0x66, 0xE9]).base64URLEncoded()), parts: nil)
        let html = GmailPart(partId: "1", mimeType: "text/html", filename: "", headers: nil,
                             body: GmailBodyData(size: 5, data: Data("<p>Café</p>".utf8).base64URLEncoded()), parts: nil)
        let pdf = GmailPart(partId: "2", mimeType: "application/pdf", filename: "a.pdf", headers: nil,
                            body: GmailBodyData(attachmentId: "x", size: 1234, data: nil), parts: nil)
        let payload = GmailPart(partId: "", mimeType: "multipart/mixed", filename: "", headers: nil, body: nil,
                                parts: [GmailPart(partId: "a", mimeType: "multipart/alternative", filename: "", headers: nil, body: nil, parts: [text, html]), pdf])
        let body = MIMEParser.body(from: payload)
        #expect(body.text == "Café")
        #expect(body.html == "<p>Café</p>")
        #expect(body.attachments == [MailAttachment(filename: "a.pdf", mimeType: "application/pdf", size: 1234)])
        #expect(MIMEParser.body(from: nil).isEmpty)
    }

    @Test func messageFromResourceUsesInternalDateAndDecodedHeaders() {
        let resource = GmailMessageResource(id: "abc", threadId: "t1", labelIds: ["UNREAD", "INBOX"], snippet: "It&#39;s here &amp; now",
                                            historyId: "9", internalDate: "1762600000000",
                                            payload: GmailPart(partId: nil, mimeType: nil, filename: nil, headers: [
                                                GmailHeader(name: "From", value: "=?UTF-8?Q?Andr=C3=A9?= <andre@example.com>"),
                                                GmailHeader(name: "subject", value: "=?UTF-8?B?w4l0w6k=?= 2026"),
                                                GmailHeader(name: "To", value: "me@example.com"),
                                            ], body: nil, parts: nil))
        let message = MailMessage(resource: resource, account: "me@example.com")!
        #expect(message.from.name == "André" && message.subject == "Été 2026" && message.snippet == "It's here & now")
        #expect(message.date == Date(timeIntervalSince1970: 1_762_600_000) && message.isUnread && message.inInbox)
        #expect(message.id == "me@example.com/abc")
        #expect(MailMessage(resource: GmailMessageResource(id: "x", threadId: "t"), account: "a") == nil, "history stubs are not list rows")
    }

    @Test func pkceMatchesTheRFCVector() {
        #expect(PKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        #expect(PKCE.verifier().count >= 43)
        let payload = Data("{\"email\":\"louis@example.com\",\"sub\":\"1\"}".utf8).base64URLEncoded()
        #expect(JWT.email(from: "eyJhbGciOiJSUzI1NiJ9.\(payload).sig") == "louis@example.com")
    }
}
