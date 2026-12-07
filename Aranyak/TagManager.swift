//
//  TagManager.swift
//  Aranyak
//
//  The "basic agentic" tag manager: a periodic, throttled pass that keeps the
//  controlled vocabulary tidy as it grows from usage. It (1) merges
//  near-duplicate tags (high embedding similarity) into the most-used canonical
//  one, and (2) prunes one-off tags that are also stale. It's a PURE planner  - 
//  it reads the current tags and returns a plan; NoteStore applies the plan to
//  the tag table and repoints Note.tags. Pure = testable and side-effect-free.
//

import Foundation

/// A canonical-name remap produced by a merge (old name → surviving name).
struct TagRename: Sendable {
    let from: String
    let to: String
}

struct TagConsolidationPlan: Sendable {
    let merges: [SearchIndex.TagMerge]
    let pruneIDs: [Int64]
    /// Applied to every note's `tags`: rename merged-away tags to their canonical.
    let renames: [TagRename]
    /// Removed entirely from every note's `tags`.
    let prunedNames: [String]

    var isEmpty: Bool { merges.isEmpty && pruneIDs.isEmpty }
}

enum TagManager {
    /// Tags this similar (cosine) are treated as the same concept and merged.
    static let mergeThreshold: Float = 0.92
    /// Tags used at most this many times AND older than `staleInterval` are pruned.
    static let pruneMaxUses = 1
    static let staleInterval: TimeInterval = 30 * 24 * 60 * 60 // 30 days

    static func plan(
        tags: [SearchIndex.TagRecord],
        now: Date = .now,
        mergeThreshold: Float = mergeThreshold,
        pruneMaxUses: Int = pruneMaxUses,
        staleInterval: TimeInterval = staleInterval
    ) -> TagConsolidationPlan {
        // 1) Merge: greedily cluster embedded tags by similarity, most-used first.
        let embedded = tags.filter { ($0.embedding?.isEmpty == false) }
            .sorted { $0.uses > $1.uses }

        var clusteredIDs = Set<Int64>()
        var merges: [SearchIndex.TagMerge] = []
        var renames: [TagRename] = []

        for anchor in embedded where !clusteredIDs.contains(anchor.id) {
            guard let anchorVec = anchor.embedding else { continue }
            var dropIDs: [Int64] = []
            var addedUses = 0

            for other in embedded where other.id != anchor.id && !clusteredIDs.contains(other.id) {
                guard let otherVec = other.embedding, otherVec.count == anchorVec.count else { continue }
                if VectorMath.dot(anchorVec, otherVec) >= mergeThreshold {
                    clusteredIDs.insert(other.id)
                    dropIDs.append(other.id)
                    addedUses += other.uses
                    renames.append(TagRename(from: other.name, to: anchor.name))
                }
            }

            if !dropIDs.isEmpty {
                clusteredIDs.insert(anchor.id)
                merges.append(SearchIndex.TagMerge(keepID: anchor.id, dropIDs: dropIDs, addedUses: addedUses))
            }
        }

        // 2) Prune: rare AND stale tags that survived merging.
        var pruneIDs: [Int64] = []
        var prunedNames: [String] = []
        for tag in tags where !clusteredIDs.contains(tag.id) {
            let isRare = tag.uses <= pruneMaxUses
            let isStale = now.timeIntervalSince(tag.updatedAt) > staleInterval
            if isRare && isStale {
                pruneIDs.append(tag.id)
                prunedNames.append(tag.name)
            }
        }

        return TagConsolidationPlan(merges: merges, pruneIDs: pruneIDs, renames: renames, prunedNames: prunedNames)
    }
}
