//
//  WebSearchService.swift
//  Aranyak
//
//  Privacy-gated web access for ASK. Three-stage "secretary" pipeline built
//  so a small on-device model gets accurate world facts:
//
//    1. PLAN   - Foundation Models decides whether the question actually
//                needs the web (most don't) and condenses it into a compact
//                search query. Heuristic fallback when FM is unavailable.
//    2. FETCH  - a SearchProvider returns titles + snippets. DuckDuckGo's
//                HTML endpoint is the keyless v1 provider; the protocol seam
//                lets a Brave/SearXNG/API provider slot in later.
//    3. GROUND - results are formatted as compact prompt lines the model
//                weaves in as uncited background (notes stay the only [n]
//                citation sources).
//
//  Nothing here runs unless the user turns the Settings toggle on - the only
//  bytes that ever leave the device are the condensed search query.
//

import Foundation
import FoundationModels
import os

// MARK: - Provider seam

struct WebResult: Sendable {
    let title: String
    let url: String
    let snippet: String
}

protocol SearchProvider: Sendable {
    func search(_ query: String, count: Int) async throws -> [WebResult]
}

// MARK: - Search plan (FM guided generation)

@Generable
struct GSearchPlan {
    @Guide(description: "true ONLY if answering well needs current events, prices, schedules, or general world facts that a personal journal could not contain. Personal, reflective, or journal questions are false.")
    var shouldSearch: Bool
    @Guide(description: "A compact 3-8 word web search query capturing the informational need. Empty when shouldSearch is false.")
    var query: String
}

// MARK: - Service

@MainActor
final class WebSearchService {
    static let userDefaultsKey = "aranyak.webSearchEnabled"
    static let maxResults = 4
    static let snippetLimit = 220

    private let provider: SearchProvider
    private let logger = Logger(subsystem: "com.AMS.Aranyak", category: "WebSearchService")

    init(provider: SearchProvider = DuckDuckGoProvider()) {
        self.provider = provider
    }

    var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: Self.userDefaultsKey)
    }

    private var planningIsAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    /// The full pipeline: plan → fetch → format. Returns [] when disabled,
    /// when the planner says the journal suffices, or on any failure  - 
    /// web search is always best-effort, never a blocker for the reply.
    func contextLines(for question: String, journalHadAnswer: Bool) async -> [String] {
        guard isEnabled else { return [] }

        guard let query = await plan(question: question, journalHadAnswer: journalHadAnswer) else {
            return []
        }

        do {
            let results = try await provider.search(query, count: Self.maxResults)
            return results.map { result in
                let snippet = String(result.snippet.prefix(Self.snippetLimit))
                let domain = URL(string: result.url)?.host?.replacingOccurrences(of: "www.", with: "") ?? ""
                return "\(result.title) (\(domain)): \(snippet)"
            }
        } catch {
            logger.warning("Web search failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    /// Decides IF the web is needed and condenses the query. FM when
    /// available; a conservative heuristic otherwise.
    private func plan(question: String, journalHadAnswer: Bool) async -> String? {
        if planningIsAvailable {
            let session = LanguageModelSession(
                instructions: """
                You are the research planner for a private journal assistant. \
                Decide whether answering needs a web search. The user's own \
                journal, feelings, plans, and memories NEVER need the web. \
                Current events, factual how-tos, schedules, prices, and \
                general world knowledge the journal can't hold DO — \
                especially when the journal had nothing relevant.
                """
            )
            let prompt = """
            Journal had relevant notes: \(journalHadAnswer ? "yes" : "no").
            Question: \(question)
            """
            do {
                let response = try await session.respond(to: prompt, generating: GSearchPlan.self)
                let plan = response.content
                let query = plan.query.trimmingCharacters(in: .whitespacesAndNewlines)
                return (plan.shouldSearch && !query.isEmpty) ? query : nil
            } catch {
                logger.warning("Search planning failed: \(error.localizedDescription, privacy: .public)")
                // fall through to the heuristic
            }
        }

        // Heuristic fallback: explicit web-ish asks only, no journal answer.
        let q = question.lowercased()
        let webCues = ["search", "look up", "latest", "news", "how do i", "how to", "what is", "who is", "when is", "price", "weather"]
        guard !journalHadAnswer, webCues.contains(where: q.contains) else { return nil }
        return question
            .replacingOccurrences(of: #"[?!.]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - DuckDuckGo provider (keyless v1)

/// Scrapes DuckDuckGo's HTML endpoint. No API key, no account - adequate for
/// grounding snippets. Swap for an API-backed provider via the seam if this
/// markup drifts.
struct DuckDuckGoProvider: SearchProvider {
    func search(_ query: String, count: Int) async throws -> [WebResult] {
        var components = URLComponents(string: "https://html.duckduckgo.com/html/")!
        components.queryItems = [URLQueryItem(name: "q", value: query)]

        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 8
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) AppleWebKit/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )

        let (data, _) = try await URLSession.shared.data(for: request)
        guard let html = String(data: data, encoding: .utf8) else { return [] }
        return Self.parse(html: html, count: count)
    }

    static func parse(html: String, count: Int) -> [WebResult] {
        let anchorPattern = #"class="result__a"[^>]*href="([^"]+)"[^>]*>(.*?)</a>"#
        let snippetPattern = #"class="result__snippet"[^>]*>(.*?)</a>"#

        let anchors = matches(of: anchorPattern, in: html)
        let snippets = matches(of: snippetPattern, in: html)

        var results: [WebResult] = []
        for (index, anchor) in anchors.prefix(count).enumerated() {
            guard anchor.count >= 3 else { continue }
            let url = resolveRedirect(anchor[1])
            let title = cleanHTML(anchor[2])
            let snippet = index < snippets.count && snippets[index].count >= 2
                ? cleanHTML(snippets[index][1])
                : ""
            guard !title.isEmpty else { continue }
            results.append(WebResult(title: title, url: url, snippet: snippet))
        }
        return results
    }

    /// DDG links go through /l/?uddg=<percent-encoded destination>.
    private static func resolveRedirect(_ href: String) -> String {
        guard let components = URLComponents(string: href.hasPrefix("//") ? "https:" + href : href),
              let target = components.queryItems?.first(where: { $0.name == "uddg" })?.value
        else { return href }
        return target
    }

    private static func cleanHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func matches(of pattern: String, in text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).map { match in
            (0..<match.numberOfRanges).map { i in
                guard let r = Range(match.range(at: i), in: text) else { return "" }
                return String(text[r])
            }
        }
    }
}
