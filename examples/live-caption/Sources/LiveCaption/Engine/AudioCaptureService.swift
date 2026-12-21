import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit

final class AudioCaptureService: NSObject, SCStreamOutput, SCStreamDelegate, AudioSource, @unchecked Sendable {
    typealias SampleHandler = @Sendable (Speaker, [Float], HostSeconds) -> Void
    typealias FailureHandler = @Sendable (Error) -> Void

    private let sampleQueue = DispatchQueue(label: "com.livecaption.audio-capture", qos: .userInitiated)
    private let lock = NSLock()
    private let onSample: SampleHandler
    private let onFailure: FailureHandler

    private var stream: SCStream?
    private var converters: [Speaker: ConverterEntry] = [:]

    init(onSample: @escaping SampleHandler, onFailure: @escaping FailureHandler) {
        self.onSample = onSample
        self.onFailure = onFailure
        super.init()
    }

    static func ensurePermissions(for sources: Set<Speaker>) async throws {
        if !CGPreflightScreenCaptureAccess() {
            let live = (try? await SCShareableContent.excludingDesktopWindows(
                false, onScreenWindowsOnly: true
            )) != nil
            if !live {
                requestScreenCaptureOnce()
                throw CaptionEngineError.permissionDenied(.screenRecording)
            }
        }

        guard sources.contains(.me) else { return }

        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return
        case .notDetermined:
            if await AVCaptureDevice.requestAccess(for: .audio) == false {
                throw CaptionEngineError.permissionDenied(.microphone)
            }
        case .denied, .restricted:
            throw CaptionEngineError.permissionDenied(.microphone)
        @unknown default:
            throw CaptionEngineError.permissionDenied(.microphone)
        }
    }

    private static let screenCaptureRequest: Void = {
        _ = CGRequestScreenCaptureAccess()
    }()

    private static func requestScreenCaptureOnce() {
        _ = screenCaptureRequest
    }

    func start(meEnabled: Bool) async throws {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw CaptionEngineError.permissionDenied(.screenRecording)
        }

        guard let display = content.displays.first else {
            throw CaptionEngineError.captureFailed("No display available for audio capture.")
        }

        let filter = SCContentFilter(display: display, excludingWindows: [])
        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = EngineConfig.captureSampleRate
        configuration.channelCount = EngineConfig.captureChannelCount
        configuration.width = 2
        configuration.height = 2
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        configuration.queueDepth = EngineConfig.captureQueueDepth

        let micAuthorized = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        let micCaptured = meEnabled || micAuthorized
        configuration.captureMicrophone = micCaptured
        if micCaptured {
            configuration.microphoneCaptureDeviceID = nil
        }

        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        if micCaptured {
            try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: sampleQueue)
        }

        lock.withLock { self.stream = stream }

        do {
            try await stream.startCapture()
        } catch {
            lock.withLock { self.stream = nil }
            throw Self.mapStartError(error)
        }
        Log.engine.info("Capture started (system audio: on, microphone: \(micCaptured ? "on" : "off", privacy: .public))")
    }

    func stop() async {
        let stream = lock.withLock { () -> SCStream? in
            let existing = self.stream
            self.stream = nil
            return existing
        }
        guard let stream else { return }
        try? await stream.stopCapture()
    }

    private static func mapStartError(_ error: Error) -> CaptionEngineError {
        if let streamError = error as? SCStreamError, streamError.code == .userDeclined {
            return .permissionDenied(.screenRecording)
        }
        return .captureFailed(error.localizedDescription)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }

        let speaker: Speaker
        switch type {
        case .audio:
            speaker = .them
        case .microphone:
            speaker = .me
        default:
            return
        }

        guard let samples = convertToPCM16kMono(sampleBuffer, speaker: speaker), !samples.isEmpty else {
            return
        }
        onSample(speaker, samples, Self.timestamp(for: sampleBuffer, sampleCount: samples.count))
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        lock.withLock { self.stream = nil }
        onFailure(error)
    }

    private static func timestamp(for sampleBuffer: CMSampleBuffer, sampleCount: Int) -> HostSeconds {
        let presentationTimeStamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if presentationTimeStamp.isValid {
            return presentationTimeStamp.seconds
        }
        let duration = Double(sampleCount) / Double(EngineConfig.sampleRate)
        return HostClock.now() - duration
    }

    private struct ConverterEntry {
        let sourceKey: String
        let sourceFormat: AVAudioFormat
        let converter: AVAudioConverter?
    }

    private func convertToPCM16kMono(_ sampleBuffer: CMSampleBuffer, speaker: Speaker) -> [Float]? {
        guard let description = CMSampleBufferGetFormatDescription(sampleBuffer),
              let streamDescription = CMAudioFormatDescriptionGetStreamBasicDescription(description)
        else { return nil }

        let frameCount = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frameCount > 0 else { return nil }

        guard let sourceFormat = AVAudioFormat(streamDescription: streamDescription) else { return nil }
        let entry = converterEntry(for: speaker, sourceFormat: sourceFormat)

        guard let input = AVAudioPCMBuffer(
            pcmFormat: sourceFormat,
            frameCapacity: AVAudioFrameCount(frameCount)
        ) else { return nil }
        input.frameLength = AVAudioFrameCount(frameCount)

        let copyStatus = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer,
            at: 0,
            frameCount: Int32(frameCount),
            into: input.mutableAudioBufferList
        )
        guard copyStatus == noErr else { return nil }

        guard let converter = entry.converter else {
            guard let channel = input.floatChannelData?[0] else { return nil }
            return Array(UnsafeBufferPointer(start: channel, count: Int(input.frameLength)))
        }

        let targetFormat = Self.targetFormat
        let ratio = targetFormat.sampleRate / sourceFormat.sampleRate
        let capacity = AVAudioFrameCount((Double(input.frameLength) * ratio).rounded(.up)) + 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
            return nil
        }

        var supplied = false
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, outStatus in
            if supplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return input
        }

        if status == .error {
            Log.engine.error("Audio conversion failed for \(speaker.rawValue, privacy: .public): \(conversionError?.localizedDescription ?? "unknown", privacy: .public)")
        }
        guard status != .error, output.frameLength > 0, let channel = output.floatChannelData?[0] else {
            return nil
        }
        return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
    }

    private static let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: Double(EngineConfig.sampleRate),
        channels: 1,
        interleaved: false
    )!

    private func converterEntry(for speaker: Speaker, sourceFormat: AVAudioFormat) -> ConverterEntry {
        let key = Self.formatKey(sourceFormat)
        if let cached = converters[speaker], cached.sourceKey == key {
            return cached
        }

        let converter: AVAudioConverter?
        if key == Self.formatKey(Self.targetFormat) {
            converter = nil
        } else {
            converter = AVAudioConverter(from: sourceFormat, to: Self.targetFormat)
        }

        let entry = ConverterEntry(sourceKey: key, sourceFormat: sourceFormat, converter: converter)
        converters[speaker] = entry
        return entry
    }

    private static func formatKey(_ format: AVAudioFormat) -> String {
        "\(format.sampleRate)-\(format.channelCount)-\(format.isInterleaved)-\(format.commonFormat.rawValue)"
    }
}
