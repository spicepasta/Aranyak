//
//  ChatStore.swift
//  Aranyak
//
//  ASK mode state, backed by SwiftData. Owns the active conversation and CRUD
//  over the sidebar history. Replies are grounded answers from the on-device
//  model over retrieved notes, with citations. When the model is unavailable
//  (e.g. the simulator), it falls back to listing the most relevant notes.
//

import SwiftUI
import SwiftData
import os

@MainActor
@Observable
final class ChatStore {
    private let context: ModelContext
    private let retriever: Retriever
    private let runtime: LocalModelRuntime
    /// Optional life-context sources (habits + calendar). Snapshotted per
    /// reply on the main actor - never queried on the generation hot path.
    private let habitStore: HabitStore?
    private let calendarManager: CalendarManager?
    private let taskStore: TaskStore?
    private let healthStore: HealthStore?
    private let eventIntentParser = EventIntentParser()
    private let webSearch = WebSearchService()
    private let logger = Logger(subsystem: "com.AMS.Aranyak", category: "ChatStore")

    var activeConversation: Conversation?
    var isTyping = false
    /// The in-flight assistant reply, updated as snapshots stream in. nil when
    /// no reply is streaming. AskView renders this as a live bubble; the final
    /// text lands as a persisted ChatMessage and this resets to nil.
    var streamingText: String?

    /// In-flight reply work so a rapid New Chat / select cancels it.
    private var replyTask: Task<Void, Never>?

    init(
        context: ModelContext,
        retriever: Retriever,
        runtime: LocalModelRuntime,
        habitStore: HabitStore? = nil,
        calendarManager: CalendarManager? = nil,
        taskStore: TaskStore? = nil,
        healthStore: HealthStore? = nil
    ) {
        self.context = context
        self.retriever = retriever
        self.runtime = runtime
        self.habitStore = habitStore
        self.calendarManager = calendarManager
        self.taskStore = taskStore
        self.healthStore = healthStore
    }

    // MARK: - Derived

    var messages: [ChatMessage] {
        (activeConversation?.messages ?? []).sorted { $0.date < $1.date }
    }

    var isEmpty: Bool { messages.isEmpty && !isTyping }

    var activeID: PersistentIdentifier? { activeConversation?.persistentModelID }

    // MARK: - Actions

    func send(_ rawText: String) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        let conversation = activeConversation ?? createConversation(firstMessage: text)
        activeConversation = conversation

        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
            let message = ChatMessage(text: text, isUser: true, conversation: conversation)
            context.insert(message)
            conversation.updatedAt = .now
        }
        save()

        // Consent route: the user named a health report - this is the ONE
        // path where a report image goes to the API (see HealthStore).
        if let healthStore, OpenAICloudConfig.isConfigured,
           let report = healthStore.matchReport(in: text) {
            scheduleHealthReply(for: text, report: report, in: conversation, health: healthStore)
            return
        }

        // Action route: scheduling requests go to the calendar, not retrieval.
        // The heuristic is cheap; the FM parse runs only when it fires.
        if let calendarManager, eventIntentParser.isAvailable, EventIntentParser.looksLikeEventRequest(text) {
            scheduleEventCreation(for: text, in: conversation, calendar: calendarManager)
            return
        }

        scheduleReply(for: text, in: conversation)
    }

    /// Vision pass over a named health report: answers the user's question
    /// from the actual document, then (fire-and-forget) distills its markers
    /// into `health` memory facts via HealthStore.ingest.
    private func scheduleHealthReply(for text: String, report: HealthReport, in conversation: Conversation, health: HealthStore) {
        replyTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) { isTyping = true }

        replyTask = Task { [weak self] in
            guard let self else { return }

            let replyText: String
            if let imageData = report.imageData {
                let prompt = """
                The user shared their medical report "\(report.name)" dated \(report.dateLabel) (attached) and asked:
                \(text)

                Read the report carefully. Answer their question personally and warmly using the concrete values in it (name markers and values). Flag anything clearly out of range. You are a companion, not a doctor — suggest discussing significant findings with one. Reply with just your message.
                """
                do {
                    replyText = try await CloudInferenceEngine().analyzeImage(prompt: prompt, imageJPEG: imageData)
                } catch {
                    self.logger.error("Health vision failed: \(error.localizedDescription, privacy: .public)")
                    replyText = "I couldn't read \(report.name) just now — mind trying again in a moment?"
                }
            } else {
                replyText = "I have \(report.name) on file but its image seems to be missing — try re-adding it in TODAY."
            }

            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                self.isTyping = false
                let message = ChatMessage(
                    text: replyText, isUser: false, citedNoteIDs: [],
                    engineLabel: OpenAICloudConfig.chatModel, conversation: conversation
                )
                self.context.insert(message)
                conversation.updatedAt = .now
            }
            self.save()

            // Off the reply path: persist the report's markers as memory facts.
            if report.imageData != nil, replyText.count > 80 {
                Task { await health.ingest(analysis: replyText, from: report) }
            }
        }
    }

    /// Parses a scheduling request and writes the event to the calendar of
    /// choice, replying with a deterministic confirmation (no generation).
    /// Falls back to the normal reply path when the parse fails - the message
    /// may have been a question about events, not a request to create one.
    private func scheduleEventCreation(for text: String, in conversation: Conversation, calendar: CalendarManager) {
        replyTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) { isTyping = true }

        replyTask = Task { [weak self] in
            guard let self else { return }

            guard let intent = await self.eventIntentParser.parse(text) else {
                guard !Task.isCancelled else { return }
                self.scheduleReply(for: text, in: conversation)
                return
            }

            let reply: String
            if !calendar.isAuthorized {
                reply = "I can put \"\(intent.title)\" on your calendar once it's connected — open GROW and tap Connect calendar, then ask me again."
            } else if let calendarName = await calendar.addEvent(
                title: intent.title, start: intent.start, end: intent.end,
                notes: "Added by Aranyak", calendarHint: intent.calendarHint
            ) {
                Haptics.success()
                reply = "On your calendar — \(intent.title), \(Self.eventTimeString(start: intent.start, end: intent.end)), \(calendarName)."
            } else {
                reply = "I couldn't save that event — mind trying again with a date and time?"
            }

            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                self.isTyping = false
                let message = ChatMessage(
                    text: reply, isUser: false, citedNoteIDs: [],
                    engineLabel: "Calendar", conversation: conversation
                )
                self.context.insert(message)
                conversation.updatedAt = .now
            }
            self.save()
        }
    }

    private static func eventTimeString(start: Date, end: Date) -> String {
        let day = DateFormatter()
        day.dateFormat = "EEE d MMM"
        let time = DateFormatter()
        time.timeStyle = .short
        time.dateStyle = .none
        return "\(day.string(from: start)) \(time.string(from: start))–\(time.string(from: end))"
    }

    func newChat() {
        replyTask?.cancel()
        withAnimation(.easeInOut(duration: 0.25)) {
            isTyping = false
            streamingText = nil
            activeConversation = nil
        }
    }

    func select(_ conversation: Conversation) {
        replyTask?.cancel()
        withAnimation(.easeInOut(duration: 0.25)) {
            isTyping = false
            streamingText = nil
            activeConversation = conversation
        }
    }

    func delete(_ conversation: Conversation) {
        Haptics.warning()
        if conversation.persistentModelID == activeConversation?.persistentModelID {
            newChat()
        }
        context.delete(conversation)
        save()
    }

    // MARK: - Reply

    private func scheduleReply(for query: String, in conversation: Conversation) {
        replyTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) { isTyping = true }

        // Snapshot prior turns (everything before the just-added query) as plain
        // values, so the model has conversational context for follow-ups.
        // Exclude the "Notes only" fallback replies from history - feeding the
        // model its own "Most related notes: …" dumps makes it parrot that
        // scaffolding back into later answers.
        let history = conversation.messages
            .sorted { $0.date < $1.date }
            .dropLast()
            .filter { $0.isUser || $0.engineLabel != "Notes only" }
            .suffix(GroundedPrompt.maxHistoryTurns)
            .map { GroundedPrompt.Turn(isUser: $0.isUser, text: $0.text) }

        let scope = QueryScope.classify(query)
        let existingSummary = conversation.summary

        // Life-context snapshots, taken synchronously on the main actor: the
        // habit lines come from SwiftData, the event lines from the calendar
        // manager's cached window. Cheap reads - no model call, no EventKit
        // round-trip - so the reply path stays embed + generate.
        let habitLines = habitStore?.promptSnapshot() ?? []
        let eventLines = calendarManager?.promptSnapshot() ?? []
        let taskLines = taskStore?.promptSnapshot() ?? []
        let healthLines = healthStore?.promptSnapshot() ?? []

        replyTask = Task { [weak self] in
            guard let self else { return }
            // One embed serves both note retrieval and the fact lookup.
            let (passages, memory) = await self.retriever.retrieveWithMemory(query, scope: scope)
            // Opt-in web augmentation: plans (FM), fetches, and formats - or
            // returns [] instantly when the toggle is off or unneeded.
            let webLines = await self.webSearch.contextLines(for: query, journalHadAnswer: !passages.isEmpty)
            let reply = await self.composeReply(
                query: query,
                passages: passages,
                history: history,
                synthesize: scope == .broad,
                summary: existingSummary,
                facts: memory.facts,
                habits: habitLines,
                events: eventLines,
                tasks: taskLines,
                healthReports: healthLines,
                web: webLines
            )
            guard !Task.isCancelled else { return }

            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                self.isTyping = false
                self.streamingText = nil
                let message = ChatMessage(
                    text: reply.text,
                    isUser: false,
                    citedNoteIDs: reply.citedNoteIDs,
                    engineLabel: reply.engineLabel,
                    conversation: conversation
                )
                self.context.insert(message)
                conversation.updatedAt = .now
            }
            self.save()

            // Fire-and-forget: update the rolling summary after every assistant
            // reply. Starts only once there are enough turns to be worth it.
            Task { [weak self] in await self?.updateSummary(for: conversation) }
        }
    }

    private func composeReply(
        query: String,
        passages: [RetrievedPassage],
        history: [GroundedPrompt.Turn],
        synthesize: Bool,
        summary: String? = nil,
        facts: [String] = [],
        habits: [String] = [],
        events: [String] = [],
        tasks: [String] = [],
        healthReports: [String] = [],
        web: [String] = []
    ) async -> (text: String, citedNoteIDs: [UUID], engineLabel: String) {
        guard await runtime.generationIsAvailable() else {
            return (Self.fallbackText(for: passages), [], "Notes only")
        }

        // No relevant notes: answer general knowledge only (no personal facts).
        // Otherwise ground the answer in the retrieved passages and cite them.
        let prompt = passages.isEmpty
            ? GroundedPrompt.buildGeneral(question: query, history: history, summary: summary, facts: facts, habits: habits, events: events, tasks: tasks, healthReports: healthReports, web: web)
            : GroundedPrompt.build(question: query, passages: passages, history: history, synthesize: synthesize, summary: summary, facts: facts, habits: habits, events: events, tasks: tasks, healthReports: healthReports, web: web)
        do {
            // Stream cumulative snapshots into the live bubble. Citations are
            // processed per snapshot (cheap regex) so [n] markers render as
            // clean numbers while the text is still arriving.
            var finalText = ""
            let stream = await runtime.generateStream(prompt: prompt)
            for try await snapshot in stream {
                guard !Task.isCancelled else { break }
                finalText = snapshot
                let display = passages.isEmpty
                    ? snapshot
                    : CitationParser.process(snapshot, passages: passages).text
                if !display.isEmpty {
                    if self.streamingText == nil { Haptics.firstWord() }
                    self.isTyping = false
                    self.streamingText = display
                }
            }

            let label = await runtime.currentEngineLabel()
            guard !passages.isEmpty else { return (finalText, [], label) }
            let processed = CitationParser.process(finalText, passages: passages)
            return (processed.text, processed.citedNoteIDs, label)
        } catch {
            logger.error("Generation failed: \(error.localizedDescription, privacy: .public)")
            return (Self.fallbackText(for: passages), [], "Notes only")
        }
    }

    #if DEBUG
    /// Runs the retrieval eval over the current corpus (Retriever lives here).
    func runRetrievalEval() async -> EvalReport {
        await EvalHarness.runAndLog(retriever: retriever)
    }
    #endif

    // MARK: - Rolling summary

    /// Builds or refreshes the rolling summary for a conversation. Called
    /// fire-and-forget after every assistant reply. Best-effort: any failure
    /// leaves the existing summary unchanged.
    ///
    /// Only runs when:
    /// - The conversation has at least 4 messages (2 exchanges worth summarizing)
    /// - The summary is nil OR the message count grew by ≥ 2 since last update
    private func updateSummary(for conversation: Conversation) async {
        guard await runtime.generationIsAvailable() else { return }

        let messages = conversation.messages.sorted { $0.date < $1.date }
        guard messages.count >= 4 else { return }

        // Rate-limit: only re-summarize when meaningful new turns have arrived.
        // We approximate "since last summary" by counting all messages - good
        // enough for throttling; no separate counter needed.
        let existingSummary = conversation.summary
        if existingSummary != nil {
            // Already have a summary - only refresh every 2 new turns (4 msgs = 2 turns).
            // Use message count parity as a cheap proxy.
            guard messages.count % 2 == 0 else { return }
        }

        let turns = messages
            .filter { $0.isUser || $0.engineLabel != "Notes only" }
            .suffix(8)
            .map { ($0.isUser ? "User" : "Aranyak") + ": " + $0.text.prefix(200) }
            .joined(separator: "\n")

        let prior = existingSummary.map { "Prior summary: \($0)\n\n" } ?? ""
        let prompt = """
        You are a summarizer. Read this conversation and write a single compact paragraph (under 80 words) that captures the key topics, what was discussed, and any decisions or feelings expressed. Be specific — this summary will be used in place of the raw history to keep future replies coherent.

        \(prior)Conversation:
        \(turns)

        Summary:
        """

        guard let summary = try? await runtime.generate(prompt: prompt) else { return }
        let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        conversation.summary = trimmed
        save()
    }

    // MARK: - Export

    /// Renders a conversation as plain text (with cited note titles) for export.
    func exportText(for conversation: Conversation) -> String {
        let notes = (try? context.fetch(FetchDescriptor<Note>())) ?? []
        let titlesByID = Dictionary(notes.map { ($0.id, $0.displayTitle) }, uniquingKeysWith: { first, _ in first })

        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short

        var lines = [conversation.title, formatter.string(from: conversation.createdAt), String(repeating: "—", count: 24), ""]
        for message in conversation.messages.sorted(by: { $0.date < $1.date }) {
            lines.append("\(message.isUser ? "You" : "Aranyak"): \(message.text)")
            if !message.isUser {
                let titles = message.citedNoteIDs.compactMap { titlesByID[$0] }
                if !titles.isEmpty { lines.append("  Sources: \(titles.joined(separator: ", "))") }
            }
            lines.append("")
        }
        lines.append("Exported from Aranyak")
        return lines.joined(separator: "\n")
    }

    /// Writes the conversation to a temporary `.txt` and returns its URL, for a
    /// share sheet ("Save to Files", Mail, etc.). nil if writing fails.
    func exportFileURL(for conversation: Conversation) -> URL? {
        let safe = conversation.title
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: "-")
        let name = String((safe.isEmpty ? "aranyak-chat" : safe).prefix(40))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).txt")
        do {
            try exportText(for: conversation).write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            logger.error("Chat export failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    static func fallbackText(for passages: [RetrievedPassage]) -> String {
        guard !passages.isEmpty else {
            return "I couldn't find any notes related to that yet."
        }
        let list = passages.enumerated()
            .map { "\($0.offset + 1). \($0.element.note.displayTitle)" }
            .joined(separator: "\n")
        return "Most related notes:\n\(list)"
    }

    // MARK: - Private

    private func createConversation(firstMessage: String) -> Conversation {
        let conversation = Conversation(title: Conversation.makeTitle(from: firstMessage))
        context.insert(conversation)
        return conversation
    }

    private func save() {
        do {
            try context.save()
        } catch {
            logger.error("Failed to save chat context: \(error.localizedDescription, privacy: .public)")
        }
    }
}
