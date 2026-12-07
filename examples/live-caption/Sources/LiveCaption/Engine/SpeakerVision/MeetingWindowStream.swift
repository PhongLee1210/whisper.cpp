import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit
import VideoToolbox

/// Low-rate capture of one meeting window, feeding `RGBAImage`-sized frames to
/// the speaker-vision stage. Keeps its own `SCStream` separate from audio capture.
final class MeetingWindowStream: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    typealias FrameHandler = @Sendable (CGImage, HostSeconds) -> Void
    typealias StopHandler = @Sendable (Error?) -> Void

    private let queue = DispatchQueue(label: "com.livecaption.meeting-window", qos: .userInitiated)
    private let lock = NSLock()
    private let onFrame: FrameHandler
    private let onStop: StopHandler

    private var stream: SCStream?
    private var lastCompleteFrameAt: HostSeconds = 0

    init(onFrame: @escaping FrameHandler, onStop: @escaping StopHandler) {
        self.onFrame = onFrame
        self.onStop = onStop
        super.init()
    }

    func start(window: SCWindow) async throws {
        await stop()

        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = false
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.showsCursor = false
        configuration.queueDepth = 3
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 2)

        let points = CGSize(width: max(1, window.frame.width), height: max(1, window.frame.height))
        let width = min(1280, Int(points.width) * 2)
        configuration.width = width
        configuration.height = max(1, Int((Double(width) * points.height / points.width).rounded()))

        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        lock.withLock {
            self.stream = stream
            lastCompleteFrameAt = HostClock.now()
        }

        do {
            try await stream.startCapture()
        } catch {
            lock.withLock { if self.stream === stream { self.stream = nil } }
            throw error
        }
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

    /// True when no complete frame arrived in the last 3 seconds.
    func isStale(now: HostSeconds) -> Bool {
        lock.withLock { now - lastCompleteFrameAt > 3 }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid else { return }
        guard let attachments = frameInfoAttachments(sampleBuffer),
              let statusValue = attachments[SCStreamFrameInfo.status] as? Int,
              SCFrameStatus(rawValue: statusValue) == .complete
        else { return }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        var image: CGImage?
        guard VTCreateCGImageFromCVPixelBuffer(pixelBuffer, options: nil, imageOut: &image) == noErr,
              let image
        else { return }

        // ScreenCaptureKit stamps frames on the host clock, so PTS is a HostSeconds value.
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        lock.withLock { lastCompleteFrameAt = max(lastCompleteFrameAt, time) }
        onFrame(image, time)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        lock.withLock { if self.stream === stream { self.stream = nil } }
        onStop(error)
    }

    private func frameInfoAttachments(_ sampleBuffer: CMSampleBuffer) -> [SCStreamFrameInfo: Any]? {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
            as? [[SCStreamFrameInfo: Any]],
            let first = attachments.first
        else { return nil }
        return first
    }
}
