//
//  ContentView.swift
//  Aranyak
//
//  Root screen. Fixed header + composer; the middle area slides between
//  TELL (notes grid) and ASK (chat). In ASK mode a sidebar of past
//  conversations slides in from the left over a dimmed backdrop.
//

import SwiftUI
import SwiftData

/// Drives the new-note sheet; `dictate` auto-starts voice input on open.
private struct NewNoteRequest: Identifiable {
    let id = UUID()
    let dictate: Bool
}

struct ContentView: View {
    @Environment(NoteStore.self) private var noteStore
    @Environment(ChatStore.self) private var store
    @Environment(HabitStore.self) private var habitStore
    @Environment(CalendarManager.self) private var calendarManager

    @State private var mode: ComposerMode = .tell
    @State private var searchText = ""
    @State private var composerText = ""
    @State private var showSidebar = false
    @State private var showSettings = false
    @State private var sortOrder: NoteSortOrder = .newest
    @State private var showSortDialog = false
    @State private var newNote: NewNoteRequest?
    @State private var showAddHabit = false

    private let sidebarWidth: CGFloat = 300

    var body: some View {
        ZStack(alignment: .leading) {
            mainContent

            if showSidebar {
                Color.black.opacity(0.4)
                    .ignoresSafeArea()
                    .transition(.opacity)
                    .onTapGesture { closeSidebar() }

                SidebarView(
                    store: store,
                    onNewChat: {
                        store.newChat()
                        closeSidebar()
                    },
                    onSelect: { conversation in
                        store.select(conversation)
                        closeSidebar()
                    }
                )
                .frame(width: sidebarWidth)
                .transition(.move(edge: .leading))
                .zIndex(1)
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: showSidebar)
        .task {
            await noteStore.seedStarterNotesIfNeeded()
            await noteStore.reconcileIndex()
            // Warm the upcoming-events window (no-op unless already authorized)
            // so ASK has calendar context without visiting GROW first.
            await calendarManager.refresh()
        }
    }

    // MARK: - Main column

    private var mainContent: some View {
        VStack(spacing: 0) {
            HeaderBar(
                mode: mode,
                onLeading: {
                    if mode == .ask { openSidebar() } else { showSettings = true }
                },
                onTrailing: {
                    switch mode {
                    case .tell: showSortDialog = true
                    case .grow: showAddHabit = true
                    case .ask:  store.newChat()
                    }
                }
            )
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 16)

            ZStack {
                switch mode {
                case .tell:
                    TellView(searchText: $searchText, sortOrder: sortOrder)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                case .grow:
                    GrowView(showAddHabit: $showAddHabit)
                        .transition(.opacity.combined(with: .scale(scale: 0.98)))
                case .ask:
                    AskView(store: store, onSuggestion: { suggestion in
                        store.send(suggestion)
                    })
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            switch mode {
            case .tell:
                TellComposerBar(
                    mode: $mode,
                    onWrite: { newNote = NewNoteRequest(dictate: false) },
                    onSpeak: { newNote = NewNoteRequest(dictate: true) }
                )
            case .grow:
                GrowBar(mode: $mode)
            case .ask:
                ComposerBar(text: $composerText, mode: $mode, onSend: handleSend)
            }
        }
        .background(Theme.forestFloor)
        .overlay {
            if noteStore.isReindexing || noteStore.isBuildingMemory {
                ZStack {
                    Theme.forestFloor.opacity(0.9).ignoresSafeArea()
                    VStack(spacing: 16) {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .scaleEffect(1.3)
                        Text("Bringing your journal's memory up to date…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 40)
                    }
                }
                .transition(.opacity)
                .animation(.easeInOut(duration: 0.3), value: noteStore.isReindexing || noteStore.isBuildingMemory)
            }
        }
        .dismissKeyboardOnTap()
        .confirmationDialog("Sort notes", isPresented: $showSortDialog, titleVisibility: .visible) {
            ForEach(NoteSortOrder.allCases) { order in
                Button(order.rawValue) { sortOrder = order }
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
        }
        .sheet(item: $newNote) { request in
            NoteEditorView(autoStartDictation: request.dictate)
        }
    }

    // MARK: - Actions

    private func handleSend() {
        let trimmed = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        // The composer is only shown in ASK mode now; TELL composes notes via
        // the full editor (see TellComposerBar / NewNoteRequest).
        store.send(composerText)
        composerText = ""
    }

    private func openSidebar() {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
            showSidebar = true
        }
    }

    private func closeSidebar() {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
            showSidebar = false
        }
    }
}

#Preview {
    let container = try! ModelContainer(
        for: Note.self, Conversation.self, ChatMessage.self, Habit.self, HabitLog.self, LifeTask.self, HealthReport.self,
        configurations: ModelConfiguration(isStoredInMemoryOnly: true)
    )
    let context = container.mainContext
    for note in Note.starterNotes() { context.insert(note) }

    let manager = ModelCatalogManager()
    let runtime = LocalModelRuntime(
        makeEmbedder: { MLXEmbedder(downloadBase: ModelStorage.hubDownloadBase(), token: nil) },
        generate: { prompt in try await manager.generate(prompt: prompt) },
        isGenerationAvailable: { await manager.isGenerationAvailable },
        engineLabel: { await manager.activeEngineLabel() }
    )
    let searchIndex = try! SearchIndex.inMemory()
    return ContentView()
        .environment(NoteStore(context: context, runtime: runtime, searchIndex: searchIndex))
        .environment(HabitStore(context: context))
        .environment(TaskStore(context: context))
        .environment(HealthStore(context: context, runtime: runtime, searchIndex: searchIndex))
        .environment(CalendarManager())
        .environment(ChatStore(
            context: context,
            retriever: Retriever(context: context, runtime: runtime, searchIndex: searchIndex),
            runtime: runtime
        ))
        .environment(manager)
        .modelContainer(container)
}
