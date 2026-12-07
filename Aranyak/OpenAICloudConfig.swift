//
//  OpenAICloudConfig.swift
//  Aranyak
//
//  Single source of truth for the cloud tier: whether it's on, the key, and
//  which models to use. The key lives in the Keychain (never UserDefaults);
//  the toggle + model choice are plain defaults. `isConfigured` is the one
//  question the engine/embedder resolvers ask.
//
//  Privacy contract this file anchors: when configured, prompts (question +
//  retrieved snippets + memory blocks) and note text for embedding go to
//  OpenAI. The notes database and search index never leave the device.
//

import Foundation

enum OpenAICloudConfig {
    static let keychainAccount = "openai-api-key"
    static let enabledKey = "aranyak.cloudEnabled"
    static let chatModelKey = "aranyak.cloudChatModel"

    /// Flagship for chat/agent quality; editable in Settings for new releases.
    static let defaultChatModel = "gpt-5.1"
    /// Mini-class for background synthesis (memory facts) - structured output
    /// at a fraction of flagship cost.
    static let synthesisModel = "gpt-5-mini"
    static let embeddingModel = "text-embedding-3-small"
    static let embeddingDimension = 1536

    static var apiKey: String? {
        KeychainHelper.get(keychainAccount)
    }

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: enabledKey)
    }

    static var chatModel: String {
        let stored = UserDefaults.standard.string(forKey: chatModelKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (stored?.isEmpty == false) ? stored! : defaultChatModel
    }

    /// The cloud tier is active: toggle on AND a key present.
    static var isConfigured: Bool {
        guard isEnabled, let key = apiKey, !key.isEmpty else { return false }
        return true
    }
}
