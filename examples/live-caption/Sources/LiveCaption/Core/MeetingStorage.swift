import Foundation

/// On-disk layout of saved meetings:
/// `<root>/<folder id>/meta.json`, `segments.jsonl` and, after diarization,
/// `speakers.json`.
enum MeetingStorage {
    static let metaFileName = "meta.json"
    static let segmentsFileName = "segments.jsonl"
    static let speakersFileName = "speakers.json"
    static let draftRetention: TimeInterval = 7 * 24 * 60 * 60

    /// `~/Documents/Meetings`.
    static var defaultRoot: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Meetings", isDirectory: true)
    }

    static func metaURL(in folder: URL) -> URL {
        folder.appendingPathComponent(metaFileName)
    }

    static func segmentsURL(in folder: URL) -> URL {
        folder.appendingPathComponent(segmentsFileName)
    }

    static func speakersURL(in folder: URL) -> URL {
        folder.appendingPathComponent(speakersFileName)
    }

    /// Reads `speakers.json`; nil when the meeting was never diarized.
    static func readSpeakers(in folder: URL) -> MeetingSpeakers? {
        guard let data = try? Data(contentsOf: speakersURL(in: folder)) else { return nil }
        return try? MeetingCodec.decoder().decode(MeetingSpeakers.self, from: data)
    }

    /// Writes `speakers.json` atomically. Compact, unlike the pretty meta:
    /// an hour of meeting can hold a couple thousand turns.
    /// Callers write this *before* setting meta `diarization = .done`, so a
    /// crash in between leaves `pending` and the job reruns.
    static func writeSpeakers(_ speakers: MeetingSpeakers, to folder: URL) throws {
        try MeetingCodec.encoder().encode(speakers).write(to: speakersURL(in: folder), options: .atomic)
    }

    /// Writes `meta.json` atomically (temp file + rename), pretty-printed.
    static func writeMeta(_ meta: MeetingMeta, to folder: URL) throws {
        let encoder = MeetingCodec.encoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(meta).write(to: metaURL(in: folder), options: .atomic)
    }

    static func readMeta(in folder: URL) -> MeetingMeta? {
        guard let data = try? Data(contentsOf: metaURL(in: folder)) else { return nil }
        return try? MeetingCodec.decoder().decode(MeetingMeta.self, from: data)
    }

    /// All lines of `segments.jsonl`; a missing file reads as empty.
    static func readLines(in folder: URL) -> [MeetingLine] {
        guard let data = try? Data(contentsOf: segmentsURL(in: folder)) else { return [] }
        return MeetingCodec.decodeLines(data)
    }

    /// End of the last recorded line, in seconds since meeting start.
    static func lastOffset(of lines: [MeetingLine]) -> Double {
        lines.reduce(0) { latest, line in
            switch line {
            case .segment(let segment): max(latest, segment.t + segment.d)
            case .gap(let gap): max(latest, gap.gap + gap.d)
            }
        }
    }

    /// Default title, e.g. "Mon 21 Dec 09:30".
    static func defaultTitle(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "EEE d MMM HH:mm"
        return formatter.string(from: date)
    }
}
