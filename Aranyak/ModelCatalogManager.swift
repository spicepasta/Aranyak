//
//  ModelCatalogManager.swift
//  Aranyak
//
//  Owns the ASK generation-model catalog: which models exist (built-in +
//  user-added custom), their download state, the active selection (persisted),
//  and the Hugging Face token. Models are MLX repos - downloads go through MLX's
//  Hub downloader into a location we control (ModelStorage). This is the
//  "what's on disk" manager, distinct from LocalModelRuntime ("what's in RAM").
//  Defaults to Apple Foundation Models whenever nothing is downloaded/selected.
//

import Foundation
import os

#if canImport(Hub)
import Hub
#endif

@MainActor
@Observable
final class ModelCatalogManager {
    enum DownloadState: Equatable {
        case notDownloaded
        case downloading(progress: Double)
        case downloaded
        case failed(String)
    }

    private(set) var downloadStates: [String: DownloadState] = [:]
    private(set) var active: ActiveGenerationModel
    private(set) var customModels: [GenerationModel] = []

    /// Hugging Face access token (for gated models). Empty == none. Kept in Keychain.
    var huggingFaceToken: String {
        didSet { KeychainHelper.set(huggingFaceToken.isEmpty ? nil : huggingFaceToken, for: tokenAccount) }
    }

    private let activeKey = "aranyak.activeGenerationModel"
    private let tokenAccount = "huggingface-token"
    private let customModelsKey = "aranyak.customModels"
    private let logger = Logger(subsystem: "com.AMS.Aranyak", category: "ModelCatalogManager")

    @ObservationIgnored private var downloadTasks: [String: Task<Void, Never>] = [:]

    init() {
        active = Self.loadActive(key: activeKey)
        huggingFaceToken = KeychainHelper.get("huggingface-token") ?? ""
        customModels = loadCustomModels()
        refreshStates()
        validateActive()
    }

    /// Built-in catalog plus the user's custom models.
    var catalog: [GenerationModel] { ModelCatalog.downloadable + customModels }

    func model(for id: String) -> GenerationModel? {
        catalog.first { $0.id == id }
    }

    func state(for model: GenerationModel) -> DownloadState {
        downloadStates[model.id] ?? .notDownloaded
    }

    var totalInstalledBytes: Int64 {
        catalog.reduce(0) { $0 + (ModelStorage.isInstalled($1) ? ModelStorage.installedSize($1) : 0) }
    }

    var activeDisplayName: String {
        switch active {
        case .foundation: return "Apple Foundation Models"
        case .downloaded(let id): return model(for: id)?.name ?? "Unknown model"
        }
    }

    // MARK: - Custom models (CRUD)

    /// Adds a custom model from a pasted repo id or Hugging Face URL. Returns
    /// false if it can't be parsed. Idempotent on the derived id.
    @discardableResult
    func addCustomModel(name: String, urlString: String, gated: Bool) -> Bool {
        guard let model = GenerationModel.custom(name: name, input: urlString, gated: gated) else { return false }
        if !catalog.contains(where: { $0.id == model.id }) {
            customModels.append(model)
            saveCustomModels()
            downloadStates[model.id] = ModelStorage.isInstalled(model) ? .downloaded : .notDownloaded
        }
        return true
    }

    func removeCustomModel(_ model: GenerationModel) {
        cancelDownload(model)
        ModelStorage.delete(model)
        downloadStates[model.id] = nil
        customModels.removeAll { $0.id == model.id }
        saveCustomModels()
        if active == .downloaded(model.id) { activate(.foundation) }
    }

    private func loadCustomModels() -> [GenerationModel] {
        guard let data = UserDefaults.standard.data(forKey: customModelsKey),
              let models = try? JSONDecoder().decode([GenerationModel].self, from: data) else { return [] }
        return models
    }

    private func saveCustomModels() {
        if let data = try? JSONEncoder().encode(customModels) {
            UserDefaults.standard.set(data, forKey: customModelsKey)
        }
    }

    // MARK: - Downloads (via MLX Hub)

    func download(_ model: GenerationModel) {
        if case .downloading = state(for: model) { return }
        #if canImport(Hub)
        downloadStates[model.id] = .downloading(progress: 0)
        let id = model.id
        let repo = model.repo
        let token = huggingFaceToken.isEmpty ? nil : huggingFaceToken
        let base = ModelStorage.hubDownloadBase()

        let task = Task { [weak self] in
            let hub = HubApi(downloadBase: base, hfToken: token)
            var lastError: Error?

            // Retry transient network failures (e.g. a DNS "hostname could not be
            // found" blip). The Hub caches per-file, so a retry resumes rather
            // than re-downloading what already landed.
            for attempt in 1...3 {
                if Task.isCancelled { break }
                do {
                    _ = try await hub.snapshot(from: Hub.Repo(id: repo)) { progress in
                        let fraction = progress.fractionCompleted
                        Task { @MainActor [weak self] in
                            if case .downloading = self?.downloadStates[id] {
                                self?.downloadStates[id] = .downloading(progress: fraction)
                            }
                        }
                    }
                    await MainActor.run { [weak self] in
                        self?.downloadStates[id] = ModelStorage.isInstalled(repo: repo)
                            ? .downloaded
                            : .failed("Download finished but the model files weren't found.")
                        self?.downloadTasks[id] = nil
                    }
                    return
                } catch is CancellationError {
                    break
                } catch {
                    lastError = error
                    guard Self.isRetryable(error), attempt < 3, !Task.isCancelled else { break }
                    try? await Task.sleep(nanoseconds: UInt64(attempt) * 2_000_000_000)
                }
            }

            await MainActor.run { [weak self] in
                if !Task.isCancelled, let lastError {
                    self?.downloadStates[id] = .failed(Self.friendlyError(lastError))
                    self?.logger.error("Model download failed: \(lastError.localizedDescription, privacy: .public)")
                }
                self?.downloadTasks[id] = nil
            }
        }
        downloadTasks[id] = task
        #else
        downloadStates[model.id] = .failed("On-device models need an MLX build on a real device.")
        #endif
    }

    func cancelDownload(_ model: GenerationModel) {
        downloadTasks[model.id]?.cancel()
        downloadTasks[model.id] = nil
        if case .downloading = state(for: model) {
            downloadStates[model.id] = .notDownloaded
        }
    }

    func delete(_ model: GenerationModel) {
        cancelDownload(model)
        ModelStorage.delete(model)
        downloadStates[model.id] = .notDownloaded
        if active == .downloaded(model.id) { activate(.foundation) }
    }

    /// Transient network failures worth retrying (DNS blips, dropped
    /// connections, timeouts) - distinct from auth/404 which won't fix on retry.
    private static func isRetryable(_ error: Error) -> Bool {
        let ns = error as NSError
        guard ns.domain == NSURLErrorDomain else { return false }
        let retryable: Set<Int> = [
            NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed,
            NSURLErrorNotConnectedToInternet, NSURLErrorCannotConnectToHost,
            NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut
        ]
        return retryable.contains(ns.code)
    }

    private static func friendlyError(_ error: Error) -> String {
        if isRetryable(error) {
            return "Couldn't reach Hugging Face — check your connection (try Wi-Fi or cellular, turn off any VPN) and retry."
        }
        let lowered = error.localizedDescription.lowercased()
        if lowered.contains("401") || lowered.contains("403") || lowered.contains("authoriz") || lowered.contains("gated") || lowered.contains("forbidden") {
            return "Access denied — for gated repos set a valid token above and accept the model's license on huggingface.co."
        }
        if lowered.contains("404") {
            return "Repo not found — check the model id."
        }
        return error.localizedDescription
    }

    // MARK: - Selection

    func activate(_ selection: ActiveGenerationModel) {
        if case .downloaded(let id) = selection,
           let model = model(for: id),
           !ModelStorage.isInstalled(model) {
            return // can't activate a model that isn't installed
        }
        active = selection
        persistActive()
    }

    /// The resolved engine, cached across replies. Without this, a fresh
    /// MLXInferenceEngine was constructed per generate() - and since the loaded
    /// multi-GB ModelContainer lives on the engine instance, the model was
    /// re-read from disk on EVERY message. Invalidation is by key: the active
    /// selection or token changing resolves a new engine; the old one (and its
    /// container) is released.
    @ObservationIgnored private var cachedEngine: InferenceEngine?
    @ObservationIgnored private var cachedEngineKey: String?

    /// The engine ASK generates with, honoring the active selection: a
    /// downloaded model runs via MLX when available, otherwise Apple Foundation
    /// Models. Gated on the model being installed so chat never triggers a
    /// multi-GB download mid-conversation.
    func makeInferenceEngine() -> InferenceEngine {
        let key = engineCacheKey()
        if let cachedEngine, cachedEngineKey == key { return cachedEngine }

        let engine = resolveEngine()
        cachedEngine = engine
        cachedEngineKey = key
        return engine
    }

    private func engineCacheKey() -> String {
        if OpenAICloudConfig.isConfigured { return "cloud:\(OpenAICloudConfig.chatModel)" }
        if case .downloaded(let id) = active { return "mlx:\(id):\(huggingFaceToken.isEmpty ? "-" : "t")" }
        return "fm"
    }

    /// Resolution order: cloud (when configured) > downloaded MLX model > FM.
    private func resolveEngine() -> InferenceEngine {
        if OpenAICloudConfig.isConfigured {
            return CloudInferenceEngine()
        }
        if case .downloaded(let id) = active, let model = model(for: id), ModelStorage.isInstalled(model) {
            let mlx = MLXInferenceEngine(
                repo: model.repo,
                downloadBase: ModelStorage.hubDownloadBase(),
                token: huggingFaceToken.isEmpty ? nil : huggingFaceToken,
                instructions: ""
            )
            if mlx.isAvailable { return mlx }
        }
        return FoundationModelsEngine()
    }

    /// Generation entry point used by LocalModelRuntime. When the cloud tier
    /// fails (offline, bad key, provider outage), falls back to on-device FM
    /// so the assistant degrades instead of dying.
    func generate(prompt: String) async throws -> String {
        let engine = makeInferenceEngine()
        do {
            return try await engine.generate(prompt: prompt)
        } catch where engine is CloudInferenceEngine {
            let fallback = FoundationModelsEngine()
            guard fallback.isAvailable else { throw InferenceEngineError.unavailable }
            logger.warning("Cloud generation failed; falling back to FM")
            return try await fallback.generate(prompt: prompt)
        }
    }

    /// Streaming entry point - cumulative snapshots of the reply so far.
    /// (No mid-stream fallback: a stream that errors surfaces to ChatStore's
    /// existing "Notes only" fallback.)
    func generateStream(prompt: String) -> AsyncThrowingStream<String, Error> {
        makeInferenceEngine().generateStream(prompt: prompt)
    }

    var isGenerationAvailable: Bool {
        makeInferenceEngine().isAvailable
    }

    /// Human-readable name of the engine that would generate right now - for the
    /// per-message "via …" indicator. (The resolved model name, or Apple FM.)
    func activeEngineLabel() -> String {
        let engine = makeInferenceEngine()
        if engine is CloudInferenceEngine { return OpenAICloudConfig.chatModel }
        if engine is FoundationModelsEngine { return "Apple Foundation Models" }
        if case .downloaded(let id) = active, let model = model(for: id) { return model.name }
        return engine.displayName
    }

    // MARK: - Private

    private func refreshStates() {
        for model in catalog {
            if case .downloading = downloadStates[model.id] { continue }
            downloadStates[model.id] = ModelStorage.isInstalled(model) ? .downloaded : .notDownloaded
        }
    }

    private func validateActive() {
        guard case .downloaded(let id) = active else { return }
        if let model = model(for: id), ModelStorage.isInstalled(model) { return }
        active = .foundation
        persistActive()
    }

    private func persistActive() {
        let value: String
        switch active {
        case .foundation: value = "foundation"
        case .downloaded(let id): value = "model:\(id)"
        }
        UserDefaults.standard.set(value, forKey: activeKey)
    }

    private static func loadActive(key: String) -> ActiveGenerationModel {
        guard let raw = UserDefaults.standard.string(forKey: key) else { return .foundation }
        if raw.hasPrefix("model:") { return .downloaded(String(raw.dropFirst("model:".count))) }
        return .foundation
    }
}
