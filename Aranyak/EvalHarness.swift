//
//  EvalHarness.swift
//  Aranyak
//
//  A tiny offline eval for retrieval quality. Privacy means no production
//  telemetry, so quality has to be judged offline against fixed cases. This
//  measures recall@k and MRR of the *ranking* (Retriever.search), separate
//  from the grounding gate. Runnable from Settings in DEBUG.
//
//  The cases below target the seeded starter notes; replace them with a real
//  labelled (query, expected-source) set as the corpus grows (ROADMAP).
//

import Foundation
import os

struct EvalCase: Sendable {
    let query: String
    let expectedTitle: String
}

struct EvalResult: Sendable {
    let query: String
    let expectedTitle: String
    let retrievedTitles: [String]

    /// Whether the expected note appeared anywhere in the top-k.
    var hit: Bool { retrievedTitles.contains(expectedTitle) }

    /// 1/rank of the expected note, or 0 if it wasn't retrieved.
    var reciprocalRank: Double {
        guard let index = retrievedTitles.firstIndex(of: expectedTitle) else { return 0 }
        return 1.0 / Double(index + 1)
    }
}

struct EvalReport: Sendable {
    let results: [EvalResult]
    let k: Int

    var recall: Double {
        guard !results.isEmpty else { return 0 }
        return Double(results.filter(\.hit).count) / Double(results.count)
    }

    var mrr: Double {
        guard !results.isEmpty else { return 0 }
        return results.map(\.reciprocalRank).reduce(0, +) / Double(results.count)
    }

    var summary: String {
        String(format: "recall@%d = %.2f · MRR = %.2f (%d cases)", k, recall, mrr, results.count)
    }
}

enum EvalHarness {
    static let cases: [EvalCase] = [
        EvalCase(query: "what's on my packing list for the trek?", expectedTitle: "Trek Plan"),
        EvalCase(query: "how did my quiet morning go?", expectedTitle: "Morning Pages"),
        EvalCase(query: "what did I read about attention and generosity?", expectedTitle: "Book Notes"),
        EvalCase(query: "how do I make the tomato soup?", expectedTitle: "Recipe Idea"),
        EvalCase(query: "what is blocking me at work right now?", expectedTitle: "Standup"),
        EvalCase(query: "could my journal reflect my own patterns back to me?", expectedTitle: "Random Thought")
    ]

    @MainActor
    static func run(retriever: Retriever, k: Int = 5) async -> EvalReport {
        var results: [EvalResult] = []
        for testCase in cases {
            let titles = await retriever.topNoteTitles(for: testCase.query, limit: k)
            results.append(EvalResult(
                query: testCase.query,
                expectedTitle: testCase.expectedTitle,
                retrievedTitles: titles
            ))
        }
        return EvalReport(results: results, k: k)
    }

    @MainActor
    static func runAndLog(retriever: Retriever, k: Int = 5) async -> EvalReport {
        let logger = Logger(subsystem: "com.AMS.Aranyak", category: "Eval")
        let report = await run(retriever: retriever, k: k)
        logger.info("\(report.summary, privacy: .public)")
        for result in report.results {
            let tag = result.hit ? "HIT " : "MISS"
            logger.info("[\(tag, privacy: .public)] \(result.query, privacy: .public) -> expected \(result.expectedTitle, privacy: .public); got [\(result.retrievedTitles.joined(separator: ", "), privacy: .public)]")
        }
        return report
    }
}
