//
//  QueryScope.swift
//  Aranyak
//
//  How wide retrieval should cast for a given question. A *focused* question
//  ("what's my trek packing list?") wants the few on-topic notes — tightly
//  gated, so unrelated notes (including ones cited earlier in the conversation)
//  don't leak in. A *broad* question ("what do you know about me?", "summarize
//  how I've been") wants coverage across the whole journal so the answer
//  synthesizes many notes rather than fixating on one.
//
//  This is a cheap, deterministic heuristic for now. The planned FM router
//  (ASK-QUALITY-PLAN.md, Step 3) will supersede it with a model-decided intent.
//

import Foundation

enum QueryScope: Sendable {
    case focused
    case broad

    static func classify(_ query: String) -> QueryScope {
        let q = query.lowercased()
        let broadCues = [
            "about me", "about myself", "know about me", "tell me about my",
            "who am i", "what kind of person", "my life",
            "summar", "overview", "in general", "everything",
            "how have i been", "how am i", "what have i been",
            "on my mind", "lately", "these days", "patterns",
            "recap", "catch me up", "what's going on with me", "whats going on with me"
        ]
        return broadCues.contains(where: { q.contains($0) }) ? .broad : .focused
    }
}
