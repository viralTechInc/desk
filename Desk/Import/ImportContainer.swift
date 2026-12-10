import Foundation
#if canImport(Compression)
import Compression
#endif

/// A set of files to import from: an export's .zip, a folder, or a single file. Paths are
/// relative, with "/" between folders.
protocol ImportContainer: Sendable {
    /// What the person chose, for messages ("data-2026-12-01.zip").
    var displayName: String { get }
    var paths: [String] { get }
    func data(at path: String) throws -> Data
    func modificationDate(at path: String) -> Date?
}

extension ImportContainer {
    func modificationDate(at path: String) -> Date? { nil }

    /// Paths worth looking at: no macOS resource forks, no hidden files.
    var visiblePaths: [String] {
        paths.filter { path in
            !path.split(separator: "/").contains { $0.hasPrefix(".") || $0 == "__MACOSX" }
        }
    }

}

/// Opens whatever the person chose: folders, .zip files, or any other files.
enum ImportContainers {
    static func open(_ url: URL) throws -> any ImportContainer {
        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        if isDirectory.boolValue {
            // A folder of downloaded export parts: each .zip inside is opened too.
            let folder = DirectoryContainer(root: url)
            let zips = folder.visiblePaths.filter { ($0 as NSString).pathExtension.lowercased() == "zip" }
            guard !zips.isEmpty else { return folder }
            var parts: [any ImportContainer] = [folder]
            for zip in zips { parts.append(try ZipContainer(url: url.appendingPathComponent(zip))) }
            return CombinedContainer(displayName: url.lastPathComponent, parts: parts)
        }
        if url.pathExtension.lowercased() == "zip" { return try ZipContainer(url: url) }
        return SingleFileContainer(url: url)
    }

    /// Everything chosen, as one container, so an export split into several zips
    /// (conversations, projects, memories…) is read as the one export it is.
    static func open(_ urls: [URL]) throws -> any ImportContainer {
        let parts = try urls.map { try open($0) }
        if parts.count == 1, let only = parts.first { return only }
        return CombinedContainer(displayName: urls.first?.deletingLastPathComponent().lastPathComponent ?? "Import", parts: parts)
    }
}

/// Several containers seen as one: each part's paths sit under its own name. Zip files are
/// left out of the listing, since their contents are parts of their own.
struct CombinedContainer: ImportContainer {
    let displayName: String
    let parts: [any ImportContainer]
    let paths: [String]
    private let index: [String: (part: Int, path: String)]

    init(displayName: String, parts: [any ImportContainer]) {
        self.displayName = displayName
        self.parts = parts
        var index: [String: (part: Int, path: String)] = [:]
        var paths: [String] = []
        var used = Set<String>()
        for (i, part) in parts.enumerated() {
            var prefix = part.displayName
            var n = 2
            while !used.insert(prefix).inserted { prefix = "\(part.displayName) \(n)"; n += 1 }
            for path in part.paths where (path as NSString).pathExtension.lowercased() != "zip" {
                let combined = prefix + "/" + path
                index[combined] = (i, path)
                paths.append(combined)
            }
        }
        self.paths = paths
        self.index = index
    }

    func data(at path: String) throws -> Data {
        guard let entry = index[path] else { throw CocoaError(.fileNoSuchFile) }
        return try parts[entry.part].data(at: entry.path)
    }

    func modificationDate(at path: String) -> Date? {
        guard let entry = index[path] else { return nil }
        return parts[entry.part].modificationDate(at: entry.path)
    }
}

struct DirectoryContainer: ImportContainer {
    let root: URL
    let paths: [String]
    var displayName: String { root.lastPathComponent }

    init(root: URL) {
        self.root = root.standardizedFileURL
        var found: [String] = []
        let base = self.root.path.hasSuffix("/") ? self.root.path : self.root.path + "/"
        if let walker = FileManager.default.enumerator(at: self.root, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let url as URL in walker {
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
                let full = url.standardizedFileURL.path
                if full.hasPrefix(base) { found.append(String(full.dropFirst(base.count))) }
            }
        }
        paths = found.sorted()
    }

    func data(at path: String) throws -> Data {
        try Data(contentsOf: root.appendingPathComponent(path), options: .mappedIfSafe)
    }

    func modificationDate(at path: String) -> Date? {
        try? root.appendingPathComponent(path).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }
}

struct SingleFileContainer: ImportContainer {
    let url: URL
    var displayName: String { url.lastPathComponent }
    var paths: [String] { [url.lastPathComponent] }

    func data(at path: String) throws -> Data { try Data(contentsOf: url, options: .mappedIfSafe) }

    func modificationDate(at path: String) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }
}

/// A read-only zip reader: the central directory, stored and deflated entries, and Zip64
/// (exports with many pictures pass 4 GB). Enough for the archives Claude and ChatGPT send.
struct ZipContainer: ImportContainer {
    struct Entry: Sendable {
        var method: UInt16
        var compressedSize: UInt64
        var uncompressedSize: UInt64
        var localHeaderOffset: UInt64
        var modified: Date?
    }

    let displayName: String
    let archive: Data
    let entries: [String: Entry]
    let paths: [String]

    init(url: URL) throws {
        try self.init(data: Data(contentsOf: url, options: .alwaysMapped), name: url.lastPathComponent)
    }

    init(data: Data, name: String) throws {
        displayName = name
        archive = data
        let bad = LifeImportError.unreadableArchive(name)
        let r = ByteReader(data: data)

        // End of central directory: 22 bytes plus a comment of up to 64 KB, at the very end.
        guard data.count >= 22 else { throw bad }
        var eocd: Int?
        var i = data.count - 22
        let lowest = max(0, data.count - 22 - 65_535)
        while i >= lowest {
            if r.u32(i) == 0x0605_4b50 { eocd = i; break }
            i -= 1
        }
        guard let eocd else { throw bad }
        var count = UInt64(r.u16(eocd + 10))
        var directorySize = UInt64(r.u32(eocd + 12))
        var directoryOffset = UInt64(r.u32(eocd + 16))

        // Zip64: a locator sits just before the classic record and points at the bigger one.
        if eocd >= 20, r.u32(eocd - 20) == 0x0706_4b50 {
            let zip64 = Int(r.u64(eocd - 20 + 8))
            guard zip64 >= 0, zip64 + 56 <= data.count, r.u32(zip64) == 0x0606_4b50 else { throw bad }
            count = r.u64(zip64 + 32)
            directorySize = r.u64(zip64 + 40)
            directoryOffset = r.u64(zip64 + 48)
        }
        guard directoryOffset + directorySize <= UInt64(data.count) else { throw bad }

        var entries: [String: Entry] = [:]
        var order: [String] = []
        var p = Int(directoryOffset)
        for _ in 0..<count {
            guard p + 46 <= data.count, r.u32(p) == 0x0201_4b50 else { throw bad }
            let flags = r.u16(p + 8)
            let method = r.u16(p + 10)
            let time = r.u16(p + 12)
            let date = r.u16(p + 14)
            var compressed = UInt64(r.u32(p + 20))
            var uncompressed = UInt64(r.u32(p + 24))
            let nameLength = Int(r.u16(p + 28))
            let extraLength = Int(r.u16(p + 30))
            let commentLength = Int(r.u16(p + 32))
            var offset = UInt64(r.u32(p + 42))
            guard p + 46 + nameLength + extraLength <= data.count else { throw bad }
            let nameBytes = data.subdata(in: (data.startIndex + p + 46)..<(data.startIndex + p + 46 + nameLength))
            // Bit 11: UTF-8 names. Older tools write the DOS code page; Latin-1 keeps them readable.
            let name = (flags & 0x0800 != 0 ? String(data: nameBytes, encoding: .utf8) : nil)
                ?? String(data: nameBytes, encoding: .utf8)
                ?? String(data: nameBytes, encoding: .isoLatin1) ?? ""

            // The Zip64 extra field holds, in order, only the values that overflowed.
            var e = p + 46 + nameLength
            let extraEnd = e + extraLength
            while e + 4 <= extraEnd {
                let id = r.u16(e)
                let size = Int(r.u16(e + 2))
                if id == 0x0001 {
                    var q = e + 4
                    if uncompressed == 0xFFFF_FFFF, q + 8 <= e + 4 + size { uncompressed = r.u64(q); q += 8 }
                    if compressed == 0xFFFF_FFFF, q + 8 <= e + 4 + size { compressed = r.u64(q); q += 8 }
                    if offset == 0xFFFF_FFFF, q + 8 <= e + 4 + size { offset = r.u64(q) }
                }
                e += 4 + size
            }

            if !name.hasSuffix("/") && !name.isEmpty {
                entries[name] = Entry(method: method, compressedSize: compressed, uncompressedSize: uncompressed,
                                      localHeaderOffset: offset, modified: Self.dosDate(date: date, time: time))
                order.append(name)
            }
            p += 46 + nameLength + extraLength + commentLength
        }
        self.entries = entries
        self.paths = order
    }

    func modificationDate(at path: String) -> Date? { entries[path]?.modified }

    func data(at path: String) throws -> Data {
        guard let entry = entries[path] else { throw CocoaError(.fileNoSuchFile) }
        let r = ByteReader(data: archive)
        let header = Int(entry.localHeaderOffset)
        guard header + 30 <= archive.count, r.u32(header) == 0x0403_4b50 else { throw LifeImportError.unreadableArchive(displayName) }
        let start = header + 30 + Int(r.u16(header + 26)) + Int(r.u16(header + 28))
        let end = start + Int(entry.compressedSize)
        guard end <= archive.count else { throw LifeImportError.unreadableArchive(displayName) }
        let raw = archive.subdata(in: (archive.startIndex + start)..<(archive.startIndex + end))
        switch entry.method {
        case 0:
            return raw
        case 8:
            return try Self.inflate(raw, expectedSize: Int(entry.uncompressedSize), name: path)
        default:
            throw LifeImportError.unsupportedCompression(path)
        }
    }

    /// Raw DEFLATE (what zip uses; Apple's "ZLIB" algorithm is exactly that, without a header).
    static func inflate(_ data: Data, expectedSize: Int, name: String) throws -> Data {
        #if canImport(Compression)
        if expectedSize == 0 { return Data() }
        var output = Data(count: expectedSize)
        let written = output.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) -> Int in
            data.withUnsafeBytes { (src: UnsafeRawBufferPointer) -> Int in
                guard let d = dst.bindMemory(to: UInt8.self).baseAddress,
                      let s = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(d, expectedSize, s, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == expectedSize else { throw LifeImportError.unsupportedCompression(name) }
        return output
        #else
        throw LifeImportError.unsupportedCompression(name)
        #endif
    }

    /// MS-DOS date and time, as zip stores them (local time, two-second steps).
    static func dosDate(date: UInt16, time: UInt16) -> Date? {
        var c = DateComponents()
        c.year = 1980 + Int(date >> 9)
        c.month = Int((date >> 5) & 0x0F)
        c.day = Int(date & 0x1F)
        c.hour = Int(time >> 11)
        c.minute = Int((time >> 5) & 0x3F)
        c.second = Int(time & 0x1F) * 2
        guard let m = c.month, (1...12).contains(m), let d = c.day, d >= 1 else { return nil }
        return Calendar(identifier: .gregorian).date(from: c)
    }
}

/// Little-endian integers at byte offsets of a `Data` (which may be a slice).
private struct ByteReader {
    let data: Data

    func byte(_ i: Int) -> UInt8 { data[data.startIndex + i] }
    func u16(_ i: Int) -> UInt16 { UInt16(byte(i)) | UInt16(byte(i + 1)) << 8 }
    func u32(_ i: Int) -> UInt32 { UInt32(u16(i)) | UInt32(u16(i + 2)) << 16 }
    func u64(_ i: Int) -> UInt64 { UInt64(u32(i)) | UInt64(u32(i + 4)) << 32 }
}
