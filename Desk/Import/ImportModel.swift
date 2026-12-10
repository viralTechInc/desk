import Foundation

/// The model the life-data import talks to when it condenses and sorts what you bring in.
/// Deliberately tiny so any provider fits: Claude with your key today, and the model harness
/// (Claude, OpenAI-compatible servers, local models through Ollama or LM Studio) through a
/// one-file adapter. Foundation only, so the import core builds for the iPhone too.
protocol ImportLanguageModel: Sendable {
    /// Shown in the import sheet, e.g. "Claude" or "llama3.1 on this Mac".
    var name: String { get }
    /// True when nothing leaves the device.
    var isLocal: Bool { get }
    /// Roughly how much text (in characters) one request may carry, prompt included.
    var contextCharacters: Int { get }
    /// Whether `describeImage` works.
    var supportsImages: Bool { get }
    func complete(system: String, prompt: String, maxTokens: Int) async throws -> String
    /// A one- or two-sentence description of a picture.
    func describeImage(data: Data, mimeType: String) async throws -> String
}

extension ImportLanguageModel {
    var supportsImages: Bool { false }

    func describeImage(data: Data, mimeType: String) async throws -> String {
        throw LifeImportError.imagesUnsupported
    }
}

enum LifeImportError: LocalizedError, Sendable, Equatable {
    case imagesUnsupported
    case unreadableArchive(String)
    case unsupportedCompression(String)
    case nothingFound
    case cancelled

    var errorDescription: String? {
        switch self {
        case .imagesUnsupported: "This model can't look at pictures."
        case .unreadableArchive(let name): "“\(name)” isn't a zip file Desk can read."
        case .unsupportedCompression(let name): "“\(name)” is packed in a way Desk can't unpack. Unzip it in Finder and choose the folder instead."
        case .nothingFound: "Nothing to import was found. Choose a Claude or ChatGPT export (the .zip), a folder of notes, or pictures."
        case .cancelled: "The import was stopped."
        }
    }
}

/// Pulls the first JSON object out of a model reply (models wrap JSON in prose or code
/// fences) and decodes it; nil when there is none.
enum ModelJSON {
    static func decode<T: Decodable>(_ type: T.Type, from text: String) -> T? {
        guard let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}"), open < close else { return nil }
        guard let data = String(text[open...close]).data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
