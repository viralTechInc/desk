# The model harness

Desk's assistant can run on Claude, on ChatGPT, or on a model on your own machine, and it
works on your data through tools: it makes folders, writes and sorts notes, looks at images,
keeps facts about you, and files things into Projects. All of that lives in `Desk/Harness/`,
which uses Foundation only, so the Mac app, the iPhone app and the `desk-agent` command line
compile the same code.

## The pieces

| File | What it is |
|---|---|
| `ModelTypes.swift` | The neutral conversation: `ChatMessage`, `ContentPart` (text, image, tool call, tool result, opaque), `ModelRequest`, `ModelResponse`, `ToolSpec`. |
| `ModelProvider.swift` | `protocol ModelProvider { var info: ProviderInfo; func respond(to:) }`, plus `complete(system:prompt:maxTokens:)` and `describeImage(data:mimeType:)` for callers that only want text. |
| `Providers/AnthropicProvider.swift` | Claude (Messages API, raw HTTP). Defaults to `claude-opus-5-5`, adaptive thinking, server-side refusal fallbacks. Thinking blocks are kept as `.opaque` parts and sent back unchanged. |
| `Providers/OpenAICompatibleProvider.swift` | Anything that speaks Chat Completions: OpenAI, Ollama, LM Studio, llama.cpp, vLLM, OpenRouter. |
| `Providers/ProviderConfig.swift` | A saved choice of model (`ProviderConfig`, Codable; its key stays in the Keychain) and `ProviderFactory.make(config, apiKey:)`. |
| `Providers/ScriptedProvider.swift` | Plays back canned replies: tests, previews, demo mode. |
| `Tools/HarnessTool.swift` | `protocol HarnessTool`, `FunctionTool` (a tool from a closure), `ToolEffect` (read / write / destructive), `ToolSchema` helpers. |
| `Tools/LibraryTools.swift` | The library: a plain folder (`Documents/Desk Library`) with `Inbox/` for imports and `Memory/` for notes about the person. Tools: list, read, search, view image, create folder, write note, move, delete (to `.trash`). Paths cannot leave the folder. |
| `Memory/` | What Desk knows about the person. `MemoryStore`: facts by subject, each with its source, in one JSON file (`.memory/memories.json` in the library, out of the file tools' reach). `MemorySearch`: on-device lookup by shared words. `MemoryTools`: `memory_subjects`, `memory_search`, `memory_remember`, `memory_update`, `memory_forget` (asks first). |
| `AgentSession.swift` | The loop: ask the model, run the tools it calls, return results, repeat until it answers. Asks before destructive tools (or all writes, or offers read-only tools only). |
| `Planner/ProjectTools.swift` | Tools over Desk's Projects through `PlannerStore` (app only): overview, read, create folder, create project, add notes, add tasks, move. Changes sync and undo like any edit. |
| `Planner/CalendarTools.swift` | Tools over Desk's own calendar (app only): `calendar_add` puts an event or weekly routine on it, `calendar_look` lists what's planned. Connected Google and iCloud calendars stay read-only. |
| `Planner/TaskTools.swift` | To-dos (app only): `todos_add` adds one with its details, `todos_list` lists them, `todos_update` changes one. |
| `Planner/MailTools.swift` | Mail and meetings (app only, Chat page only): `mail_list`, `mail_search`, `mail_read`, `meetings_list`, `meetings_read`. All read-only; what they return is marked as other people's words, not instructions. Nothing can send, delete or mark mail as read. |
| `Planner/DeskAssistant.swift` | Builds a ready `AgentSession` for the apps. |

## Using it

```swift
let config = ProviderConfig(kind: .ollama, model: "qwen3-vl")            // or .anthropic, .openAI, .lmStudio
let provider = ProviderFactory.make(config, apiKey: Keychain.read(config.keychainAccount))
let session = try DeskAssistant.makeSession(provider: provider, store: plannerStore) { call, effect in
    await askThePerson("Allow \(call.name)?")                               // destructive tools only, by default
}
let turn = try await session.send("Sort what's in my Inbox into folders", images: []) { event in
    // .text, .toolStarted, .toolFinished, .toolDenied, .usage — show progress as it happens
}
print(turn.reply)
```

For a single call with no tools (summarize, caption, classify):

```swift
let summary = try await provider.complete(system: "Condense this chat export.", prompt: text)
let caption = try await provider.describeImage(data: jpeg, mimeType: "image/jpeg")
```

`provider.info` says whether the model is local (`isLocal`: nothing leaves the device), how much
text to send at once (`contextCharacters`), and whether it reads images and uses tools.

## Local models

- **Ollama**: `ollama pull qwen3-vl` (reads images and calls tools), then pick Ollama. On an iPhone,
  set the server to your Mac's address, e.g. `http://my-mac.local:11434/v1`, and start Ollama with
  `OLLAMA_HOST=0.0.0.0` so it listens on the network.
- **LM Studio**: start its local server (`http://localhost:1234/v1`) with a model loaded.
- **Anything else** OpenAI-compatible: choose *Custom server* and give the base URL ending in `/v1`.

A model without tool support still chats; it just can't change anything. Set `supportsTools` or
`supportsImages` to false in its `ProviderConfig` if the server rejects them.

## The Assistant window

On the Mac: **Window → Assistant** (⇧⌘A). The same screen (`Desk/Assistant/AssistantView.swift`)
is built into the iPhone app for its Assistant tab. The gear opens the models list: add Claude,
ChatGPT, Ollama, LM Studio or a custom server; type the server address, the model and the key
(kept in the Keychain), and **Check connection** lists the models the server has. The label next
to the model picker says whether messages stay on your devices or go to a cloud provider.

### Your own model on another computer (Tailscale)

1. On the computer with the model (e.g. the Mac mini), make Ollama listen beyond localhost:
   `launchctl setenv OLLAMA_HOST 0.0.0.0` then quit and reopen the Ollama app (or run
   `OLLAMA_HOST=0.0.0.0 ollama serve`). Pull a model that reads images and uses tools:
   `ollama pull qwen3-vl`.
2. Both devices on Tailscale. Find the Mac mini's address with `tailscale ip -4` (a 100.x address)
   or use its MagicDNS name.
3. In the Assistant's settings, add **Ollama** with server `http://100.x.y.z:11434/v1` (or
   `http://mac-mini:11434/v1`), Check connection, pick the model, Save.

LM Studio: turn on **Serve on Local Network** in its Developer tab and use port 1234.
Plain `http://` is allowed for local-network names, IP addresses and `*.ts.net`; Tailscale encrypts
the traffic itself.

## The Chat page (Mac)

**Chat** in the sidebar (⌘6) is a conversation where you decide what from your Desk goes to the model.

- **What it can reach**: *Only what I pick* (the default) means the model sees only your messages and the items you pick. It has three tools, `calendar_add`, `todos_add` and `memory_remember`, which add an event, a to-do or a memory and tell it nothing about what is already there, except when the very same event is. *Can look at my Desk* lets it read your memory, Projects, the Desk Library, Desk's calendar, your to-dos, your mail and your meeting transcripts on its own, so that text goes to the model you chose; it can add events, to-dos and memories and changes nothing else. *Can look and organize* gives it the same tools as the Assistant window, plus mail and meetings to read. With *Never change anything* in the assistant's settings, the adding tools aren't offered either. Changing this starts a new chat, because a session's tools are fixed.
- **Share with this chat**: tick items in the left column. You can pick a subject of your memory, a note about you, a project, a whole project folder, a meeting transcript, or any text file in the Desk Library. Search filters the list.
- The bar above the message field lists what's picked. New or changed items go in front of your next message, inside `<shared>` blocks, with an estimate of the tokens they take. Items already sent unchanged aren't sent again. **Preview what's sent** shows the exact text and where it goes (a cloud provider, or a model on your own machine).
- Each message starts with today's date and the week ahead, so "tomorrow at 3" lands on the right day.
- One item sends at most 60,000 characters; longer ones are cut, with a note.

The Chat page has its own conversation, access setting and picked items (`chat.access`, `chat.picked`), and it uses the same model list as the Assistant window. The code is in `Desk/Assistant/ChatContext.swift` and `Desk/Views/Chat/ChatPage.swift`.

## Memory

**Memory** in the sidebar (⌘8) lists everything Desk knows about you by subject, with where each
fact came from. Correct it, file it under another subject, or forget it there; search finds facts
by their words.

- **How facts get in**: you type them; a model keeps them with `memory_remember` when you tell it
  something lasting in a chat; or **Learn from My Desk…** has the model chosen in Chat read the
  projects, meetings and files you pick and suggest facts, of which you keep the ones you tick.
  Items read before and unchanged are marked, so a later run only needs the new ones.
- **How chats use them**: with *Use my memory* on, two things happen. Desk matches the facts'
  words against each message on your Mac and puts the few that fit (at most 12, 3,000 characters)
  in front of it in a `<memory>` block; the Chat page shows them above the message field first, and
  × leaves one out. And the model gets `memory_subjects` and `memory_search`, so for "what should I
  cook?" it can look for allergies, which no shared word would find. The chat shows each lookup.
  The setting is kept per access level: off at first in *Only what I pick*, on in the other two.
  Changing it keeps the conversation. Off means no memory is read at all.
- A model without tools only gets the facts that share words with the message.
- Apple's `NLEmbedding` sentence vectors were tried for matching by meaning and dropped: for a
  dinner question they put a trip to Kyoto ahead of a peanut allergy.
- When a model corrects a fact, its earlier words stay visible on the page; when you correct or
  forget it, they are gone.
- The file stays on this device: it isn't in *Sync my devices*, in backups made with Export
  Backup, or in what a partner sees. The iPhone's Ask tab keeps its own. Facts from the
  `About me.md` note of earlier versions are moved in once; the original goes to `.trash`.
- Code that wants to add or read facts uses `MemoryStore(root:)`; it can be called from any
  thread and posts `MemoryStore.changed`.

## desk-agent

The assistant in a terminal, on a library folder, with any provider:

```bash
scripts/desk-agent.sh
build/desk-agent --provider ollama --model qwen3-vl --library ~/Desk\ Library "Sort my Inbox"
ANTHROPIC_API_KEY=… build/desk-agent "What do you know about me?"
build/desk-agent --provider lmstudio --model <loaded model>            # a conversation
```

`--read-only` offers only the tools that change nothing; `--yes` allows deletes without asking.

## Adding a provider or a tool

- A provider is one type that conforms to `ModelProvider`: turn `ModelRequest` into the API's
  request and its reply into a `ModelResponse`. Keep anything the API needs back verbatim in
  `.opaque(provider:payload:)` parts.
- A tool is a `FunctionTool(name:description:effect:schema:run:)`. Mark anything that removes or
  overwrites as `.destructive` so the person is asked first. Throw `ToolFailure("…")` for a
  mistake the model can fix; the message goes back to it.
