import os

enum Log {
    static let engine = Logger(subsystem: "local.livecaption.app", category: "engine")
    static let coach = Logger(subsystem: "local.livecaption.app", category: "coach")
}
