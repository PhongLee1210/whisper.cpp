import Foundation

/// Self-test for the `speakers.json` sidecar codec and the `meta.json`
/// diarization status: old meetings decode, the new field round-trips and
/// is omitted when nil, and the sidecar reads and writes through a folder.
enum MeetingSpeakersSelfTest {
    static func run() -> Bool {
        let checks: [(name: String, detail: String?)] = [
            ("meta without diarization still decodes", oldMetaCheck()),
            ("meta diarization round-trips and is omitted when nil", metaDiarizationCheck()),
            ("MeetingSpeakers round-trips through the folder", roundTripCheck()),
        ]

        var passed = true
        for check in checks {
            if let detail = check.detail {
                print("FAIL \(check.name): \(detail)")
                passed = false
            } else {
                print("PASS \(check.name)")
            }
        }
        return passed
    }

    private static func makeMeta() -> MeetingMeta {
        MeetingMeta(
            id: "2026-12-22_1000_ab12",
            title: "Standup",
            startedAt: Date(timeIntervalSince1970: 1_800_000_000),
            endedAt: nil,
            kept: true,
            interrupted: false,
            participants: [],
            model: "tiny.en"
        )
    }

    /// A `meta.json` written before the field existed.
    private static func oldMetaCheck() -> String? {
        let json = Data(
            """
            {"endedAt":null,"id":"2026-12-21_0930_ab12","interrupted":false,"kept":true,\
            "model":"tiny.en","participants":[],"schema":1,\
            "startedAt":"2026-12-21T09:30:00Z","title":"Standup"}
            """.utf8)
        guard let meta = try? MeetingCodec.decoder().decode(MeetingMeta.self, from: json) else {
            return "decoding an old meta threw"
        }
        if meta.diarization != nil {
            return "diarization \(String(describing: meta.diarization)), expected nil"
        }
        if meta.id != "2026-12-21_0930_ab12" || meta.title != "Standup" {
            return "other fields drifted: \(meta)"
        }
        return nil
    }

    private static func metaDiarizationCheck() -> String? {
        var meta = makeMeta()
        meta.diarization = .done
        guard let data = try? MeetingCodec.encoder().encode(meta),
              let decoded = try? MeetingCodec.decoder().decode(MeetingMeta.self, from: data)
        else { return "encode or decode threw" }
        if decoded.diarization != .done {
            return "decoded diarization \(String(describing: decoded.diarization))"
        }

        var fresh = makeMeta()
        fresh.diarization = nil
        guard let nilData = try? MeetingCodec.encoder().encode(fresh) else { return "encode threw" }
        if String(decoding: nilData, as: UTF8.self).contains("diarization") {
            return "nil diarization was encoded instead of omitted"
        }
        return nil
    }

    private static func roundTripCheck() -> String? {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetingSpeakersSelfTest-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let speakers = MeetingSpeakers(
            engine: "fluidaudio-0.18.8-offline",
            ranAt: Date(timeIntervalSince1970: 1_800_000_000),
            turns: [
                VoiceTurn(s: 0, e: 2.9, v: "S1"),
                VoiceTurn(s: 3.06, e: 6.3, v: "S2"),
            ]
        )
        do {
            try MeetingStorage.writeSpeakers(speakers, to: folder)
        } catch {
            return "writeSpeakers threw \(error)"
        }
        guard let read = MeetingStorage.readSpeakers(in: folder) else {
            return "readSpeakers returned nil"
        }
        if read != speakers { return "read \(read) != written \(speakers)" }

        let missing = folder.appendingPathComponent("never-existed", isDirectory: true)
        if MeetingStorage.readSpeakers(in: missing) != nil {
            return "a missing folder produced speakers"
        }
        return nil
    }
}
