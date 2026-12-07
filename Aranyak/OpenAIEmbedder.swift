//
//  OpenAIEmbedder.swift
//  Aranyak
//
//  Cloud embeddings behind the TextEmbedder seam. The modelID differs from
//  every on-device embedder, so switching the cloud tier on/off triggers the
//  existing full re-index (NoteStore.reconcileIndex) - vectors from different
//  models are never mixed. Failures return nil: the note still indexes into
//  FTS and picks up its vector on a later reconcile.
//

import Foundation
import os

final class OpenAIEmbedder: TextEmbedder {
    let modelID = "openai-\(OpenAICloudConfig.embeddingModel)-v1"
    let dimension = OpenAICloudConfig.embeddingDimension

    private let logger = Logger(subsystem: "com.AMS.Aranyak", category: "OpenAIEmbedder")

    func embed(_ text: String, kind: EmbeddingKind) async -> [Float]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let key = OpenAICloudConfig.apiKey, !key.isEmpty else { return nil }

        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/embeddings")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let body: [String: Any] = [
            "model": OpenAICloudConfig.embeddingModel,
            "input": String(trimmed.prefix(8_000))
        ]

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                logger.warning("Embedding request failed with status \(http.statusCode)")
                return nil
            }

            struct EmbeddingResponse: Decodable {
                struct Item: Decodable { let embedding: [Float] }
                let data: [Item]
            }
            let decoded = try JSONDecoder().decode(EmbeddingResponse.self, from: data)
            guard let vector = decoded.data.first?.embedding, !vector.isEmpty else { return nil }
            // text-embedding-3 vectors arrive unit-normalized; normalize
            // defensively anyway so dot == cosine holds everywhere.
            return VectorMath.normalized(vector)
        } catch {
            logger.warning("Embedding failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
