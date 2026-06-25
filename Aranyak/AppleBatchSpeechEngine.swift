//
//  AppleBatchSpeechEngine.swift
//  Aranyak
//
//  The always-available fallback transcriber: Apple's SFSpeechRecognizer run on
//  a recorded file, on-device. Lower accuracy than WhisperKit (especially for
//  accents) but needs no extra package and works on the simulator. Used when
//  WhisperKit isn't linked.
//

import Foundation
import Speech
import os

final class AppleBatchSpeechEngine: SpeechEngine {
    static var isAvailable: Bool { true }

    func requestAuthorization() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
    }

    func prepare() async {}

    func transcribe(_ audioURL: URL) async throws -> String {
        // Prefer the device locale; fall back to en-US for on-device support.
        let recognizer = Self.makeRecognizer()
        guard let recognizer, recognizer.isAvailable else { throw SpeechEngineError.unavailable }

        let request = SFSpeechURLRecognitionRequest(url: audioURL)
        request.shouldReportPartialResults = false
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }

        return try await withCheckedThrowingContinuation { continuation in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            func finish(_ block: () -> Void) {
                let already = resumed.withLock { done -> Bool in defer { done = true }; return done }
                if !already { block() }
            }
            recognizer.recognitionTask(with: request) { result, error in
                if let error {
                    finish { continuation.resume(throwing: error) }
                } else if let result, result.isFinal {
                    finish { continuation.resume(returning: result.bestTranscription.formattedString) }
                }
            }
        }
    }

    private static func makeRecognizer() -> SFSpeechRecognizer? {
        if let local = SFSpeechRecognizer(), local.supportsOnDeviceRecognition || local.isAvailable {
            return local
        }
        return SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    }
}
