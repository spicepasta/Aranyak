//
//  MLXEmbedder.swift
//  Aranyak
//
//  Retrieval-trained embeddings (bge-small-en-v1.5) on-device via MLXEmbedders.
//  These cluster meaning far better than Apple's general embeddings - the main
//  lever for retrieval quality. Guarded by `#if canImport(MLXEmbedders)` so the
//  build works without the product; the fallback is ContextualEmbedder, and the
//  embedder reports the `modelID` it actually used so the index stamp stays
//  honest (no spurious re-index when MLX isn't present).
//
//  bge is asymmetric: a query gets an instruction prefix, documents don't - so
//  `kind` matters here (it's ignored by the Apple embedders).
//

import Foundation
import os

#if canImport(MLXEmbedders)
import MLXEmbedders
import MLX
import Hub
import Tokenizers

final class MLXEmbedder: TextEmbedder {
    private let downloadBase: URL
    private let token: String?
    private let queryInstruction: String
    private let fallback = ContextualEmbedder()
    private var container: ModelContainer?
    private var ready = false
    private var attempted = false
    private let logger = Logger(subsystem: "com.AMS.Aranyak", category: "MLXEmbedder")

    init(
        downloadBase: URL,
        token: String?,
        queryInstruction: String = "Represent this sentence for searching relevant passages: "
    ) {
        self.downloadBase = downloadBase
        self.token = token
        self.queryInstruction = queryInstruction
    }

    var modelID: String { ready ? "mlx-bge-small-en-v1.5" : fallback.modelID }
    var dimension: Int { ready ? 384 : fallback.dimension }

    func prepare() async {
        guard !attempted else { return }
        attempted = true
        // MLX needs a real Metal GPU; it aborts on the simulator. Use the
        // fallback there so the app runs (bge is verified on device only).
        #if targetEnvironment(simulator)
        await fallback.prepare()
        logger.info("MLX embedder skipped on simulator; using contextual fallback")
        return
        #else
        do {
            let hub = HubApi(downloadBase: downloadBase, hfToken: token)
            container = try await MLXEmbedders.loadModelContainer(hub: hub, configuration: .bge_small)
            ready = true
            logger.info("bge-small embedder ready")
        } catch {
            await fallback.prepare()
            logger.error("MLX embedder load failed: \(error.localizedDescription, privacy: .public); using fallback")
        }
        #endif
    }

    func embed(_ text: String, kind: EmbeddingKind) async -> [Float]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard ready, let container else { return await fallback.embed(text, kind: kind) }

        let input = (kind == .query && !queryInstruction.isEmpty) ? queryInstruction + trimmed : trimmed
        let vector: [Float] = await container.perform { model, tokenizer, pooling in
            let tokens = tokenizer.encode(text: input, addSpecialTokens: true)
            let ids = MLXArray(tokens).expandedDimensions(axis: 0)
            let mask = (ids .!= (tokenizer.eosTokenId ?? 0))
            let tokenTypes = MLXArray.zeros(like: ids)
            let pooled = pooling(
                model(ids, positionIds: nil, tokenTypeIds: tokenTypes, attentionMask: mask),
                normalize: true
            )
            // [1, dim] -> row 0; asArray forces evaluation.
            return pooled[0].asArray(Float.self)
        }
        return vector
    }
}

#else

/// Fallback when the MLXEmbedders product isn't linked: delegates to the Apple
/// contextual embedder.
final class MLXEmbedder: TextEmbedder {
    private let fallback = ContextualEmbedder()

    init(downloadBase: URL, token: String?) {}

    var modelID: String { fallback.modelID }
    var dimension: Int { fallback.dimension }
    func prepare() async { await fallback.prepare() }
    func embed(_ text: String, kind: EmbeddingKind) async -> [Float]? {
        await fallback.embed(text, kind: kind)
    }
}

#endif
