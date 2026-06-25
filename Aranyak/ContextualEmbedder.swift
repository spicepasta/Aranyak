//
//  ContextualEmbedder.swift
//  Aranyak
//
//  The Step-1 embedding upgrade: Apple's on-device NLContextualEmbedding
//  (transformer-based), mean-pooled to one vector per chunk and L2-normalized.
//  It produces a far less compressed similarity range than sentence NLEmbedding,
//  which is the main lever for retrieval recall — and it needs no download from
//  us (the asset is Apple-provided, fetched once via requestAssets).
//
//  Resilient by design: if the contextual asset can't be loaded (older asset
//  state, no network on first run), it falls back to NLEmbedding and reports
//  that fallback's `modelID`, so the index is always stamped with the model
//  that actually produced its vectors.
//

import Foundation
import NaturalLanguage
import os

final class ContextualEmbedder: TextEmbedder {
    private let language: NLLanguage = .english
    private let fallback = NLEmbedder()
    private var contextual: NLContextualEmbedding?
    private var isReady = false
    private let logger = Logger(subsystem: "com.AMS.Aranyak", category: "ContextualEmbedder")

    var modelID: String { isReady ? "nl-contextual-en-v1" : fallback.modelID }
    var dimension: Int { isReady ? (contextual?.dimension ?? 0) : fallback.dimension }

    func prepare() async {
        guard let model = NLContextualEmbedding(language: language) else {
            logger.error("NLContextualEmbedding unavailable for \(self.language.rawValue, privacy: .public); using fallback")
            return
        }

        if !model.hasAvailableAssets {
            // Bound the asset fetch: on a device/sim without the asset this can
            // hang for ~20s, which would stall the first index. Cap it and fall
            // back fast; a later launch picks up the asset once it's present.
            let available = await requestAssets(for: model, timeout: 5)
            guard available else {
                logger.error("contextual embedding assets unavailable; using fallback")
                return
            }
        }

        do {
            try model.load()
            contextual = model
            isReady = true
            logger.info("contextual embedding ready, dimension \(model.dimension)")
        } catch {
            logger.error("contextual embedding load failed: \(error.localizedDescription, privacy: .public); using fallback")
        }
    }

    /// Requests the contextual model's assets, returning false if it doesn't
    /// resolve within `timeout` seconds (so the first index isn't blocked).
    private func requestAssets(for model: NLContextualEmbedding, timeout: Double) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                await withCheckedContinuation { continuation in
                    model.requestAssets { result, error in
                        if let error {
                            self.logger.error("asset request error: \(error.localizedDescription, privacy: .public)")
                        }
                        continuation.resume(returning: result == .available)
                    }
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return false
            }
            let result = await group.next() ?? false
            group.cancelAll()
            return result
        }
    }

    func embed(_ text: String, kind: EmbeddingKind) async -> [Float]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard isReady, let contextual,
              let result = try? contextual.embeddingResult(for: trimmed, language: language) else {
            return await fallback.embed(text, kind: kind)
        }

        // Mean-pool the per-token vectors into one chunk vector.
        var sum: [Double] = []
        var count = 0
        result.enumerateTokenVectors(in: trimmed.startIndex..<trimmed.endIndex) { vector, _ in
            if sum.isEmpty {
                sum = vector
            } else if vector.count == sum.count {
                for index in 0..<sum.count { sum[index] += vector[index] }
            }
            count += 1
            return true
        }

        guard count > 0, !sum.isEmpty else { return await fallback.embed(text, kind: kind) }
        let mean = sum.map { Float($0 / Double(count)) }
        return VectorMath.normalized(mean)
    }
}
