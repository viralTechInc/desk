import Foundation

/// Puts the harness together for the apps: a model, the library tools, the Projects tools,
/// and the assistant's instructions. The Mac and iPhone screens only need this.
enum DeskAssistant {
    /// The library lives in the app's Documents folder ("Desk Library"), so on the iPhone it
    /// shows in the Files app and on the Mac it is an ordinary folder.
    static func defaultLibraryURL() -> URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return documents.appendingPathComponent("Desk Library", isDirectory: true)
    }

    /// `access` decides what the model can reach beyond the messages: nothing (`pickedOnly`),
    /// reading only (`canLook`), or reading and organizing (`canOrganize`). In each of them it
    /// can put events on Desk's calendar, unless the person chose never to have changes made.
    @MainActor
    static func makeSession(provider: any ModelProvider, store: PlannerStore?, library: LibraryWorkspace = LibraryWorkspace(root: defaultLibraryURL()),
                            personName: String? = nil, options: AgentOptions = AgentOptions(), access: ChatAccess = .canOrganize,
                            history: [ChatMessage] = [], approver: ToolApprover?) throws -> AgentSession {
        try library.prepare()
        let canAdd = store != nil && options.approval != .readOnly && provider.info.supportsTools
        let adding: [any HarnessTool] = canAdd ? store.map { [CalendarTools.add($0)] } ?? [] : []
        if access == .pickedOnly {
            return AgentSession(provider: provider, system: AssistantPrompt.chat(personName: personName, canAddEvents: canAdd),
                                tools: adding, options: options, history: history, approver: approver)
        }
        var tools = library.tools(canSeeImages: provider.info.supportsImages)
        if let store { tools += ProjectTools.all(store: store) + [CalendarTools.look(store)] }
        if access == .canLook { tools = tools.filter { $0.effect == .read } }
        tools += adding
        var extra = store == nil ? nil : "Desk's Projects (folders of projects with notes and tasks) are reachable with the projects_ tools; use them for things the person is working on, and the library for everything else. calendar_look shows what is planned in Desk's calendar."
        if canAdd { extra = (extra.map { $0 + "\n\n" } ?? "") + AssistantPrompt.addingEvents }
        return AgentSession(provider: provider, system: AssistantPrompt.system(personName: personName, extra: extra),
                            tools: tools, options: options, history: history, approver: approver)
    }
}
