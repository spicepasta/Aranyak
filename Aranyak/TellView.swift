//
//  TellView.swift
//  Aranyak
//
//  TELL mode: search field, notes count, and the scrollable 2-column grid.
//  Notes are loaded reactively from SwiftData; search filters live, the
//  filter button sorts, tapping a card opens the editor, and long-press
//  deletes. New notes are created from the composer (see ContentView).
//

import SwiftUI
import SwiftData

struct TellView: View {
    @Binding var searchText: String
    let sortOrder: NoteSortOrder

    @Environment(NoteStore.self) private var store
    @Query private var allNotes: [Note]

    @State private var editingNote: Note?

    private var displayedNotes: [Note] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = query.isEmpty ? allNotes : allNotes.filter {
            $0.title.lowercased().contains(query) || $0.body.lowercased().contains(query)
        }
        switch sortOrder {
        case .newest: return filtered.sorted { $0.updatedAt > $1.updatedAt }
        case .oldest: return filtered.sorted { $0.updatedAt < $1.updatedAt }
        case .title:  return filtered.sorted {
            $0.displayTitle.localizedCaseInsensitiveCompare($1.displayTitle) == .orderedAscending
        }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            SearchBar(text: $searchText)
                .padding(.horizontal, 20)

            HStack {
                Text("\(displayedNotes.count) NOTE\(displayedNotes.count == 1 ? "" : "S")")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .tracking(1)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 10)

            if displayedNotes.isEmpty {
                EmptyNotesState(query: searchText, libraryIsEmpty: allNotes.isEmpty)
            } else {
                NotesGrid(
                    notes: displayedNotes,
                    onTap: { editingNote = $0 },
                    onDelete: { note in Task { await store.delete(note) } }
                )
            }
        }
        .sheet(item: $editingNote) { note in
            NoteEditorView(note: note)
        }
    }
}

private struct NotesGrid: View {
    let notes: [Note]
    var onTap: (Note) -> Void
    var onDelete: (Note) -> Void

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    var body: some View {
        ScrollView(showsIndicators: false) {
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(notes) { note in
                    Button {
                        Haptics.tick()
                        onTap(note)
                    } label: {
                        NoteCard(note: note)
                    }
                    .buttonStyle(.pressableCard)
                    .contextMenu {
                        Button(role: .destructive) {
                            onDelete(note)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
    }
}

private struct NoteCard: View {
    let note: Note

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(note.displayTitle)
                .font(.subheadline)
                .fontWeight(.bold)
                .fontDesign(.serif)
                .foregroundStyle(.primary)
                .lineLimit(1)

            // Only render the preview when there's body text beyond the title,
            // so title-only notes don't leave an empty gap.
            if !note.preview.isEmpty {
                Text(note.preview)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .multilineTextAlignment(.leading)
            }

            Spacer(minLength: 6)

            Text(note.displayTimestamp)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, minHeight: 140, alignment: .topLeading)
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Theme.hairline, lineWidth: 1)
        )
        .letterpress()
    }
}

private struct EmptyNotesState: View {
    let query: String
    let libraryIsEmpty: Bool

    var body: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: libraryIsEmpty ? "square.and.pencil" : "magnifyingglass")
                .font(.system(size: 32))
                .foregroundStyle(.tertiary)

            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var title: String {
        if libraryIsEmpty {
            return "No notes yet.\nTell me about your day below to start."
        }
        return "No notes match \u{201C}\(query)\u{201D}"
    }
}
