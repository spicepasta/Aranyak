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
    /// still receive their own taps - only taps that hit nothing dismiss.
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
                if mode == .ask {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 38, height: 38)
                } else {
                    Circle()
                        .fill(Theme.fern)
                        .frame(width: 38, height: 38)
                        .overlay(
                            Image(systemName: "person.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(Color.accentColor)
                        )
                }
            }
            .buttonStyle(.pressable)

            Spacer()

            HStack(spacing: 6) {
                Image(systemName: "leaf.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.accentColor)
                Text("Aranyak")
                    .font(.headline)
                    .fontWeight(.semibold)
                    .fontDesign(.serif)
            }

            Spacer()

            Button(action: onTrailing) {
                Image(systemName: trailingIcon)
                    .font(.system(size: mode == .tell ? 24 : 21))
                    .foregroundStyle(.primary)
                    .frame(width: 38, height: 38)
            }
            .buttonStyle(.pressable)
        }
    }

    private var trailingIcon: String {
        switch mode {
        case .tell: return "line.3.horizontal.decrease.circle"
        case .grow: return "plus.circle"
        case .ask:  return "square.and.pencil"
        }
    }
}

// MARK: - GROW bar (mode toggle only)

/// The bottom bar in GROW mode - habits are added in-view / via the header,
/// so this just keeps the mode toggle mounted in its usual place.
struct GrowBar: View {
    @Binding var mode: ComposerMode

    var body: some View {
        VStack(spacing: 12) {
            ModeToggle(mode: $mode)
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 8)
        .background(.bar)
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
                .fill(Theme.surface)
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
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .buttonStyle(.pressable)
                .disabled(dictation.isProcessing)
            }
            .padding(.leading, 16)
            .padding(.trailing, 6)
            .padding(.vertical, 6)
            .background(
                Capsule(style: .continuous)
                    .fill(Theme.surface)
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(dictation.isRecording ? Color.red.opacity(0.5) : Theme.hairline,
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
            Haptics.tick()
            Task { await dictation.stopAndTranscribe() }
        } else if hasText {
            Haptics.send()
            onSend()
        } else {
            Haptics.tick()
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
        .buttonStyle(.pressable)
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
                    guard mode != item else { return }
                    Haptics.tick()
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.75)) {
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
                .fill(Theme.hairline)
        )
    }
}
