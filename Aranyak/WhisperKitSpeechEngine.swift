//
//  WhisperKitSpeechEngine.swift
//  Aranyak
//
//  On-device transcription via WhisperKit (CoreML). Higher accuracy than Apple's
//  recognizer, especially for accents (en-IN). Guarded by
//  `#if canImport(WhisperKit)` so the app builds without the package; when it
//  isn't linked, `isAvailable` is false and DictationController uses the Apple
//  fallback.
//
//  To enable: add the Swift package https://github.com/argmaxinc/WhisperKit and
//  link the `WhisperKit` product. The CoreML model downloads on first use.
//
//  NOTE: WhisperKit's API moves between releases; the `#if` branch targets a
//  recent version and may need a minor tweak to match the one you pin.
//

import Foundation
import os

#if canImport(WhisperKit)
import WhisperKit

final class WhisperKitSpeechEngine: SpeechEngine {
    static var isAvailable: Bool { true }

    /// Model variant - "base" is a good accuracy/speed/size balance (~150MB).
    /// A DeviceProfile can later pick "small"/"large-v3-turbo" on high-RAM devices.
    private let modelName: String
    private var whisperKit: WhisperKit?
    private let logger = Logger(subsystem: "com.AMS.Aranyak", category: "WhisperKit")

    init(model: String = "base") {
        self.modelName = model
    }

    func requestAuthorization() async -> Bool { true } // transcribes a local file; no speech-recognition entitlement needed

    func prepare() async {
        guard whisperKit == nil else { return }
        do {
            whisperKit = try await WhisperKit(WhisperKitConfig(model: modelName))
            logger.info("WhisperKit ready (\(self.modelName, privacy: .public))")
        } catch {
            logger.error("WhisperKit load failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func transcribe(_ audioURL: URL) async throws -> String {
        if whisperKit == nil { await prepare() }
        guard let whisperKit else { throw SpeechEngineError.unavailable }
        let results = try await whisperKit.transcribe(audioPath: audioURL.path)
        return results.map(\.text).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

#else

/// Fallback stub when the WhisperKit package isn't linked.
final class WhisperKitSpeechEngine: SpeechEngine {
    static var isAvailable: Bool { false }
    init(model: String = "base") {}
    func requestAuthorization() async -> Bool { false }
    func prepare() async {}
    func transcribe(_ audioURL: URL) async throws -> String { throw SpeechEngineError.unavailable }
}

#endif
