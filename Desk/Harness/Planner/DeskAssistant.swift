import Foundation

/// Puts the harness together for the apps: a model, the library tools, the Projects tools,
/// and the assistant's instructions. The Mac and iPhone screens only need this.
enum DeskAssistant {
    /// The library lives in the app's Documents folder ("Desk Library"), so on the iPhone it
    /// shows in the Files app and on the Mac it is an ordinary folder.
    static func defaultLibraryURL() -> URL {
        // Scripted and test runs share the real app's container, so they get a library of their own.
        if DeskSchema.isScratchStore || DeskSchema.isHostingTests {
            let name = ProcessInfo.processInfo.environment["DESK_SCRATCH_STORE"] ?? "tests"
            return FileManager.default.temporaryDirectory.appendingPathComponent("scratch-library-\(name)", isDirectory: true)
        }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return documents.appendingPathComponent("Desk Library", isDirectory: true)
    }

    /// `access` decides what the model can reach beyond the messages: nothing (`pickedOnly`),
    /// reading only (`canLook`), or reading and organizing (`canOrganize`). In each of them it
    /// can put events on Desk's calendar, to-dos on the board and facts in memory, unless the person chose never to
    /// have changes made. `memory`: whether it may look things up in the memory; when nil, unless
    /// `pickedOnly`. `mail` and `meetings` are what the Chat page adds: reading the
    /// connected mailboxes and the saved transcripts, never offered in `pickedOnly`.
    @MainActor
    static func makeSession(provider: any ModelProvider, store: PlannerStore?, library: LibraryWorkspace = LibraryWorkspace(root: defaultLibraryURL()),
                            personName: String? = nil, options: AgentOptions = AgentOptions(), access: ChatAccess = .canOrganize,
                            memory: Bool? = nil, mail: (any MailReading)? = nil, meetings: Bool = false,
                            history: [ChatMessage] = [], approver: ToolApprover?) throws -> AgentSession {
        try library.prepare()
        // Facts kept by earlier versions; if that fails the note is still there to read.
        try? MemoryStore(root: library.root).adoptNote(of: library)
        let recalls = (memory ?? (access != .pickedOnly)) && provider.info.supportsTools
        let canAdd = store != nil && options.approval != .readOnly && provider.info.supportsTools
        let adding: [any HarnessTool] = canAdd ? store.map {
            [CalendarTools.add($0), TaskTools.add($0, mail: mail, canLook: access != .pickedOnly)]
                // With full access to memory it is already among the library's tools.
                + (access == .canOrganize && recalls ? [] : [MemoryStore(root: library.root).remember(chatName: provider.info.name, canLook: recalls)])
        } ?? [] : []
        if access == .pickedOnly {
            return AgentSession(provider: provider, system: AssistantPrompt.chat(personName: personName, canAdd: canAdd, canRecall: recalls),
                                tools: adding + (recalls ? MemoryStore(root: library.root).tools().filter { $0.effect == .read } : []), options: options, history: history, approver: approver)
        }
        var tools = library.tools(canSeeImages: provider.info.supportsImages, chatName: provider.info.name)
        if let store { tools += ProjectTools.all(store: store) + [CalendarTools.look(store), TaskTools.list(store), TaskTools.update(store)] }
        if let store, meetings { tools += MeetingTools.all(store) }
        let readsMail = mail?.hasMail == true
        if let mail, readsMail { tools += MailTools.all(mail) }
        if !recalls { tools = tools.filter { !$0.spec.name.hasPrefix("memory_") } }
        if access == .canLook { tools = tools.filter { $0.effect == .read } }
        tools += adding
        var extra = store == nil ? nil : "Desk's Projects (folders of projects with notes and tasks) are reachable with the projects_ tools; use them for things the person is working on, and the library for everything else. calendar_look shows what is planned in Desk's calendar, and todos_list every to-do in every project, day and week."
        if recalls { extra = (extra.map { $0 + "\n\n" } ?? "") + AssistantPrompt.searchingMemory }
        if readsMail { extra = (extra.map { $0 + "\n\n" } ?? "") + AssistantPrompt.readingMail }
        if store != nil, meetings { extra = (extra.map { $0 + "\n\n" } ?? "") + AssistantPrompt.readingMeetings }
        if canAdd { extra = (extra.map { $0 + "\n\n" } ?? "") + AssistantPrompt.addingEvents + "\n\n" + AssistantPrompt.addingTodos }
        return AgentSession(provider: provider, system: AssistantPrompt.system(personName: personName, extra: extra),
                            tools: tools, options: options, history: history, approver: approver)
    }
}
