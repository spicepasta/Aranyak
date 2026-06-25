//
//  ModelStorage.swift
//  Aranyak
//
//  On-device storage for downloaded models. Models are Hugging Face *repos*
//  fetched by MLX's Hub downloader into a location we control (Application
//  Support/Models, excluded from iCloud backup — large and re-downloadable).
//  The Hub lays a repo out at `<base>/models/<org>/<name>`, so installed-state,
//  size, and delete all operate on that directory.
//

import Foundation

enum ModelStorage {
    /// The Hub download base. MLX's HubApi is pointed here so we own the files.
    static func hubDownloadBase() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var dir = base.appendingPathComponent("Models", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        return dir
    }

    /// Where a given repo's files live once downloaded.
    static func directory(forRepo repo: String) -> URL {
        hubDownloadBase()
            .appendingPathComponent("models", isDirectory: true)
            .appendingPathComponent(repo, isDirectory: true)
    }

    /// A repo counts as installed once its `config.json` is present (the snapshot
    /// completed enough for MLX to load it).
    static func isInstalled(repo: String) -> Bool {
        FileManager.default.fileExists(atPath: directory(forRepo: repo).appendingPathComponent("config.json").path)
    }

    static func installedSize(repo: String) -> Int64 {
        directorySize(directory(forRepo: repo))
    }

    static func delete(repo: String) {
        try? FileManager.default.removeItem(at: directory(forRepo: repo))
    }

    // MARK: - Model convenience

    static func isInstalled(_ model: GenerationModel) -> Bool { isInstalled(repo: model.repo) }
    static func installedSize(_ model: GenerationModel) -> Int64 { installedSize(repo: model.repo) }
    static func delete(_ model: GenerationModel) { delete(repo: model.repo) }

    // MARK: - Private

    private static func directorySize(_ url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileSizeKey]
        ) else { return 0 }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
            total += Int64(values?.totalFileAllocatedSize ?? values?.fileSize ?? 0)
        }
        return total
    }
}
