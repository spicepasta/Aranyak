//
//  ModelPhase.swift
//  Aranyak
//
//  The vocabulary for the local-model state machine. iOS RAM can't hold the
//  transcription, embedding, and generation models at once, so the runtime
//  moves between these phases, loading one heavy tenant at a time. `swapping`
//  is the brief transition where one model is unloaded and another loaded  - 
//  the UI surfaces it as "waking the model". See LocalModelRuntime.
//

import Foundation

enum ModelPhase: String, Sendable, Equatable {
    /// No heavy model resident.
    case idle
    /// Speech-to-text is running (SpeechAnalyzer now, WhisperKit later).
    case transcribing
    /// Embedding notes for the index.
    case indexing
    /// Answering: the LLM is resident (and the small embedder may coexist).
    case chatting
    /// Mid-transition: unloading one heavy tenant, loading another.
    case swapping
}
