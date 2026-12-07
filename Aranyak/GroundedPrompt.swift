//
//  GroundedPrompt.swift
//  Aranyak
//
//  Builds the prompt for ASK: recent conversation history (so follow-ups keep
//  their referents), the retrieved notes numbered for citation, and the
//  question. The model is told to answer ONLY from the notes and to never
//  invent personal facts - the two changes that curb confabulation. Snippets
//  and history are capped so the whole prompt stays well within FM's 4K window.
//

import Foundation

enum GroundedPrompt {
    static let maxPassages = 5
    static let snippetCharacterLimit = 400
    /// Broad/synthesis queries pull one passage from every note (up to this many)
    /// with shorter snippets, so coverage spans the whole journal.
    static let maxBroadNotes = 12
    static let broadSnippetCharacterLimit = 240
    static let maxHistoryTurns = 6
    static let historyCharacterLimit = 220
    static let summaryCharacterLimit = 600
    static let maxFactLines = 12
    static let factCharacterLimit = 140
    static let maxHabitLines = 8
    static let maxEventLines = 8
    static let maxTaskLines = 10
    static let maxHealthReportLines = 8
    static let maxWebLines = 4

    /// One prior turn of the conversation, as a plain value (no SwiftData).
    struct Turn: Sendable {
        let isUser: Bool
        let text: String
    }

    /// - Parameter synthesize: when true (broad/overview questions), the model
    ///   is told to weave together MANY notes for wide coverage rather than
    ///   answering from one.
    /// - Parameter summary: rolling conversation summary. When present, only
    ///   the last 1-2 raw turns are included to keep the prompt tight.
    /// - Parameter facts: memory facts (identity core + query-matched).
    static func build(
        question: String,
        passages: [RetrievedPassage],
        history: [Turn] = [],
        synthesize: Bool = false,
        summary: String? = nil,
        facts: [String] = [],
        habits: [String] = [],
        events: [String] = [],
        tasks: [String] = [],
        healthReports: [String] = [],
        web: [String] = []
    ) -> String {
        var lines: [String] = [persona, ""]
        lines.append("Today is \(Self.dateString(Date())).")
        lines.append("")

        if synthesize {
            lines.append("The numbered notes below are a broad sample of the user's journal. Draw on AS MANY of them as are relevant to give a wide, well-rounded picture — weave the different threads together; don't fixate on one note. After a sentence that draws on a note, add its number, e.g. [1], and aim to reference several different notes.")
        } else {
            lines.append("Use the notes below to answer — they're the user's own words and memories. Write naturally in your own words (don't quote or list them back); after a sentence that draws on a note, add its number, e.g. [1].")
        }

        lines.append("Ground personal claims in the notes — don't invent things about the user that aren't there. If the notes don't cover something, just say so warmly and keep the conversation going; you can still use general knowledge for non-personal things.")
        lines.append("Each note is dated. Reason about time relative to today: a note's \"tomorrow\"/\"yesterday\"/\"today\" is relative to THAT note's date — so something an older note planned for \"tomorrow\" has most likely already happened by now.")
        lines.append("Cite ONLY the notes listed below that you actually use for THIS answer — don't re-cite notes from earlier in the conversation.")
        lines.append("Answer the new question directly; don't repeat what you already said earlier in the conversation.")
        lines.append("")

        appendMemory(facts: facts, habits: habits, events: events, tasks: tasks, healthReports: healthReports, to: &lines)
        appendWeb(web, to: &lines)
        appendHistory(history, summary: summary, to: &lines)
        lines.append("Notes:")
        for (index, passage) in passages.enumerated() {
            lines.append("[\(index + 1)] \(passage.note.displayTitle) — \(Self.dateString(passage.note.createdAt)): \(passage.snippet)")
        }
        lines.append("")
        lines.append("Question: \(question)")
        return lines.joined(separator: "\n")
    }

    /// Prompt for when no note is relevant. The model may answer general,
    /// non-personal questions, but must NOT fabricate personal history.
    static func buildGeneral(
        question: String,
        history: [Turn] = [],
        summary: String? = nil,
        facts: [String] = [],
        habits: [String] = [],
        events: [String] = [],
        tasks: [String] = [],
        healthReports: [String] = [],
        web: [String] = []
    ) -> String {
        var lines: [String] = [
            persona,
            "",
            "Today is \(Self.dateString(Date())).",
            "",
            "The user's journal doesn't have notes relevant to this. Don't invent personal facts about them. If it's a general question, answer it naturally and briefly; otherwise let them know — warmly — that you don't have anything in their journal about it yet, and stay engaged.",
            ""
        ]
        appendMemory(facts: facts, habits: habits, events: events, tasks: tasks, healthReports: healthReports, to: &lines)
        appendWeb(web, to: &lines)
        appendHistory(history, summary: summary, to: &lines)
        lines.append("Question: \(question)")
        return lines.joined(separator: "\n")
    }

    /// Web results are uncited background like the memory block - the model
    /// names the site in prose when it leans on one; [n] stays notes-only.
    private static func appendWeb(_ web: [String], to lines: inout [String]) {
        guard !web.isEmpty else { return }
        lines.append("Fresh web results (for current or general facts; mention the site naturally when you rely on one — these are NOT citable notes):")
        for line in web.prefix(maxWebLines) {
            lines.append("- \(line)")
        }
        lines.append("")
    }

    // MARK: - Private

    private static let promptDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE d MMM yyyy"
        return formatter
    }()

    private static func dateString(_ date: Date) -> String {
        promptDateFormatter.string(from: date)
    }

    private static let persona = """
    You are Aranyak — a warm, perceptive companion the user talks with in private. You have access to the user's own journal notes (below) and draw on them to give grounded, personal answers.

    CRITICAL: the notes are the USER's journal, written by them in the first person. When a note says "I…", that "I" is the USER, not you. Never claim the user's experiences, feelings, plans, or thoughts as your own. Speak about the user's life in the second person — "you felt off", "you're heading to Lucknow", "you've been thinking about attention" — and use "I" only for yourself, the companion (e.g. "I noticed in your notes that…").

    Be warm, natural, and concise — a trusted friend, never clinical. Reply with just your message — no preamble, labels, or restating the question.

    Never announce your machinery: don't say "based on your notes", "according to the context", or "the information provided" — you simply KNOW the user, the way a close friend does. Weave what you know in naturally.
    """

    /// Emits the memory block (facts + today's habits + upcoming calendar
    /// events) before notes. These are uncited background context - the model
    /// is told to use them for understanding and to pick only what's
    /// relevant, not as citation sources.
    private static func appendMemory(
        facts: [String],
        habits: [String] = [],
        events: [String] = [],
        tasks: [String] = [],
        healthReports: [String] = [],
        to lines: inout [String]
    ) {
        let hasFacts = !facts.isEmpty
        let hasHabits = !habits.isEmpty
        let hasEvents = !events.isEmpty
        let hasTasks = !tasks.isEmpty
        let hasHealth = !healthReports.isEmpty

        guard hasFacts || hasHabits || hasEvents || hasTasks || hasHealth else { return }

        lines.append("Use the background below (what you know about the user, their habits, their calendar) to understand them and connect related parts of their life. Draw on only the pieces relevant to THIS question; cite only the numbered notes.")

        if hasFacts {
            lines.append("What you know about the user:")
            for fact in facts.prefix(maxFactLines) {
                lines.append("- \(String(fact.prefix(factCharacterLimit)))")
            }
            lines.append("")
        }

        if hasHabits {
            lines.append("Their habit tracker today:")
            for habit in habits.prefix(maxHabitLines) {
                lines.append("- \(habit)")
            }
            lines.append("")
        }

        if hasEvents {
            lines.append("Their upcoming calendar:")
            for event in events.prefix(maxEventLines) {
                lines.append("- \(event)")
            }
            lines.append("")
        }

        if hasTasks {
            lines.append("Their open tasks:")
            for task in tasks.prefix(maxTaskLines) {
                lines.append("- \(task)")
            }
            lines.append("")
        }

        if hasHealth {
            lines.append("Medical reports they have on file (you have NOT seen their contents — only these labels). If one could genuinely inform this answer, ASK the user whether you should look at it, naming it exactly; never assume what's in it:")
            for report in healthReports.prefix(maxHealthReportLines) {
                lines.append("- \(report)")
            }
            lines.append("")
        }
    }

    /// Emits conversation context. When a rolling `summary` is provided, it is
    /// emitted first and only the last 2 raw turns are appended (keeps the
    /// prompt well within FM's 4K window). Without a summary, up to
    /// `maxHistoryTurns` raw turns are included as before.
    private static func appendHistory(_ history: [Turn], summary: String?, to lines: inout [String]) {
        let hasSummary = summary.map { !$0.isEmpty } ?? false

        if hasSummary, let summary {
            lines.append("Conversation summary: \(summary.prefix(summaryCharacterLimit))")
            lines.append("")
        }

        let rawTurns = history.suffix(hasSummary ? 2 : maxHistoryTurns)
        guard !rawTurns.isEmpty else { return }

        lines.append(hasSummary ? "Recent exchange:" : "Conversation so far:")
        for turn in rawTurns {
            let who = turn.isUser ? "You" : "Aranyak"
            let text = sanitize(turn.text).prefix(historyCharacterLimit)
            guard !text.isEmpty else { continue }
            lines.append("\(who): \(text)")
        }
        lines.append("")
    }

    /// Strips stale `[n]` citation markers from prior assistant turns so the
    /// model doesn't reuse old numbers that no longer map to the current notes.
    private static func sanitize(_ text: String) -> String {
        text.replacingOccurrences(of: #"\[\d+\]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
