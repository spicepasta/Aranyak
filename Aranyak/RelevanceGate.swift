//
//  RelevanceGate.swift
//  Aranyak
//
//  Decides which retrieved notes are "on-topic enough" to ground an answer on.
//
//  The old gate was an absolute cosine floor (0.30). That's brittle with
//  NLEmbedding, whose similarities sit in a compressed, high band — almost
//  everything scores ~0.3–0.5, so a fixed cutoff either lets everything
//  through or nothing. This gate is *relative to the corpus*: a note is
//  relevant only if its best-chunk similarity stands out from the spread of
//  similarities across all notes for this query (mean + k·σ). When nothing
//  stands out, the gate returns an empty set and the caller answers generally.
//

import Foundation

enum RelevanceGate {
    /// How many standard deviations above the mean a note must score to count
    /// as relevant. ~1σ keeps clear matches and drops the baseline noise.
    static let sigma: Float = 1.0

    /// A hard lower bound so anti-correlated chunks (negative cosine) never
    /// ground an answer, regardless of the corpus distribution.
    static let absoluteFloor: Float = 0.0

    /// The similarity threshold a note must meet, given every candidate note's
    /// best-chunk similarity for this query.
    ///
    /// - 0 similarities → `.greatestFiniteMagnitude` (nothing passes).
    /// - 1 similarity   → that value (a lone note about its own topic passes).
    /// - n ≥ 2          → max(floor, mean + k·σ).
    static func threshold(forSimilarities similarities: [Float]) -> Float {
        guard let maxSim = similarities.max() else { return .greatestFiniteMagnitude }
        guard similarities.count >= 2 else { return max(absoluteFloor, maxSim) }

        let count = Float(similarities.count)
        let mean = similarities.reduce(0, +) / count
        let variance = similarities.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / count
        let standardDeviation = variance.squareRoot()
        return max(absoluteFloor, mean + sigma * standardDeviation)
    }

    /// Whether a note's best-chunk similarity clears the relative threshold.
    static func isRelevant(_ similarity: Float, amongAll similarities: [Float]) -> Bool {
        similarity >= threshold(forSimilarities: similarities)
    }
}
