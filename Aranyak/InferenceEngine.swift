//
//  InferenceEngine.swift
//  Aranyak
//
//  The ASK generation seam. `FoundationModelsEngine` runs Apple's on-device
//  model; a downloaded-model engine (Gemma/Qwen via MLX) slots in behind the
//  same protocol. The resolver lives in ModelCatalogManager; LocalModelRuntime
//  drives generation through it.
//
//  Streaming contract: `generateStream` yields CUMULATIVE snapshots of the
//  text so far (not deltas) - both FM's ResponseStream and MLX's token
//  callback produce cumulative text naturally, and it lets the consumer
//  re-run sanitizers (think-block stripping) over the whole text each tick.
//

import Foundation
import FoundationModels

protocol InferenceEngine: AnyObject {
    var displayName: String { get }
    /// Whether the engine can generate right now (model present, enabled, eligible).
    var isAvailable: Bool { get }
    func generate(prompt: String) async throws -> String
    /// Streams the reply as cumulative snapshots. Default: one final snapshot.
    func generateStream(prompt: String) -> AsyncThrowingStream<String, Error>
}

extension InferenceEngine {
    /// Non-streaming engines still "stream": a single snapshot when done.
    func generateStream(prompt: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let text = try await self.generate(prompt: prompt)
                    continuation.yield(text)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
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

    /// Kept deliberately thin: the *behavior* (grounding rules, citation
    /// format, tone, what may come from general knowledge) lives in
    /// GroundedPrompt, which varies per query. Baking "answer only from the
    /// notes" in here fought the prompt whenever it legitimately carried
    /// habits, calendar, web results, or a general-knowledge question.
    private static let instructions = """
    You are Aranyak, a warm, private companion. Follow the instructions in \
    each prompt exactly — especially what may and may not be claimed about \
    the user. Never invent personal facts.
    """

    var isAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    private static let options = GenerationOptions(temperature: 0.3, maximumResponseTokens: 500)

    func generate(prompt: String) async throws -> String {
        guard isAvailable else { throw InferenceEngineError.unavailable }
        let session = LanguageModelSession(instructions: Self.instructions)
        let response = try await session.respond(to: prompt, options: Self.options)
        return response.content
    }

    func generateStream(prompt: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task { @MainActor in
                do {
                    guard self.isAvailable else { throw InferenceEngineError.unavailable }
                    let session = LanguageModelSession(instructions: Self.instructions)
                    let stream = session.streamResponse(to: prompt, options: Self.options)
                    for try await snapshot in stream {
                        continuation.yield(snapshot.content)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
