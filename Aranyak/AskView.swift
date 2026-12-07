//
//  AskView.swift
//  Aranyak
//
//  ASK mode: a scrollable chat transcript with an empty state (logo +
//  suggestion chips), message bubbles, an animated typing indicator, and
//  tappable source chips under cited answers.
//

import SwiftUI
import SwiftData

struct AskView: View {
    var store: ChatStore
    /// Sends a suggestion chip as a message.
    var onSuggestion: (String) -> Void

    @Query private var allNotes: [Note]
    @State private var openedNote: Note?

    private var notesByID: [UUID: Note] {
        Dictionary(allNotes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    var body: some View {
        Group {
            if store.isEmpty {
                EmptyChatState(onSuggestion: onSuggestion)
                    .transition(.opacity)
            } else {
                ChatTranscript(
                    store: store,
                    resolveNote: { notesByID[$0] },
                    onOpenNote: { openedNote = $0 }
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(item: $openedNote) { note in
            NoteEditorView(note: note)
        }
    }
}

// MARK: - Empty state

private struct EmptyChatState: View {
    var onSuggestion: (String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            Spacer()

            VStack(spacing: 10) {
                Image(systemName: "leaf.fill")
                    .font(.system(size: 38))
                    .foregroundStyle(Color.accentColor)

                Text("Aranyak")
                    .font(.system(size: 34, weight: .bold))
                    .fontDesign(.serif)

                Text("At your service — your journal, your plans, your week.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }

            Spacer()

            VStack(spacing: 10) {
                ForEach(ChatSuggestion.all, id: \.self) { suggestion in
                    Button {
                        Haptics.send()
                        onSuggestion(suggestion)
                    } label: {
                        Text(suggestion)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 14)
                            .background(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(Theme.surface)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(Theme.hairline, lineWidth: 1)
                            )
                            .letterpress()
                    }
                    .buttonStyle(.pressable)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        }
    }
}

// MARK: - Transcript

private struct ChatTranscript: View {
    var store: ChatStore
    var resolveNote: (UUID) -> Note?
    var onOpenNote: (Note) -> Void

    private let typingAnchor = "typing-anchor"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 14) {
                    ForEach(store.messages) { message in
                        MessageRow(message: message, resolveNote: resolveNote, onOpenNote: onOpenNote)
                            .id(message.id)
                            .transition(.opacity)
                    }

                    if let streaming = store.streamingText {
                        HStack {
                            StreamingBubble(text: streaming)
                            Spacer(minLength: 48)
                        }
                        .id(typingAnchor)
                        .transition(.opacity)
                    } else if store.isTyping {
                        HStack {
                            TypingIndicator()
                            Spacer(minLength: 0)
                        }
                        .id(typingAnchor)
                        .transition(.opacity)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: store.messages.count) {
                scrollToBottom(proxy)
            }
            .onChange(of: store.isTyping) {
                scrollToBottom(proxy)
            }
            .onChange(of: store.streamingText) {
                scrollToBottom(proxy)
            }
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.25)) {
            if store.isTyping || store.streamingText != nil {
                proxy.scrollTo(typingAnchor, anchor: .bottom)
            } else if let last = store.messages.last {
                proxy.scrollTo(last.id, anchor: .bottom)
            }
        }
    }
}

// MARK: - Message bubble

private struct MessageRow: View {
    let message: ChatMessage
    var resolveNote: (UUID) -> Note?
    var onOpenNote: (Note) -> Void

    var body: some View {
        HStack {
            if message.isUser { Spacer(minLength: 48) }

            VStack(alignment: message.isUser ? .trailing : .leading, spacing: 6) {
                Text(message.text)
                    .font(.subheadline)
                    .foregroundStyle(message.isUser ? Color.white : Color.primary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(bubbleBackground)

                if !message.isUser, !message.citedNoteIDs.isEmpty {
                    sources
                }

                HStack(spacing: 4) {
                    Text(message.timeString)
                    if !message.isUser, let engine = message.engineLabel {
                        Text("· \(engine)")
                    }
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 4)
            }

            if !message.isUser { Spacer(minLength: 48) }
        }
    }

    private var sources: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(message.citedNoteIDs.enumerated()), id: \.element) { index, id in
                    if let note = resolveNote(id) {
                        Button {
                            Haptics.tick()
                            onOpenNote(note)
                        } label: {
                            HStack(spacing: 4) {
                                Text("\(index + 1)")
                                    .font(.caption2).fontWeight(.bold)
                                Text(note.displayTitle)
                                    .font(.caption2)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Theme.fern))
                            .overlay(Capsule().stroke(Color.accentColor.opacity(0.25), lineWidth: 1))
                            .foregroundStyle(Color.accentColor)
                        }
                        .buttonStyle(.pressable)
                    }
                }
            }
            .padding(.horizontal, 2)
        }
    }

    @ViewBuilder
    private var bubbleBackground: some View {
        if message.isUser {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Theme.canopy)
        } else {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Theme.surface)
        }
    }
}

// MARK: - Streaming bubble

/// The assistant reply while it's still arriving - same visual language as a
/// finished assistant bubble, with a soft moss cursor dot marking liveness.
private struct StreamingBubble: View {
    let text: String

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(Color.primary)
            Circle()
                .fill(Theme.moss)
                .frame(width: 7, height: 7)
                .padding(.bottom, 4)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Theme.surface)
        )
    }
}

// MARK: - Typing indicator

struct TypingIndicator: View {
    @State private var animating = false

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(Color.secondary)
                    .frame(width: 7, height: 7)
                    .offset(y: animating ? -3 : 3)
                    .animation(
                        .easeInOut(duration: 0.5)
                            .repeatForever(autoreverses: true)
                            .delay(Double(index) * 0.18),
                        value: animating
                    )
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Theme.surface)
        )
        .onAppear { animating = true }
    }
}
