import Foundation

/// A live source of 16 kHz mono audio for `LiveCaptionEngine`.
///
/// `start(meEnabled:)` begins delivering sample chunks to the handler the
/// source was built with; `stop()` ends delivery. Sample timestamps are on the
/// host clock (or file-relative seconds, which the engine also accepts).
protocol AudioSource: AnyObject, Sendable {
    func start(meEnabled: Bool) async throws
    func stop() async
}

/// Builds the `AudioSource` a `LiveCaptionEngine` run captures from.
///
/// The engine hands over the closures the source must deliver samples and
/// failures through, so every source feeds the same pipeline.
typealias AudioSourceFactory = @Sendable (
    _ onSample: @escaping AudioCaptureService.SampleHandler,
    _ onFailure: @escaping AudioCaptureService.FailureHandler
) -> AudioSource
