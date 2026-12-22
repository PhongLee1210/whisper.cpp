import os

enum Log {
    static let engine = Logger(subsystem: "local.livecaption.app", category: "engine")
    static let coach = Logger(subsystem: "local.livecaption.app", category: "coach")
    static let diarization = Logger(subsystem: "local.livecaption.app", category: "diarization")
}
