//
//  SettingsView.swift
//  Aranyak
//
//  Profile stats + the ASK-mode model switcher. Apple Foundation Models is the
//  default; other models download on-device from Hugging Face. (Generation is
//  wired into ASK later - this is the switcher shell.)
//

import SwiftUI
import SwiftData

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(ModelCatalogManager.self) private var models
    @Environment(NoteStore.self) private var noteStore
    @Environment(ChatStore.self) private var chatStore

    @Query private var notes: [Note]
    @Query private var conversations: [Conversation]
    @State private var chunkCount = 0
    @State private var threadCount = 0
    @State private var memoryFacts: [SearchIndex.FactRecord] = []
    @State private var isRebuildingMemory = false
    @State private var showResetMemoryConfirm = false

    @State private var newModelName = ""
    @State private var newModelURL = ""
    @State private var newModelGated = false
    @State private var addModelError = false

    @AppStorage(WebSearchService.userDefaultsKey) private var webSearchEnabled = false

    @AppStorage(OpenAICloudConfig.enabledKey) private var cloudEnabled = false
    @AppStorage(OpenAICloudConfig.chatModelKey) private var cloudChatModel = OpenAICloudConfig.defaultChatModel
    @State private var openAIKey = KeychainHelper.get(OpenAICloudConfig.keychainAccount) ?? ""

    #if DEBUG
    @State private var evalSummary: String?
    @State private var isRunningEval = false
    #endif

    var body: some View {
        @Bindable var models = models

        NavigationStack {
            List {
                profileSection
                memorySection
                cloudSection

                Section {
                    foundationRow
                    ForEach(models.catalog) { model in
                        modelRow(model)
                    }
                } header: {
                    Text("ASK model")
                } footer: {
                    Text("Apple Foundation Models answers by default. A downloaded model runs on-device via MLX once selected. Swipe a model to delete it.")
                }

                Section("Hugging Face access") {
                    SecureField("Access token (for gated models)", text: $models.huggingFaceToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Text("Some models (e.g. Gemma) are gated. Paste a token from huggingface.co/settings/tokens and accept the model's license there. Stored in your Keychain.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                addModelSection

                Section {
                    Toggle("Allow web search", isOn: $webSearchEnabled)
                } header: {
                    Text("Web search")
                } footer: {
                    Text("Off by default. When on, Aranyak may search the web for current or general facts it can't know from your journal. Only a short search query ever leaves your device — never your notes.")
                }

                #if DEBUG
                evalSection
                #endif
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                async let passages = noteStore.passageCount()
                async let threads = noteStore.threadCount()
                async let facts = noteStore.memoryFacts()
                chunkCount = await passages
                threadCount = await threads
                memoryFacts = await facts
            }
        }
    }

    #if DEBUG
    private var evalSection: some View {
        Section {
            Button {
                Task {
                    isRunningEval = true
                    let report = await chatStore.runRetrievalEval()
                    evalSummary = report.summary
                    isRunningEval = false
                }
            } label: {
                HStack {
                    Text("Run retrieval eval")
                    Spacer()
                    if isRunningEval { ProgressView() }
                }
            }
            .disabled(isRunningEval)

            if let evalSummary {
                Text(evalSummary)
                    .font(.caption).monospaced()
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Developer")
        } footer: {
            Text("Runs the fixed retrieval eval over the current notes; full per-case results are in the console (category: Eval).")
        }
    }
    #endif

    // MARK: - Add a model

    private var addModelSection: some View {
        Section {
            TextField("Name (optional)", text: $newModelName)
            TextField("MLX model repo (org/name) or URL", text: $newModelURL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            Toggle("Gated (needs token)", isOn: $newModelGated)
            Button("Add model") { addModel() }
                .disabled(newModelURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if addModelError {
                Text("Couldn't read that. Use an MLX repo id like mlx-community/Qwen2.5-3B-Instruct-4bit, or its huggingface.co URL.")
                    .font(.caption).foregroundStyle(.red)
            }
        } header: {
            Text("Add a model")
        } footer: {
            Text("Add any appropriately sized MLX model by its Hugging Face repo. For gated repos, set your access token above and toggle Gated. Runs on-device via MLX.")
        }
    }

    private func addModel() {
        if models.addCustomModel(name: newModelName, urlString: newModelURL, gated: newModelGated) {
            newModelName = ""
            newModelURL = ""
            newModelGated = false
            addModelError = false
        } else {
            addModelError = true
        }
    }

    // MARK: - Profile

    /// The cloud tier: OpenAI for answers + embeddings, FM stays for
    /// extraction and offline fallback. Toggling re-resolves the embedder and
    /// re-indexes (the modelID mechanism); the key edit re-indexes on submit.
    private var cloudSection: some View {
        Section {
            Toggle("Use OpenAI (answers + search)", isOn: $cloudEnabled)
                .onChange(of: cloudEnabled) {
                    Task { await noteStore.applyEmbeddingSettingsChange() }
                }
            SecureField("OpenAI API key", text: $openAIKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onChange(of: openAIKey) {
                    KeychainHelper.set(openAIKey.isEmpty ? nil : openAIKey, for: OpenAICloudConfig.keychainAccount)
                }
                .onSubmit {
                    Task { await noteStore.applyEmbeddingSettingsChange() }
                }
            TextField("Model (e.g. \(OpenAICloudConfig.defaultChatModel))", text: $cloudChatModel)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        } header: {
            Text("OpenAI cloud")
        } footer: {
            Text("When on: your questions (with relevant journal snippets), note text for search indexing, and voice recordings for transcription go to OpenAI using your key. Your notes database stays on this device. Tags and entities are still extracted on-device; if the network drops, answers and dictation fall back to Apple's on-device models. Toggling rebuilds the search index.")
        }
    }

    private var profileSection: some View {
        Section("Profile") {
            statRow("Entries", notes.isEmpty ? "—" : "\(notes.count)")
            statRow("Conversations", conversations.isEmpty ? "—" : "\(conversations.count)")
            statRow("Indexed passages", chunkCount == 0 ? "—" : "\(chunkCount)")
            statRow("Life threads", threadCount == 0 ? "—" : "\(threadCount)")
            statRow("Models on device", byteString(models.totalInstalledBytes))
            if let span = journalSpan {
                statRow("Journal span", span)
            }
        }
    }

    private var memorySection: some View {
        Section {
            Button {
                Task {
                    isRebuildingMemory = true
                    await noteStore.rebuildMemoryNow()
                    memoryFacts = await noteStore.memoryFacts()
                    isRebuildingMemory = false
                }
            } label: {
                HStack {
                    Text("Rebuild memory now")
                    Spacer()
                    if isRebuildingMemory { ProgressView() }
                }
            }
            .disabled(isRebuildingMemory || noteStore.isBuildingMemory)

            if memoryFacts.isEmpty {
                Text("Nothing distilled yet — write a few notes, then tap Rebuild memory now.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(memoryFacts) { fact in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(fact.kind.uppercased())
                            .font(.system(size: 9, weight: .bold))
                            .tracking(0.5)
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Theme.fern))
                        Text(fact.text)
                            .font(.caption)
                            .foregroundStyle(.primary)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            Haptics.warning()
                            Task {
                                await noteStore.forgetFact(fact.id)
                                memoryFacts = await noteStore.memoryFacts()
                            }
                        } label: {
                            Label("Forget", systemImage: "eraser")
                        }
                    }
                }
            }

            Button(role: .destructive) {
                showResetMemoryConfirm = true
            } label: {
                Text("Reset memory…")
            }
            .confirmationDialog(
                "Reset everything Aranyak has learned about you? Forgotten facts are also cleared and may be re-learned.",
                isPresented: $showResetMemoryConfirm,
                titleVisibility: .visible
            ) {
                Button("Reset memory", role: .destructive) {
                    Haptics.warning()
                    Task {
                        isRebuildingMemory = true
                        await noteStore.resetMemory()
                        memoryFacts = await noteStore.memoryFacts()
                        isRebuildingMemory = false
                    }
                }
            }
        } header: {
            Text("What Aranyak knows about you")
        } footer: {
            Text("Distilled from your journal as small facts the assistant draws on. Swipe a fact to forget it — forgotten facts never come back, even when memory rebuilds.")
        }
    }

    private func statRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.primary)
            Spacer()
            Text(value).foregroundStyle(.secondary)
        }
    }

    private var journalSpan: String? {
        let dates = notes.map(\.createdAt)
        guard let first = dates.min(), let last = dates.max() else { return nil }
        let from = first.formatted(date: .abbreviated, time: .omitted)
        let to = last.formatted(date: .abbreviated, time: .omitted)
        return from == to ? from : "\(from) – \(to)"
    }

    // MARK: - Model rows

    private var foundationRow: some View {
        Button {
            models.activate(.foundation)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Apple Foundation Models")
                        .font(.subheadline).fontWeight(.semibold)
                        .foregroundStyle(.primary)
                    Text("Built-in · on-device · always available")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if models.active == .foundation {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.accentColor)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func modelRow(_ model: GenerationModel) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(model.name)
                    .font(.subheadline).fontWeight(.semibold)
                Text(model.detail)
                    .font(.caption).foregroundStyle(.secondary)
                subtitle(for: model)
            }
            Spacer()
            control(for: model)
        }
        .swipeActions {
            if !model.builtIn {
                Button(role: .destructive) {
                    models.removeCustomModel(model)
                } label: {
                    Label("Remove", systemImage: "trash")
                }
            } else if models.state(for: model) == .downloaded {
                Button(role: .destructive) {
                    models.delete(model)
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
        }
    }

    @ViewBuilder
    private func subtitle(for model: GenerationModel) -> some View {
        if case .failed(let message) = models.state(for: model) {
            Text(message).font(.caption2).foregroundStyle(.red)
        } else {
            Text(storageLabel(for: model))
                .font(.caption2).foregroundStyle(.tertiary)
        }
    }

    /// Storage shown alongside the model name: the actual on-device size once
    /// downloaded, otherwise the approximate download size.
    private func storageLabel(for model: GenerationModel) -> String {
        let downloaded = models.state(for: model) == .downloaded
        let bytes = downloaded ? ModelStorage.installedSize(model) : model.approxSizeBytes
        var parts = [byteString(bytes)]
        if downloaded { parts.append("on device") }
        if model.gated { parts.append("gated") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func control(for model: GenerationModel) -> some View {
        switch models.state(for: model) {
        case .notDownloaded:
            Button {
                models.download(model)
            } label: {
                Image(systemName: "arrow.down.circle").font(.title3)
            }
            .buttonStyle(.borderless)

        case .downloading(let progress):
            HStack(spacing: 8) {
                Text("\(Int(progress * 100))%")
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                Button {
                    models.cancelDownload(model)
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
            }

        case .downloaded:
            if models.active == .downloaded(model.id) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
            } else {
                Button("Use") { models.activate(.downloaded(model.id)) }
                    .buttonStyle(.borderless)
            }

        case .failed:
            Button {
                models.download(model)
            } label: {
                Image(systemName: "arrow.clockwise.circle").font(.title3)
            }
            .buttonStyle(.borderless)
        }
    }

    private func byteString(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "—" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
