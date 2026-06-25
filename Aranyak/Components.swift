//
//  Components.swift
//  Aranyak
//
//  Shared UI: the fixed header, the bottom composer, the TELL/ASK toggle,
//  and the search field. These stay mounted across mode changes.
//

import SwiftUI

// MARK: - Keyboard dismissal

extension View {
    /// Dismisses the keyboard when the user taps an empty area. A plain
    /// `onTapGesture` defers to child controls, so buttons and text fields
    /// still receive their own taps — only taps that hit nothing dismiss.
    func dismissKeyboardOnTap() -> some View {
        onTapGesture {
            UIApplication.shared.sendAction(
                #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil
            )
        }
    }
}

// MARK: - Header

struct HeaderBar: View {
    let mode: ComposerMode
    var onLeading: () -> Void   // profile (TELL) / menu (ASK)
    var onTrailing: () -> Void  // filter (TELL) / new chat (ASK)

    var body: some View {
        HStack {
            Button(action: onLeading) {
                if mode == .tell {
                    Circle()
                        .fill(Color(.systemGray4))
                        .frame(width: 38, height: 38)
                        .overlay(
                            Image(systemName: "person.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(.secondary)
                        )
                } else {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 38, height: 38)
                }
            }
            .buttonStyle(.plain)

            Spacer()

            Text("Aranyak")
                .font(.headline)
                .fontWeight(.semibold)

            Spacer()

            Button(action: onTrailing) {
                Image(systemName: mode == .tell ? "line.3.horizontal.decrease.circle" : "square.and.pencil")
                    .font(.system(size: mode == .tell ? 24 : 21))
                    .foregroundStyle(.primary)
                    .frame(width: 38, height: 38)
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - Search (TELL mode)

struct SearchBar: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16))
                .foregroundStyle(.secondary)

            TextField("quickly search your notes", text: $text)
                .font(.subheadline)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
    }
}

// MARK: - Composer (fixed bottom bar)

struct ComposerBar: View {
    @Binding var text: String
    @Binding var mode: ComposerMode
    var onSend: () -> Void

    @State private var dictation = DictationController()

    private var hasText: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var trailingIcon: String {
        if dictation.isRecording { return "stop.fill" }
        if dictation.isProcessing { return "ellipsis" }
        return hasText ? "arrow.up" : "mic.fill"
    }

    var body: some View {
        VStack(spacing: 12) {
            ModeToggle(mode: $mode)

            if dictation.isRecording || dictation.isProcessing {
                statusBanner
            }

            HStack(spacing: 12) {
                TextField(mode == .tell ? "tell me about your day…" : "ask anything...",
                          text: $text, axis: .vertical)
                    .font(.subheadline)
                    .lineLimit(1...4)
                    .onSubmit(onSend)
                    .disabled(dictation.isBusy)

                Button(action: handleTrailing) {
                    ZStack {
                        Circle()
                            .fill(dictation.isRecording ? Color.red : Color.accentColor)
                            .frame(width: 38, height: 38)
                        Image(systemName: trailingIcon)
                            .font(.system(size: 17, weight: hasText ? .semibold : .regular))
                            .foregroundStyle(.white)
                    }
                }
                .disabled(dictation.isProcessing)
            }
            .padding(.leading, 16)
            .padding(.trailing, 6)
            .padding(.vertical, 6)
            .background(
                Capsule(style: .continuous)
                    .fill(Color(.secondarySystemGroupedBackground))
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(dictation.isRecording ? Color.red.opacity(0.5) : Color(.systemGray4),
                            lineWidth: 1)
            )
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 8)
        .background(.bar)
        .animation(.easeInOut(duration: 0.2), value: dictation.status)
        .onAppear {
            dictation.onTranscript = { transcript in
                let separator = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : " "
                text += separator + transcript
            }
        }
    }

    private var statusBanner: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(dictation.isRecording ? Color.red : Color.secondary)
                .frame(width: 7, height: 7)
            Text(dictation.isRecording ? "Recording \(dictation.elapsedString)…" : "Transcribing…")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 4)
        .transition(.opacity)
    }

    private func handleTrailing() {
        if dictation.isRecording {
            Task { await dictation.stopAndTranscribe() }
        } else if hasText {
            onSend()
        } else {
            Task { await dictation.start() }
        }
    }
}

// MARK: - TELL composer (note affordances)

/// The bottom bar in TELL mode. Instead of an inline message box, it offers
/// two clear ways into the full-page note editor: write or speak.
struct TellComposerBar: View {
    @Binding var mode: ComposerMode
    var onWrite: () -> Void
    var onSpeak: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            ModeToggle(mode: $mode)

            HStack(spacing: 12) {
                NoteAffordance(
                    icon: "square.and.pencil",
                    label: "Write a note",
                    filled: true,
                    action: onWrite
                )
                NoteAffordance(
                    icon: "mic.fill",
                    label: "Speak a note",
                    filled: false,
                    action: onSpeak
                )
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 8)
        .background(.bar)
    }
}

private struct NoteAffordance: View {
    let icon: String
    let label: String
    let filled: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                Text(label)
                    .font(.subheadline)
                    .fontWeight(.semibold)
            }
            .foregroundStyle(filled ? Color.white : Color.accentColor)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(
                Capsule(style: .continuous)
                    .fill(filled ? Color.accentColor : Color.accentColor.opacity(0.12))
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - TELL / ASK toggle

struct ModeToggle: View {
    @Binding var mode: ComposerMode

    var body: some View {
        HStack(spacing: 4) {
            ForEach(ComposerMode.allCases, id: \.self) { item in
                let isSelected = mode == item
                Button {
                    withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
                        mode = item
                    }
                } label: {
                    Text(item.rawValue)
                        .font(.caption)
                        .fontWeight(.semibold)
                        .tracking(1)
                        .foregroundStyle(isSelected ? Color.white : Color.secondary)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 8)
                        .background(
                            Capsule(style: .continuous)
                                .fill(isSelected ? Color.accentColor : Color.clear)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(
            Capsule(style: .continuous)
                .fill(Color(.tertiarySystemGroupedBackground))
        )
    }
}
