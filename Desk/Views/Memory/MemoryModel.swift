import SwiftUI

/// The Memory page's state: what Desk knows, which subject is open, what was just forgotten.
@MainActor
@Observable
final class MemoryModel {
    let store: MemoryStore
    private(set) var facts: [MemoryFact] = []
    /// Said when the memory file can't be read or written.
    private(set) var problem: String?
    /// The subject on screen; nil shows all of them.
    var subject: String?
    /// The last facts removed here, for Undo.
    private(set) var forgotten: [MemoryFact] = []
    @ObservationIgnored private var observer: (any NSObjectProtocol)?

    init(store: MemoryStore) {
        self.store = store
        reload()
        // Models keep facts from other threads; the page follows.
        observer = NotificationCenter.default.addObserver(forName: MemoryStore.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    var subjects: [(name: String, count: Int)] { MemoryStore.subjects(of: facts) }

    func reload() {
        attempt {
            facts = try store.facts()
            if let subject, !facts.contains(where: { $0.subject == subject }) { self.subject = nil }
        }
    }

    /// Runs a change and says what went wrong, if anything did. True when it worked.
    @discardableResult
    private func attempt(_ work: () throws -> Void) -> Bool {
        do {
            try work()
            problem = nil
            return true
        } catch {
            problem = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func add(_ text: String, subject: String) -> Bool {
        attempt {
            try store.add(text, subject: subject, source: MemorySource(.person))
            facts = try store.facts()
        }
    }

    @discardableResult
    func change(_ id: UUID, text: String, subject: String) -> Bool {
        attempt {
            try store.update(id, text: text, subject: subject, byPerson: true)
            reload()
        }
    }

    func forget(_ ids: Set<UUID>) {
        attempt {
            forgotten = try store.forget(ids)
            reload()
        }
    }

    func undoForget() {
        attempt {
            try store.restore(forgotten)
            forgotten = []
            reload()
        }
    }

    func dismissUndo() { forgotten = [] }

    func rename(_ old: String, to new: String) {
        let wasOpen = subject == old
        attempt {
            try store.renameSubject(old, to: new)
            facts = try store.facts()
            if wasOpen { subject = facts.first { MemoryText.key($0.subject) == MemoryText.key(new) }?.subject }
        }
    }

    func keep(_ suggestions: [MemorySuggestion], read: [String: String]) -> Bool {
        attempt {
            for s in suggestions { try store.add(s.text, subject: s.subject, source: s.source) }
            try store.markRead(read)
            reload()
        }
    }

    #if DEBUG
    /// Made-up facts for screenshots and scripted runs.
    func addSamples() {
        let samples: [(String, String, MemorySource)] = [
            ("Sister is Anne; she lives in Lyon.", "People", MemorySource(.chat, title: "Claude", quote: "my sister Anne is visiting from Lyon")),
            ("Marc runs the design side of the studio.", "People", MemorySource(.meeting, title: "Weekly studio sync")),
            ("Allergic to peanuts.", "Health", MemorySource(.person)),
            ("Runs on Tuesday and Thursday mornings.", "Health", MemorySource(.chat, title: "Claude", quote: "I run Tuesdays and Thursdays before work")),
            ("Prefers mornings for deep work and calls after 2 pm.", "Preferences", MemorySource(.chat, title: "Claude")),
            ("Likes short answers with the decision first.", "Preferences", MemorySource(.person)),
            ("The garden app launches on March 15, 2027.", "Work", MemorySource(.project, title: "Garden app")),
            ("Charges by project, never by the hour.", "Work", MemorySource(.project, title: "Studio notes")),
            ("Wants to speak Japanese well enough for the Kyoto trip.", "Goals", MemorySource(.chat, title: "Claude")),
        ]
        for (text, subject, source) in samples { attempt { try store.add(text, subject: subject, source: source) } }
        if let id = facts.first(where: { $0.text.hasPrefix("The garden app") })?.id {
            attempt { try store.update(id, text: "The garden app launches on April 2, 2027.", byPerson: false) }
        }
        reload()
    }
    #endif
}
