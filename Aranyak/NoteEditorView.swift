//
//  NoteEditorView.swift
//  Aranyak
//
//  Edit (and delete) a note. Voice is the primary input, batch-style: tap the
//  mic, speak for as long as you like, tap stop, and the recording is
//  transcribed (with a processing overlay) and dropped into the body. If
//  transcription fails, the audio is kept and a "Try again" appears.
//

import SwiftUI

struct NoteEditorView: View {
    @Environment(NoteStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    /// The note being edited, or nil when composing a brand-new note.
    let note: Note?
    /// Begin recording as soon as the editor appears.
    let autoStartDictation: Bool

    @State private var title: String
    @State private var bodyText: String
    @State private var editedTags: [String]
    @State private var showDeleteConfirm = false
    @FocusState private var bodyFocused: Bool

    @State private var dictation = DictationController()

    init(note: Note? = nil, autoStartDictation: Bool = false) {
        self.note = note
        self.autoStartDictation = autoStartDictation
        _title = State(initialValue: note?.title ?? "")
        _bodyText = State(initialValue: note?.body ?? "")
        _editedTags = State(initialValue: note?.tags ?? [])
    }

    private var canSave: Bool {
        !bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    TextField("Title (optional)", text: $title)
                        .font(.title2)
                        .fontWeight(.bold)

                    Divider()

                    TextField("Write your entry, or tap the mic to speak…",
                              text: $bodyText, axis: .vertical)
                        .font(.body)
                        .lineSpacing(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .focused($bodyFocused)

                    Divider()
                    TagEditor(tags: $editedTags)
                }
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(
                Color(.systemGroupedBackground)
                    .contentShape(Rectangle())
                    .dismissKeyboardOnTap()
            )
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                VoiceInputBar(
                    dictation: dictation,
                    onMic: { Task { await dictation.start() } },
                    onStop: { Task { await dictation.stopAndTranscribe() } },
                    onRetry: { Task { await dictation.retry() } },
                    onDiscard: { dictation.cancel() }
                )
            }
            .overlay {
                if dictation.isProcessing {
                    ProcessingOverlay()
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dictation.cancel(); dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save") { save() }
                        .fontWeight(.semibold)
                        .disabled(!canSave || dictation.isBusy)
                }
                if note != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(role: .destructive) {
                            showDeleteConfirm = true
                        } label: {
                            Image(systemName: "trash")
                        }
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { bodyFocused = false }
                }
            }
            .confirmationDialog(
                "Delete this note?",
                isPresented: $showDeleteConfirm,
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) {
                    dictation.cancel()
                    if let note {
                        Task { await store.delete(note); dismiss() }
                    } else {
                        dismiss()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This can't be undone.")
            }
            .task {
                dictation.onTranscript = { transcript in
                    appendTranscript(transcript)
                }
                if autoStartDictation { await dictation.start() }
            }
        }
    }

    private func appendTranscript(_ transcript: String) {
        let separator = bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : "\n\n"
        bodyText += separator + transcript
    }

    private func save() {
        let titleToSave = title
        let bodyToSave = bodyText
        let tagsToSave = editedTags
        Task {
            if let note {
                await store.update(note, title: titleToSave, body: bodyToSave, tags: tagsToSave)
            } else {
                await store.create(title: titleToSave, body: bodyToSave, tags: tagsToSave)
            }
            dismiss()
        }
    }
}

// MARK: - Tag editor

private struct TagEditor: View {
    @Binding var tags: [String]
    @State private var newTag = ""

    private var trimmedNew: String {
        newTag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("TAGS")
                .font(.caption2).fontWeight(.semibold).tracking(1)
                .foregroundStyle(.secondary)

            if !tags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(tags, id: \.self) { tag in
                            HStack(spacing: 4) {
                                Text(tag).font(.caption)
                                Button {
                                    tags.removeAll { $0 == tag }
                                } label: {
                                    Image(systemName: "xmark.circle.fill").font(.caption2)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                            .foregroundStyle(Color.accentColor)
                        }
                    }
                    .padding(.vertical, 1)
                }
            }

            HStack(spacing: 8) {
                TextField("Add a tag", text: $newTag)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.subheadline)
                    .onSubmit(addTag)
                Button("Add", action: addTag)
                    .font(.caption.weight(.semibold))
                    .disabled(trimmedNew.isEmpty)
            }
        }
    }

    private func addTag() {
        let tag = trimmedNew
        guard !tag.isEmpty, !tags.contains(tag) else { newTag = ""; return }
        tags.append(tag)
        newTag = ""
    }
}

// MARK: - Processing overlay

private struct ProcessingOverlay: View {
    var body: some View {
        ZStack {
            Color.black.opacity(0.25).ignoresSafeArea()
            VStack(spacing: 14) {
                ProgressView()
                    .controlSize(.large)
                Text("Transcribing your note…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(28)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(.regularMaterial)
            )
        }
        .transition(.opacity)
    }
}

// MARK: - Bottom voice bar

private struct VoiceInputBar: View {
    var dictation: DictationController
    var onMic: () -> Void
    var onStop: () -> Void
    var onRetry: () -> Void
    var onDiscard: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            switch dictation.status {
            case .failed(let message):
                errorPanel(message)
            default:
                VoiceMicButton(
                    isRecording: dictation.isRecording,
                    size: 58,
                    action: { dictation.isRecording ? onStop() : onMic() }
                )
                .disabled(dictation.isProcessing)

                Text(caption)
                    .font(.caption)
                    .foregroundStyle(dictation.status == .denied ? Color.red : .secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }
        }
        .padding(.top, 12)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .animation(.easeInOut(duration: 0.2), value: dictation.status)
    }

    private func errorPanel(_ message: String) -> some View {
        VStack(spacing: 10) {
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            HStack(spacing: 12) {
                Button("Discard", role: .destructive, action: onDiscard)
                    .buttonStyle(.bordered)
                Button("Try again", action: onRetry)
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private var caption: String {
        switch dictation.status {
        case .recording: return "Recording \(dictation.elapsedString) — tap to stop"
        case .processing: return "Transcribing…"
        case .denied: return "Enable Microphone and Speech Recognition in Settings"
        case .failed: return ""
        case .idle: return "Tap to record your note"
        }
    }
}
