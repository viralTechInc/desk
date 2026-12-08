import Foundation

// desk-mcp: the Desk planner for AI assistants.
//
//   desk-mcp                      serve MCP over stdin/stdout (what an AI client launches)
//   desk-mcp --read-only          the same, without the tools that change anything
//   desk-mcp setup <folder>       remember the folder Desk syncs through
//   desk-mcp status               what it sees in that folder
//   desk-mcp tools                list the tools
//   desk-mcp call <tool> [json]   run one tool and print its result
//
// Environment: DESK_SYNC_FOLDER (the sync folder, instead of `setup`), DESK_MCP_HOME (where
// the tool keeps its own files), DESK_MCP_READ_ONLY=1, DESK_MCP_NAME (how it is named in
// Desk's device list; "Desk AI" by default).

@main
@MainActor
enum Server {
    static let version = "1.0.0"
    static var readOnly = false
    static var paths = Paths.resolve()

    static var tools: [Tool] { readOnly ? ReadTools.all : ReadTools.all + EditTools.all }

    static let instructions = """
        Desk is the user's personal planner (Mac and iPhone). These tools read and change it through its sync folder; an edit shows up in the apps within seconds.
        Call desk_overview first: it gives today's date and what exists. Dates are yyyy-mm-dd, times 24-hour.
        A day has top priorities, a brain dump (free text), tasks, an Every day checklist and time blocks. A week has intentions, a brain dump, tasks and a review. Projects have notes and tasks.
        Read before you write. Tools that take “priorities”, “brain_dump” or “notes” replace the whole text; prefer the add_to_… forms to add.
        Ask the user before deleting anything, and before changing a whole routine rather than one day. Say what you changed. Every edit returns an edit_id that desk_undo_edit takes back.
        Calendar events, mail and meeting transcripts are not in here.
        """

    static func main() {
        var args = Array(CommandLine.arguments.dropFirst())
        let env = ProcessInfo.processInfo.environment
        readOnly = ["1", "true", "yes"].contains((env["DESK_MCP_READ_ONLY"] ?? "").lowercased())
        if let i = args.firstIndex(of: "--read-only") {
            readOnly = true
            args.remove(at: i)
        }
        switch args.first {
        case nil, "serve": serve()
        case "setup": setup(Array(args.dropFirst()))
        case "status": printResult(call("desk_overview", [:]))
        case "tools": for tool in tools { print("\(tool.name)\n    \(tool.description)") }
        case "call":
            guard args.count >= 2 else { fail("usage: desk-mcp call <tool> ['{\"json\": \"arguments\"}']") }
            var arguments: JSON = [:]
            if args.count >= 3 {
                guard let parsed = try? JSONSerialization.jsonObject(with: Data(args[2].utf8)) as? JSON else { fail("The arguments are not a JSON object.") }
                arguments = parsed
            }
            printResult(call(args[1], arguments))
        case "--version", "version": print("desk-mcp \(version)")
        default:
            print("usage: desk-mcp [--read-only] [serve | setup <folder> | status | tools | call <tool> [json]]")
            exit(args.first == "help" || args.first == "--help" ? 0 : 2)
        }
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }

    static func printResult(_ result: (text: String, isError: Bool)) {
        if result.isError { fail(result.text) }
        print(result.text)
    }

    // MARK: Setup

    static func setup(_ args: [String]) {
        guard let given = args.first else { fail("usage: desk-mcp setup <the folder chosen in Desk under Settings → Sharing → Sync my devices>") }
        let folder = URL(fileURLWithPath: (given as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            fail("\(folder.path) is not a folder.")
        }
        do { try paths.saveConfig(folder: folder) } catch { fail("Couldn’t save the setting: \(error.localizedDescription)") }
        paths = Paths(home: paths.home, folder: folder)
        print("Sync folder: \(folder.path)")
        do {
            try Planner.read(paths) { session in
                if session.peers.isEmpty {
                    print("No Desk device has a file there yet. Turn on Sync my devices in Desk and choose this folder.")
                } else {
                    for peer in session.peers { print("  \(peer.deviceName): \(peer.document.summary)") }
                }
                if let warning = session.warning, !session.peers.isEmpty { print(warning) }
            }
        } catch {
            fail("\(error)")
        }
    }

    // MARK: Running a tool

    static func text(_ json: JSON) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    static func call(_ name: String, _ arguments: JSON) -> (text: String, isError: Bool) {
        guard let tool = tools.first(where: { $0.name == name }) else {
            let hidden = readOnly && EditTools.all.contains { $0.name == name }
            return (hidden ? "This Desk connection is read-only, so \(name) is not available." : "There is no tool named \(name).", true)
        }
        let args = Args(raw: arguments)
        if let unknown = arguments.keys.sorted().first(where: { tool.properties[$0] == nil }) {
            return ("\(name) has no “\(unknown)”. It takes: \(tool.properties.keys.sorted().joined(separator: ", ")).", true)
        }
        do {
            var result: JSON
            var warning: String?
            if tool.kind == .read {
                result = try Planner.read(paths) { session in
                    warning = session.warning
                    return try tool.run(args, session)
                }
            } else {
                let done = try Planner.edit(paths, tool: name) { session in
                    warning = session.warning
                    return try tool.run(args, session)
                }
                result = done.result
                if let entry = done.entry {
                    result["edit_id"] = entry.id
                    result["saved"] = entry.summary
                } else {
                    result["saved"] = "Nothing changed: the planner already had it that way."
                }
            }
            if let warning { result["warning"] = warning }
            return (text(result), false)
        } catch let error as ToolError {
            return (error.description, true)
        } catch {
            return (error.localizedDescription, true)
        }
    }

    // MARK: MCP over stdio

    static let protocols = ["2025-06-18", "2025-03-26", "2024-11-05"]

    static func send(_ message: JSON) {
        guard var data = try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes]) else { return }
        data.append(0x0A)
        FileHandle.standardOutput.write(data)
    }

    static func serve() {
        while let line = readLine(strippingNewline: true) {
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            guard let message = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? JSON else {
                send(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"] as JSON])
                continue
            }
            // A message without an id is a notification: nothing is sent back.
            guard let id = message["id"], !(id is NSNull), let method = message["method"] as? String else { continue }
            let params = message["params"] as? JSON ?? [:]
            func reply(_ result: JSON) { send(["jsonrpc": "2.0", "id": id, "result": result]) }
            switch method {
            case "initialize":
                let asked = params["protocolVersion"] as? String ?? ""
                reply([
                    "protocolVersion": protocols.contains(asked) ? asked : protocols[0],
                    "capabilities": ["tools": ["listChanged": false] as JSON] as JSON,
                    "serverInfo": ["name": "desk", "title": "Desk planner", "version": version] as JSON,
                    "instructions": instructions,
                ])
            case "ping":
                reply([:])
            case "tools/list":
                reply(["tools": tools.map(\.listing)])
            case "tools/call":
                let result = call(params["name"] as? String ?? "", params["arguments"] as? JSON ?? [:])
                reply(["content": [["type": "text", "text": result.text] as JSON], "isError": result.isError])
            case "resources/list":
                reply(["resources": [JSON]()])
            case "prompts/list":
                reply(["prompts": [JSON]()])
            default:
                send(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found: \(method)"] as JSON])
            }
        }
    }
}
