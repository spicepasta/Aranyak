//
//  HealthStore.swift
//  Aranyak
//
//  Health documents + the consent-gated analysis pipeline.
//
//  The contract, end to end:
//   1. Reports live on device; ASK prompts carry ONLY name/kind/date labels.
//   2. The assistant may OFFER a report ("want me to look at your blood
//      report from 13 Dec?") - the image is sent to the API only when the
//      user names it in their message (ChatStore matches via `matchReport`).
//   3. After a vision answer, `ingest` distills the analysis into `health`
//      facts (memory layer) so long-term markers persist beyond the chat.
//
//  Future: HealthKit / Google Fit feed the same marker pipeline.
//

import Foundation
import SwiftData
import os

@MainActor
@Observable
final class HealthStore {
    private let context: ModelContext
    private let runtime: LocalModelRuntime
    private let searchIndex: SearchIndex
    private let synthesizer = MemorySynthesizer()
    private let logger = Logger(subsystem: "com.AMS.Aranyak", category: "HealthStore")

    init(context: ModelContext, runtime: LocalModelRuntime, searchIndex: SearchIndex) {
        self.context = context
        self.runtime = runtime
        self.searchIndex = searchIndex
    }

    // MARK: - CRUD

    func create(name: String, kind: String, date: Date, imageData: Data) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        context.insert(HealthReport(name: trimmed, kind: kind, date: date, imageData: imageData))
        save()
    }

    func delete(_ report: HealthReport) {
        context.delete(report)
        save()
    }

    private var allReports: [HealthReport] {
        (try? context.fetch(FetchDescriptor<HealthReport>(sortBy: [SortDescriptor(\.date, order: .reverse)]))) ?? []
    }

    // MARK: - ASK integration

    /// Metadata-only lines for the prompt. The model is instructed to OFFER
    /// a relevant report by name - never to assume its contents.
    func promptSnapshot(limit: Int = 8) -> [String] {
        allReports.prefix(limit).map(\.promptLabel)
    }

    /// Consent detection: the user named a report in their message (e.g.
    /// "yes, check the blood report"). Matched when the message contains the
    /// report's name (or all its significant words). Nil = no consent given.
    func matchReport(in text: String) -> HealthReport? {
        let lowered = text.lowercased()
        return allReports.first { report in
            let name = report.name.lowercased()
            if lowered.contains(name) { return true }
            let words = name.split(separator: " ").map(String.init).filter { $0.count > 3 }
            guard !words.isEmpty else { return false }
            return words.allSatisfy { lowered.contains($0) }
        }
    }

    /// Post-analysis ingestion: distill the vision answer into `health` facts
    /// (marker name + value + flag, anchored to the report date) and stamp
    /// the report processed. Best-effort, off the reply path.
    func ingest(analysis: String, from report: HealthReport) async {
        let facts = await synthesizer.healthFacts(
            reportName: report.name,
            reportDate: report.dateLabel,
            analysis: analysis
        )
        if !facts.isEmpty {
            let embeddings = await runtime.embed(facts.map(\.text), kind: .document)
            let candidates = facts.map {
                SearchIndex.FactCandidate(text: $0.text, kind: "health", source: "health_report", sourceID: report.id)
            }
            try? await searchIndex.upsertFacts(candidates, embeddings: embeddings)
            logger.info("ingested \(facts.count) health markers from \(report.name, privacy: .public)")
        }
        report.processedAt = .now
        save()
    }

    private func save() {
        do {
            try context.save()
        } catch {
            logger.error("Failed to save health reports: \(error.localizedDescription, privacy: .public)")
        }
    }
}
