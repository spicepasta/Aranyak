//
//  GenerationModel.swift
//  Aranyak
//
//  The catalog of ASK-mode generation models. "Apple Foundation Models" is the
//  built-in default (no download); everything else is an on-device MLX model
//  identified by its Hugging Face *repo* (e.g. "mlx-community/gemma-2-2b-it-4bit").
//  MLX downloads the whole repo. Users can add any appropriately sized MLX model
//  by pasting its repo id or URL (+ an access token for gated repos).
//

import Foundation

struct GenerationModel: Identifiable, Hashable, Codable {
    let id: String
    let name: String
    let detail: String
    /// Approx download size in bytes; 0 when unknown (custom models until fetched).
    let approxSizeBytes: Int64
    /// Hugging Face repo id, e.g. "mlx-community/Qwen2.5-3B-Instruct-4bit".
    let repo: String
    /// Gated repos require an access token + license acceptance on huggingface.co.
    let gated: Bool
    /// Curated, app-shipped model vs. a user-added custom one.
    var builtIn: Bool = false
}

extension GenerationModel {
    /// Builds a custom model from a pasted repo id ("org/name") or Hugging Face
    /// URL. Returns nil if neither parses.
    static func custom(name: String, input: String, gated: Bool) -> GenerationModel? {
        guard let repo = parseRepo(input) else { return nil }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackName = repo.split(separator: "/").last.map(String.init) ?? repo
        return GenerationModel(
            id: "custom:\(repo)",
            name: trimmedName.isEmpty ? fallbackName : trimmedName,
            detail: repo,
            approxSizeBytes: 0,
            repo: repo,
            gated: gated,
            builtIn: false
        )
    }

    /// Extracts an "org/name" repo id from a repo id or a huggingface.co URL.
    static func parseRepo(_ input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let url = URL(string: trimmed), let host = url.host, host.contains("huggingface.co") {
            let parts = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
            guard parts.count >= 2 else { return nil }
            return "\(parts[0])/\(parts[1])"
        }

        // Plain "org/name" form.
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count == 2, !trimmed.contains(" ") else { return nil }
        return "\(parts[0])/\(parts[1])"
    }
}

/// What ASK should generate with. Resolves to `.foundation` whenever the chosen
/// downloaded model isn't actually installed.
enum ActiveGenerationModel: Equatable {
    case foundation
    case downloaded(String) // model id
}

enum ModelCatalog {
    /// Curated, one-tap MLX models (all `mlx-community`, ungated). Repo ids match
    /// the mlx-swift-examples registry, so they load without hunting for repos.
    /// Sizes are approximate (the real on-device size shows once downloaded).
    static let downloadable: [GenerationModel] = [
        GenerationModel(
            id: "gemma-3n-e2b-it-4bit",
            name: "Gemma 3n E2B",
            detail: "Google · MLX · 4-bit",
            approxSizeBytes: 2_500_000_000,
            repo: "mlx-community/gemma-3n-E2B-it-lm-4bit",
            gated: false,
            builtIn: true
        ),
        GenerationModel(
            id: "qwen3-4b-4bit",
            name: "Qwen3 4B",
            detail: "Alibaba · MLX · 4-bit",
            approxSizeBytes: 2_300_000_000,
            repo: "mlx-community/Qwen3-4B-4bit",
            gated: false,
            builtIn: true
        ),
        GenerationModel(
            id: "qwen3-1.7b-4bit",
            name: "Qwen3 1.7B",
            detail: "Alibaba · MLX · 4-bit · light",
            approxSizeBytes: 1_000_000_000,
            repo: "mlx-community/Qwen3-1.7B-4bit",
            gated: false,
            builtIn: true
        ),
        GenerationModel(
            id: "qwen2.5-3b-instruct-4bit",
            name: "Qwen2.5 3B",
            detail: "Alibaba · MLX · 4-bit",
            approxSizeBytes: 1_800_000_000,
            repo: "mlx-community/Qwen2.5-3B-Instruct-4bit",
            gated: false,
            builtIn: true
        )
    ]

    static func model(for id: String) -> GenerationModel? {
        downloadable.first { $0.id == id }
    }
}
