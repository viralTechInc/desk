import AVFoundation

/// Each meeting's sound, kept on this Mac so the meeting can be transcribed again later (in
/// another language, or with a better speech model). One file per side: `me.caf` for the
/// microphone and `them.caf` for the call. Files live in Desk's Application Support folder,
/// under "Meeting Audio/<meeting id>", never in the database and never synced or shared.
///
/// While recording, the files sit in a folder named for the recording; once the meeting is
/// saved the folder is renamed to the meeting's id. CAF is used because a CAF file that was
/// cut off (Desk quit mid-meeting) still plays up to where it stopped.
enum MeetingAudio {
    static let fileExtension = "caf"

    static var root: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Desk", isDirectory: true)
            .appendingPathComponent("Meeting Audio", isDirectory: true)
    }

    static func folder(for id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    static func file(_ speaker: Speaker, in folder: URL) -> URL {
        folder.appendingPathComponent("\(speaker.rawValue).\(fileExtension)")
    }

    /// The sides that were recorded for this meeting, me first.
    static func tracks(for id: UUID) -> [(speaker: Speaker, url: URL)] {
        let folder = folder(for: id)
        return [Speaker.me, .them].compactMap { speaker in
            let url = file(speaker, in: folder)
            return FileManager.default.fileExists(atPath: url.path) ? (speaker, url) : nil
        }
    }

    static func hasAudio(_ id: UUID) -> Bool { !tracks(for: id).isEmpty }

    /// A recording's folder becomes the saved meeting's.
    static func adopt(recording: UUID, as meeting: UUID) {
        let from = folder(for: recording), to = folder(for: meeting)
        guard FileManager.default.fileExists(atPath: from.path) else { return }
        try? FileManager.default.removeItem(at: to)
        try? FileManager.default.moveItem(at: from, to: to)
    }

    static func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: folder(for: id))
    }

    /// Bytes on disk for one meeting, or for all of them.
    static func size(of id: UUID? = nil) -> Int64 {
        let dir = id.map(folder(for:)) ?? root
        guard let items = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in items {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    static func sizeText(of id: UUID? = nil) -> String {
        ByteCountFormatter.string(fromByteCount: size(of: id), countStyle: .file)
    }
}

/// Writes one side of a meeting to a compressed audio file as buffers come in (from audio
/// threads). Everything is mixed down to mono at 48 kHz, AAC at 64 kbit/s: about 30 MB an hour.
final class AudioTrackWriter: @unchecked Sendable {
    let url: URL
    private let lock = NSLock()
    private var file: AVAudioFile?
    private var failed = false
    private var converter: AVAudioConverter?
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!

    init(url: URL) { self.url = url }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard !failed, buffer.frameLength > 0 else { return }
        if file == nil {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC,
                                               AVSampleRateKey: format.sampleRate,
                                               AVNumberOfChannelsKey: 1,
                                               AVEncoderBitRateKey: 64_000]
                file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            } catch {
                failed = true
                return
            }
        }
        guard let converted = convert(buffer) else { return }
        do { try file?.write(from: converted) } catch { failed = true }
    }

    /// Finishes the file (releasing it writes the last of it out).
    func close() {
        lock.withLock { file = nil }
    }

    // Caller holds `lock`.
    private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if buffer.format == format { return buffer }
        if converter == nil || converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: format)
            converter?.downmix = true
            converter?.primeMethod = .none
        }
        guard let converter else { return nil }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        let feed = OneShotInput(buffer)
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if let next = feed.take() {
                inputStatus.pointee = .haveData
                return next
            }
            inputStatus.pointee = .noDataNow
            return nil
        }
        guard status != .error, out.frameLength > 0 else { return nil }
        return out
    }
}
