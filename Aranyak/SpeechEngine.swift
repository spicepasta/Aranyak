//
//  SpeechEngine.swift
//  Aranyak
//
//  The speech-to-text seam — now batch, not live: record the whole clip, then
//  transcribe the file. Voice stays on-device to honor the privacy promise; the
//  engine is swappable (WhisperKit for accuracy, Apple's recognizer as the
//  always-available fallback).
//

import Foundation

protocol SpeechEngine: AnyObject {
    /// Whether this engine can run on the current device/OS/build.
    static var isAvailable: Bool { get }

    /// Requests any recognition permission the engine itself needs (e.g. Apple's
    /// Speech Recognition). Microphone permission is handled by the recorder.
    func requestAuthorization() async -> Bool

    /// One-time async setup — load the model (WhisperKit downloads on first use).
    func prepare() async

    /// Transcribes a recorded audio file to text.
    func transcribe(_ audioURL: URL) async throws -> String
}

enum SpeechEngineError: LocalizedError {
    case unavailable
    case notAuthorized
    case emptyTranscript

    var errorDescription: String? {
        switch self {
        case .unavailable: return "On-device transcription isn't available right now."
        case .notAuthorized: return "Speech recognition permission was denied."
        case .emptyTranscript: return "No speech was detected in the recording."
        }
    }
}
