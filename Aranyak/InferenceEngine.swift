//
//  InferenceEngine.swift
//  Aranyak
//
//  The ASK generation seam. `FoundationModelsEngine` runs Apple's on-device
//  model; a downloaded-model engine (Gemma) can slot in behind the same
//  protocol later. The resolver lives in ModelCatalogManager; LocalModelRuntime
//  drives generation through it.
//

import Foundation
import FoundationModels

protocol InferenceEngine: AnyObject {
    var displayName: String { get }
    /// Whether the engine can generate right now (model present, enabled, eligible).
    var isAvailable: Bool { get }
    func generate(prompt: String) async throws -> String
}

enum InferenceEngineError: LocalizedError {
    case unavailable

    var errorDescription: String? {
        switch self {
        case .unavailable: return "On-device generation isn't available right now."
        }
    }
}

@MainActor
final class FoundationModelsEngine: InferenceEngine {
    let displayName = "Apple Foundation Models"

    var isAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    func generate(prompt: String) async throws -> String {
        guard isAvailable else { throw InferenceEngineError.unavailable }

        let session = LanguageModelSession(
            instructions: "You are Aranyak, a calm, private journaling assistant. Answer using only the notes provided, cite them by their bracket number like [1], and never invent facts. If the notes don't cover it, say so plainly and warmly."
        )
        let options = GenerationOptions(temperature: 0.3, maximumResponseTokens: 500)
        let response = try await session.respond(to: prompt, options: options)
        return response.content
    }
}
