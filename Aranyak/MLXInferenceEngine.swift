//
//  MLXInferenceEngine.swift
//  Aranyak
//
//  Runs a downloaded model on-device via MLX-Swift. Guarded by
//  `#if canImport(MLXLLM)` so the project still builds without the MLX package;
//  the `#else` stub reports unavailable and the resolver falls back to
//  Foundation Models. MLX runs on the Apple-silicon GPU.
//
//  The engine loads from the same Hub download base the catalog manager
//  downloads into, so it uses the already-fetched snapshot (no re-download) and
//  passes the access token through for gated repos.
//
//  NOTE: the MLX LLM API moves between releases; this targets mlx-swift-examples
//  ~2.29. The fallback path keeps the app shippable if it drifts.
//

import Foundation
import os

#if canImport(MLXLLM)
import MLXLLM
import MLXLMCommon
import Hub
import Tokenizers

final class MLXInferenceEngine: InferenceEngine {
    let displayName = "MLX"
    private let repo: String
    private let downloadBase: URL
    private let token: String?
    private let instructions: String
    private var container: ModelContainer?
    private let logger = Logger(subsystem: "com.AMS.Aranyak", category: "MLXInferenceEngine")

    init(repo: String, downloadBase: URL, token: String?, instructions: String) {
        self.repo = repo
        self.downloadBase = downloadBase
        self.token = token
        self.instructions = instructions
    }

    var isAvailable: Bool {
        // MLX needs a real Metal GPU; it aborts on the simulator. Device-only.
        #if targetEnvironment(simulator)
        return false
        #else
        return true
        #endif
    }

    func generate(prompt: String) async throws -> String {
        let container = try await loadedContainer()
        let full = instructions.isEmpty ? prompt : "\(instructions)\n\n\(prompt)"

        // Small models loop without a repetition penalty, and low temperature
        // makes it worse. These settings + a conversational token cap stop the
        // "…create a more ___ world" degeneration.
        var parameters = GenerateParameters(temperature: 0.6, topP: 0.95)
        parameters.repetitionPenalty = 1.15
        parameters.repetitionContextSize = 32
        // Room for a reasoning model's <think> block plus the actual answer.
        parameters.maxTokens = 512

        let result = try await container.perform { context in
            let input = try await context.processor.prepare(input: UserInput(prompt: full))
            return try MLXLMCommon.generate(
                input: input,
                parameters: parameters,
                context: context
            ) { (_: [Int]) in .more }
        }
        return Self.stripSpecialTokens(result.output)
    }

    /// Streams cumulative snapshots by decoding the token list on a cadence.
    /// Decoding every `streamStride` tokens keeps per-token cost negligible
    /// while text still appears word-by-word to the user.
    private static let streamStride = 6

    func generateStream(prompt: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let container = try await self.loadedContainer()
                    let full = self.instructions.isEmpty ? prompt : "\(self.instructions)\n\n\(prompt)"

                    var parameters = GenerateParameters(temperature: 0.6, topP: 0.95)
                    parameters.repetitionPenalty = 1.15
                    parameters.repetitionContextSize = 32
                    parameters.maxTokens = 512

                    let result = try await container.perform { context in
                        let input = try await context.processor.prepare(input: UserInput(prompt: full))
                        return try MLXLMCommon.generate(
                            input: input,
                            parameters: parameters,
                            context: context
                        ) { (tokens: [Int]) in
                            if Task.isCancelled { return .stop }
                            if tokens.count % Self.streamStride == 0 {
                                let text = Self.stripSpecialTokens(context.tokenizer.decode(tokens: tokens))
                                if !text.isEmpty { continuation.yield(text) }
                            }
                            return .more
                        }
                    }
                    continuation.yield(Self.stripSpecialTokens(result.output))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func loadedContainer() async throws -> ModelContainer {
        if let container { return container }
        let hub = HubApi(downloadBase: downloadBase, hfToken: token)
        // Use the registry's config when the repo is known - it carries the
        // model's `extraEOSTokens` (e.g. Gemma's "<end_of_turn>"), without which
        // generation never stops and floods turn-end tokens. Falls back to a
        // bare config for unregistered repos.
        let configuration = LLMRegistry.shared.configuration(id: repo)
        let loaded = try await LLMModelFactory.shared.loadContainer(hub: hub, configuration: configuration)
        container = loaded
        return loaded
    }

    /// Strips reasoning-model `<think>…</think>` blocks (Qwen3) and residual
    /// chat special tokens, returning just the user-facing answer.
    private static func stripSpecialTokens(_ text: String) -> String {
        var result = text

        // An OPEN think block with no close yet (mid-stream, or a truncated
        // final answer): the model is still reasoning - show nothing of it.
        if let open = result.range(of: "<think>"), result.range(of: "</think>") == nil {
            result = String(result[..<open.lowerBound])
        }
        // A reasoning model emits <think>…</think> then the answer - keep only
        // what follows the final </think>.
        if let close = result.range(of: "</think>", options: .backwards) {
            result = String(result[close.upperBound...])
        }
        // Remove any complete or stray think tags that remain.
        result = result.replacingOccurrences(of: #"(?s)<think>.*?</think>"#, with: "", options: .regularExpression)
        result = result.replacingOccurrences(of: "<think>", with: "")
        result = result.replacingOccurrences(of: "</think>", with: "")

        for token in ["<end_of_turn>", "<start_of_turn>", "<eos>", "<bos>", "<pad>",
                      "<|im_end|>", "<|im_start|>", "<|endoftext|>"] {
            result = result.replacingOccurrences(of: token, with: "")
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

#else

/// Fallback when the MLX package isn't linked. Reports unavailable so the
/// resolver uses Foundation Models instead.
final class MLXInferenceEngine: InferenceEngine {
    let displayName = "MLX (unavailable)"

    init(repo: String, downloadBase: URL, token: String?, instructions: String) {}

    var isAvailable: Bool { false }

    func generate(prompt: String) async throws -> String {
        throw InferenceEngineError.unavailable
    }
}

#endif
