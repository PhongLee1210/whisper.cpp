import Foundation

/// Who was in a saved meeting, as persisted in `meta.json`.
struct ParticipantSnapshot: Codable, Equatable, Sendable {
    var id: String
    var displayName: String
}

/// Lifecycle of the diarization job for one meeting, in `meta.json`.
/// nil — or a missing key, for meetings saved before this field existed —
/// means never queued.
enum DiarizationState: String, Codable, Sendable {
    /// Queued after Stop or at launch; not started yet.
    case pending
    /// Running right now.
    case running
    /// `speakers.json` exists and is applied when the lines load.
    case done
    /// The job failed (model download, decode). Retry at next launch or by button.
    case failed
    /// The meeting has no `system.m4a`, so there is nothing to diarize.
    case noAudio
}

/// One saved meeting: written as `meta.json` inside the folder named `id`.
struct MeetingMeta: Codable, Equatable, Sendable {
    var schema: Int = 1
    /// Folder name, e.g. "2026-12-21_0930_a1b2".
    var id: String
    var title: String
    var startedAt: Date
    var endedAt: Date?
    var kept: Bool
    var interrupted: Bool
    var participants: [ParticipantSnapshot]
    var model: String
    /// Diarization job state; nil = old meeting, never queued.
    var diarization: DiarizationState? = nil
}

/// One finalized caption, times relative to `startedAt`.
struct SegmentLine: Codable, Equatable, Sendable {
    /// Seconds since meeting start.
    var t: Double
    /// Duration in seconds.
    var d: Double
    /// `Speaker` rawValue ("me" or "them").
    var ch: String
    var spk: String
    var text: String
}

/// A stretch of silence, relative to `startedAt`.
struct GapLine: Codable, Equatable, Sendable {
    /// Seconds since meeting start.
    var gap: Double
    /// Duration in seconds.
    var d: Double
}

enum MeetingLine: Equatable, Sendable {
    case segment(SegmentLine)
    case gap(GapLine)
}

/// JSONL encoding for saved meetings: one JSON object per line.
enum MeetingCodec {
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// One JSON object followed by "\n".
    static func encodeLine(_ line: MeetingLine) throws -> Data {
        switch line {
        case .segment(let segment):
            return try encoder().encode(segment) + Data("\n".utf8)
        case .gap(let gap):
            return try encoder().encode(gap) + Data("\n".utf8)
        }
    }

    /// Splits on "\n"; empty lines and lines that fail to decode (e.g. a
    /// truncated last line from an interrupted save) are skipped.
    static func decodeLines(_ data: Data) -> [MeetingLine] {
        var lines: [MeetingLine] = []
        for rawLine in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            if let line = decodeLine(Data(rawLine.utf8)) {
                lines.append(line)
            }
        }
        return lines
    }

    /// A line with key "gap" is a GapLine, otherwise a SegmentLine.
    private static func decodeLine(_ data: Data) -> MeetingLine? {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if object?["gap"] != nil {
            return (try? decoder().decode(GapLine.self, from: data)).map(MeetingLine.gap)
        }
        return (try? decoder().decode(SegmentLine.self, from: data)).map(MeetingLine.segment)
    }

    /// "yyyy-MM-dd_HHmm_<id4>" in the current time zone.
    static func folderName(startedAt: Date, id4: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd_HHmm"
        return formatter.string(from: startedAt) + "_" + id4
    }
}
