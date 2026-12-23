import AppKit
import Foundation

@main
enum Entry {
    static func main() {
        let args = CommandLine.arguments
        if args.contains("--selftest") {
            MainActor.assumeIsolated { SelfTest.run() }
        }
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            let dir = args[i + 1]
            Task { @MainActor in await Snapshot.run(dir: dir) }
            NSApplication.shared.run()
        }
        if args.contains("--ui-fixture") {
            MainActor.assumeIsolated { UIFixture.run() }
        }
        if args.contains("--overlay-probe") {
            MainActor.assumeIsolated { Snapshot.overlayProbe() }
        }
        if let i = args.firstIndex(of: "--e2e-meeting"), i + 2 < args.count {
            let wav = args[i + 1], dir = args[i + 2]
            Task { @MainActor in await MeetingE2E.run(wav: wav, dir: dir) }
            NSApplication.shared.run()
        }
        if let i = args.firstIndex(of: "--coach-file"), i + 1 < args.count {
            CoachCLI.run(path: args[i + 1])
        }
        if let i = args.firstIndex(of: "--recap"), i + 1 < args.count {
            RecapCLI.run(folder: args[i + 1])
        }
        if let i = args.firstIndex(of: "--probe-speaker") {
            SpeakerProbeCLI.run(arguments: Array(args[(i + 1)...]))
        }
        if let i = args.firstIndex(of: "--replay"), i + 1 < args.count {
            ReplayCLI.run(folderPath: args[i + 1])
        }
        if let i = args.firstIndex(of: "--diarize"), i + 1 < args.count {
            DiarizeCLI.run(folderPath: args[i + 1])
        }
        if let i = args.firstIndex(of: "--transcribe-file"), i + 1 < args.count {
            FileTranscriptionCLI.run(path: args[i + 1])
        } else {
            LiveCaptionApp.main()
        }
    }
}
