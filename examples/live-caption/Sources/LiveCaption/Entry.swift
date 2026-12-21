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
        if let i = args.firstIndex(of: "--coach-file"), i + 1 < args.count {
            CoachCLI.run(path: args[i + 1])
        }
        if let i = args.firstIndex(of: "--probe-speaker") {
            SpeakerProbeCLI.run(arguments: Array(args[(i + 1)...]))
        }
        if let i = args.firstIndex(of: "--transcribe-file"), i + 1 < args.count {
            FileTranscriptionCLI.run(path: args[i + 1])
        } else {
            LiveCaptionApp.main()
        }
    }
}
