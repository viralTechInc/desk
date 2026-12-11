import Foundation

/// What running a tool can do to the person's data, which decides whether it needs a yes.
public enum ToolEffect: String, Sendable, Hashable, Codable {
    /// Only reads.
    case read
    /// Adds or changes things; can be undone (a note appended, a folder made, a file moved).
    case write
    /// Removes or overwrites things.
    case destructive
}

/// What a tool gives back to the model.
public struct ToolOutput: Sendable, Hashable {
    public var text: String
    public var images: [ImageInput]

    public init(_ text: String, images: [ImageInput] = []) {
        self.text = text
        self.images = images
    }

    public static func json(_ value: JSONValue) -> ToolOutput { ToolOutput(value.jsonString()) }
}

/// A tool's own failure, said to the model so it can correct itself (a missing argument, a
/// path that does not exist). Other errors are reported the same way with their description.
public struct ToolFailure: Error, Sendable, Equatable, LocalizedError {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// The arguments the model passed, with readers that turn mistakes into clear failures.
public struct ToolArguments: Sendable {
    public let raw: JSONValue

    public init(_ raw: JSONValue) { self.raw = raw }

    public func string(_ key: String) -> String? {
        guard let value = raw[key], value != .null else { return nil }
        return value.stringValue
    }

    public func require(_ key: String) throws -> String {
        guard let s = string(key), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ToolFailure("“\(key)” is required.")
        }
        return s
    }

    public func int(_ key: String) -> Int? { raw[key]?.intValue }
    public func bool(_ key: String) -> Bool? { raw[key]?.boolValue }

    public func strings(_ key: String) -> [String]? {
        guard let value = raw[key] else { return nil }
        if let list = value.arrayValue { return list.compactMap(\.stringValue) }
        if let s = value.stringValue { return [s] }
        return nil
    }
}

public protocol HarnessTool: Sendable {
    var spec: ToolSpec { get }
    var effect: ToolEffect { get }
    func run(_ arguments: ToolArguments) async throws -> ToolOutput
}

/// A tool made from a closure: the usual way to define one.
public struct FunctionTool: HarnessTool {
    public let spec: ToolSpec
    public let effect: ToolEffect
    let body: @Sendable (ToolArguments) async throws -> ToolOutput

    public init(name: String, description: String, effect: ToolEffect, schema: JSONValue,
                run: @escaping @Sendable (ToolArguments) async throws -> ToolOutput) {
        self.spec = ToolSpec(name: name, description: description, inputSchema: schema)
        self.effect = effect
        self.body = run
    }

    public func run(_ arguments: ToolArguments) async throws -> ToolOutput {
        try await body(arguments)
    }
}

/// Small helpers for writing JSON Schemas by hand.
public enum ToolSchema {
    public struct Property: Sendable {
        public var name: String
        public var schema: JSONValue
        public var required: Bool

        public static func string(_ name: String, _ description: String, required: Bool = false) -> Property {
            Property(name: name, schema: ["type": "string", "description": .string(description)], required: required)
        }
        public static func integer(_ name: String, _ description: String, required: Bool = false) -> Property {
            Property(name: name, schema: ["type": "integer", "description": .string(description)], required: required)
        }
        public static func boolean(_ name: String, _ description: String, required: Bool = false) -> Property {
            Property(name: name, schema: ["type": "boolean", "description": .string(description)], required: required)
        }
        public static func strings(_ name: String, _ description: String, required: Bool = false) -> Property {
            Property(name: name, schema: ["type": "array", "items": ["type": "string"], "description": .string(description)], required: required)
        }
        public static func oneOf(_ name: String, _ values: [String], _ description: String, required: Bool = false) -> Property {
            Property(name: name, schema: ["type": "string", "enum": .array(values.map(JSONValue.string)), "description": .string(description)], required: required)
        }
    }

    public static func object(_ properties: [Property]) -> JSONValue {
        var props: [String: JSONValue] = [:]
        for p in properties { props[p.name] = p.schema }
        return [
            "type": "object",
            "properties": .object(props),
            "required": .array(properties.filter(\.required).map { .string($0.name) }),
            "additionalProperties": false,
        ]
    }
}

/// The tools one session offers, by name.
public struct ToolRegistry: Sendable {
    public private(set) var tools: [any HarnessTool]

    public init(_ tools: [any HarnessTool] = []) { self.tools = tools }

    public mutating func add(_ more: [any HarnessTool]) { tools += more }

    public func tool(named name: String) -> (any HarnessTool)? { tools.first { $0.spec.name == name } }

    /// Sorted by name so the request's tool list is the same bytes every turn (prompt caching).
    public var specs: [ToolSpec] { tools.map(\.spec).sorted { $0.name < $1.name } }

    /// Only the tools that change nothing.
    public var readOnly: ToolRegistry { ToolRegistry(tools.filter { $0.effect == .read }) }
}
