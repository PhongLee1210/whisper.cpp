import Foundation
import FoundationModels

/// Apple's on-device language model (macOS 26+, Apple Intelligence on). Nothing leaves the Mac.
enum OnDeviceCoach {
    /// The model, or why it cannot be used.
    static func make() -> Result<CoachModel, CoachUnavailable> {
        guard #available(macOS 26, *) else { return .failure(.message("needs macOS 26")) }
        switch SystemLanguageModel.default.availability {
        case .available:
            return .success(OnDeviceCoachModel())
        case .unavailable(.deviceNotEligible):
            return .failure(.message("this Mac can't run Apple Intelligence"))
        case .unavailable(.appleIntelligenceNotEnabled):
            return .failure(.message("Apple Intelligence is off"))
        case .unavailable(.modelNotReady):
            return .failure(.message("model still downloading"))
        case .unavailable:
            return .failure(.message("model unavailable"))
        }
    }
}

enum CoachUnavailable: Error, Equatable {
    case message(String)

    var text: String {
        switch self { case let .message(text): text }
    }
}

@available(macOS 26, *)
struct OnDeviceCoachModel: CoachModel {
    /// A fresh session per call: each agent is stateless, and the 4k context is not
    /// shared between them.
    func respond(instructions: String, prompt: String) async throws -> String {
        let session = LanguageModelSession(instructions: instructions)
        let options = GenerationOptions(temperature: 0.2, maximumResponseTokens: 220)
        return try await session.respond(to: prompt, options: options).content
    }
}
