import Testing
import Foundation
@testable import Desk

@Suite("Meeting copilot", .serialized)
@MainActor
struct MeetingCopilotTests {
    let cal = TestSupport.calendar()

    // MARK: The plan written before recording

    @Test func asksAreOnePerLineWithoutBullets() {
        let plan = MeetingPlan(title: "Call", asks: "- Tell me if they mention pricing\n\n• What budget do they have?  \n   ")
        #expect(plan.askList == ["Tell me if they mention pricing", "What budget do they have?"])
        #expect(MeetingPlan(title: "").askList.isEmpty)
    }

    // MARK: Prompts

    @Test func checkPromptSeparatesWhatsNewAndNamesTheAsks() {
        let transcript = "[0:00] Me: Hi\n\n[0:05] Them: Our budget is 40k."
        let cut = transcript.range(of: "[0:05]")!.lowerBound.utf16Offset(in: transcript)
        let prompt = MeetingCopilot.checkPrompt(about: "Sales call with Acme", asks: ["What budget do they have?"],
                                                transcript: transcript, newFrom: cut, budget: 10_000)
        #expect(prompt.contains("<about>\nSales call with Acme\n</about>"))
        #expect(prompt.contains("- What budget do they have?"))
        #expect(prompt.contains("<earlier>\n[0:00] Me: Hi\n</earlier>"))
        #expect(prompt.contains("<new>\n[0:05] Them: Our budget is 40k.\n</new>"))
        #expect(prompt.contains(MeetingCopilot.quietReply))
    }

    @Test func longTranscriptsKeepTheirEnd() {
        let long = String(repeating: "a", count: 500) + "THE END"
        let cut = MeetingCopilot.tail(long, budget: 100)
        #expect(cut.count <= 100)
        #expect(cut.hasSuffix("THE END"))
        #expect(cut.hasPrefix("(…earlier part cut…)"))
        #expect(MeetingCopilot.tail("short", budget: 100) == "short")

        let (earlier, new) = MeetingCopilot.split(long, at: 500, budget: 60)
        #expect(new == "THE END")
        #expect(earlier.count <= 53)
    }

    @Test func quietRepliesAreDropped() {
        #expect(MeetingCopilot.parseCheck("NOTHING") == nil)
        #expect(MeetingCopilot.parseCheck(" nothing. ") == nil)
        #expect(MeetingCopilot.parseCheck("") == nil)
        #expect(MeetingCopilot.parseCheck("They said the budget is 40k.") == "They said the budget is 40k.")
    }

    // MARK: Live, with a scripted model

    @Test func speaksUpOnlyWhenEnoughWasSaidAndSomethingMatters() async {
        let provider = ScriptedProvider(replies: [ScriptedProvider.say("NOTHING"), ScriptedProvider.say("Pricing came up: they asked for a quote by Friday.")])
        var transcript = ""
        let copilot = MeetingCopilot(about: "Acme call", asks: ["Tell me if they mention pricing"], provider: provider,
                                     transcript: { transcript }, elapsed: { 42 })

        transcript = "[0:00] Them: Hello"
        await copilot.checkIfNeeded()
        #expect(provider.requests.isEmpty) // not enough new words yet

        transcript += "\n\n" + String(repeating: "We talked about the weather for a while. ", count: 5)
        await copilot.checkIfNeeded()
        #expect(provider.requests.count == 1)
        #expect(copilot.lines.isEmpty)

        transcript += "\n\n[1:00] Them: " + String(repeating: "Can you send a quote with your pricing by Friday? ", count: 4)
        await copilot.checkIfNeeded()
        #expect(provider.requests.count == 2)
        #expect(copilot.lines.map(\.kind) == [.heads])
        #expect(copilot.lines.first?.at == 42)
        // The second check sends the weather as earlier and only the quote as new.
        let sent = provider.requests[1].messages[0].text
        #expect(sent.contains("<earlier>"))
        #expect(sent.contains("<new>\n[1:00] Them: Can you send a quote"))
    }

    @Test func typedQuestionsAreAnsweredAndWatched() async {
        let provider = ScriptedProvider(replies: [ScriptedProvider.say("Not yet; I'll tell you when it comes up."), ScriptedProvider.say("Summary: a short call.\nNext steps:\n- Send the quote (Me)")])
        let copilot = MeetingCopilot(about: "", asks: [], provider: provider, transcript: { "[0:00] Them: Hello there" }, elapsed: { 10 })

        await copilot.ask("  Did they say when they want to start?  ")
        #expect(copilot.asks == ["Did they say when they want to start?"])
        #expect(copilot.lines.map(\.kind) == [.mine, .answer])
        #expect(provider.requests[0].messages[0].text.contains("<me>\nDid they say when they want to start?\n</me>"))
        #expect(copilot.checkedLength == "[0:00] Them: Hello there".count)

        #expect(copilot.log.contains("- Did they say when they want to start?"))
        #expect(copilot.log.contains("[0:10] Me: Did they say when they want to start?"))
        #expect(copilot.log.contains("[0:10] Copilot: Not yet"))

        let summary = await copilot.summary(of: "[0:00] Them: Hello there")
        #expect(summary?.hasPrefix("Summary:") == true)
    }

    @Test func aFrenchMeetingGetsFrenchNotes() async {
        #expect(MeetingCopilot.systemPrompt(language: nil) == MeetingCopilot.systemPrompt)
        let french = MeetingCopilot.systemPrompt(language: "French")
        #expect(french.contains("held in French"))
        #expect(french.contains("exactly \(MeetingCopilot.quietReply)"))

        let provider = ScriptedProvider(replies: [ScriptedProvider.say("Résumé : un appel court.")])
        let copilot = MeetingCopilot(about: "", asks: [], provider: provider, language: "French",
                                     transcript: { "[0:00] Them: Bonjour" }, elapsed: { 0 })
        _ = await copilot.summary(of: "[0:00] Them: Bonjour")
        #expect(provider.requests.first?.system.contains("held in French") == true)

        // English needs no note.
        let english = MeetingCopilot(about: "", asks: [], provider: ScriptedProvider(replies: []), language: "English",
                                     transcript: { "" }, elapsed: { 0 })
        #expect(english.language == nil)
    }

    @Test func aModelErrorIsShownButNotSaved() async {
        let provider = ScriptedProvider(replies: [])
        let copilot = MeetingCopilot(about: "", asks: ["x"], provider: provider,
                                     transcript: { String(repeating: "words ", count: 100) }, elapsed: { 0 })
        await copilot.ask("First?")
        await copilot.ask("Second?")
        #expect(copilot.lines.filter { $0.kind == .error }.count == 2) // each typed question gets its own reply line
        #expect(copilot.isThinking == false)
        #expect(!copilot.log.contains("script has no more replies"))
    }

    // MARK: Filed in Projects › Meetings

    @Test func everyMeetingGetsAPageInTheMeetingsFolder() throws {
        let store = try TestSupport.store()
        let start = cal.date(TestSupport.d(2026, 12, 12), minutesFromMidnight: 10 * 60)
        let first = store.addMeeting(title: "Acme call", eventIdentifier: nil, startedAt: start, endedAt: start.addingTimeInterval(1200),
                                     transcript: "[0:00] Me: Hi", about: "  Pricing talk with Acme ", copilotNotes: "Watched for pricing.")
        let second = store.addMeeting(title: "Standup", eventIdentifier: nil, startedAt: start.addingTimeInterval(3600),
                                      endedAt: start.addingTimeInterval(4200), transcript: "[0:00] Quick one")

        let folders = store.folderRecords().filter { $0.name == PlannerStore.meetingsFolderName }
        #expect(folders.count == 1)
        let pages = store.projectRecords(in: folders[0].id)
        #expect(pages.map(\.title) == ["Standup", "Acme call"]) // newest first
        #expect(first.about == "Pricing talk with Acme")
        #expect(second.about == nil && second.copilotNotes == nil)
        let acmeID = try #require(first.projectID)
        let acme = try #require(store.projectRecord(acmeID))
        #expect(acme.notes.contains("About\nPricing talk with Acme"))
        #expect(acme.notes.contains("AI copilot\nWatched for pricing."))
        #expect(acme.notes.hasSuffix("Transcript\n[0:00] Me: Hi"))

        // The summary that arrives later rewrites the untouched page; renaming carries over.
        store.setMeetingCopilotNotes(first.id, to: "Summary: they want a quote.")
        #expect(store.projectRecord(acme.id)?.notes.contains("AI copilot\nSummary: they want a quote.") == true)
        store.setMeetingTranscript(first.id, to: "[0:00] Me: Bonjour")
        #expect(store.projectRecord(acme.id)?.notes.hasSuffix("Transcript\n[0:00] Me: Bonjour") == true)
        #expect(store.meetingRecords().first { $0.id == first.id }?.transcript == "[0:00] Me: Bonjour")
        store.renameMeeting(first.id, to: "Acme pricing")
        #expect(store.projectRecord(acme.id)?.title == "Acme pricing")

        // A page I edited is left alone.
        store.setProjectNotes("My own notes", for: acme.id)
        store.setMeetingCopilotNotes(first.id, to: "Another summary")
        #expect(store.projectRecord(acme.id)?.notes == "My own notes")

        // Deleting the meeting keeps its page.
        store.deleteMeeting(first.id)
        #expect(store.projectRecord(acme.id) != nil)
    }

    @Test func olderMeetingsAreFiledOnceAndAnExistingFolderIsReused() throws {
        let store = try TestSupport.store()
        let folder = try #require(store.createFolder(named: "meetings"))
        let start = cal.date(TestSupport.d(2026, 11, 3), minutesFromMidnight: 9 * 60)
        // As written before meetings were filed: no page.
        store.context.insert(MeetingNote(dateKey: TestSupport.d(2026, 11, 3).key, eventIdentifier: nil, title: "Old call",
                                         startedAt: start, endedAt: start.addingTimeInterval(600), transcript: "[0:00] Old"))
        store.flush()

        #expect(store.fileUnfiledMeetings() == 1)
        #expect(store.projectRecords(in: folder.id).map(\.title) == ["Old call"])
        #expect(store.fileUnfiledMeetings() == 0)

        // Deleting the page doesn't bring it back next launch.
        let page = try #require(store.meetingRecords().first?.projectID)
        store.deleteProject(page)
        #expect(store.fileUnfiledMeetings() == 0)
        #expect(store.folderRecords().count == 1)
    }

    @Test func backupsKeepAboutAndCopilotNotes() throws {
        let store = try TestSupport.store()
        let start = cal.date(TestSupport.d(2026, 12, 1), minutesFromMidnight: 9 * 60)
        store.addMeeting(title: "Call", eventIdentifier: nil, startedAt: start, endedAt: start.addingTimeInterval(600),
                         transcript: "[0:00] Hi", about: "Intro", copilotNotes: "Notes")
        let doc = try PlannerStore.decodeBackup(store.exportBackup())
        let other = try TestSupport.store()
        try other.importBackup(doc)
        let m = try #require(other.meetingRecords().first)
        #expect(m.about == "Intro")
        #expect(m.copilotNotes == "Notes")
        #expect(m.projectID != nil && other.projectRecord(m.projectID!) != nil)
    }
}
