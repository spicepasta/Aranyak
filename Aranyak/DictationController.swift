//
//  DictationController.swift
//  Aranyak
//
//  The observable the UI binds to for voice notes. Batch flow: record the whole
//  clip → "processing" → transcribe the file → (optional FM cleanup) → deliver
//  the transcript. On a transcription error the audio is kept so the user can
//  retry. Delegates capture to AudioRecorder and transcription to a SpeechEngine
//  (WhisperKit when linked, else Apple's recognizer).
//

import SwiftUI

@MainActor
@Observable
final class DictationController {
    enum Status: Equatable {
        case idle
        case recording
        case processing
        case denied
        case failed(String)
    }

    private(set) var status: Status = .idle
    private(set) var elapsed: TimeInterval = 0

    /// Called with the final (optionally cleaned) transcript on success.
    var onTranscript: ((String) -> Void)?

    private let recorder = AudioRecorder()
    private let engine: SpeechEngine
    private let cleanup: Bool
    private var timerTask: Task<Void, Never>?
    private var hasSavedAudio = false

    // FM cleanup is de-linked by default: raw WhisperKit output goes straight to
    // the note so the transcription engine can be evaluated on its own. Pass
    // `cleanup: true` (or flip this default) to re-link the FoundationModels pass.
    init(engine: SpeechEngine? = nil, cleanup: Bool = false) {
        self.engine = engine ?? Self.makeDefaultEngine()
        self.cleanup = cleanup
    }

    /// Accuracy order: OpenAI (when the cloud tier is on) > WhisperKit (when
    /// linked) > Apple's recognizer. Resolved per controller, so flipping the
    /// cloud toggle applies to the next dictation.
    private static func makeDefaultEngine() -> SpeechEngine {
        if OpenAISpeechEngine.isAvailable { return OpenAISpeechEngine() }
        return WhisperKitSpeechEngine.isAvailable ? WhisperKitSpeechEngine() : AppleBatchSpeechEngine()
    }

    // MARK: - Derived

    var isRecording: Bool { status == .recording }
    var isProcessing: Bool { status == .processing }
    var isBusy: Bool { isRecording || isProcessing }
    var isFailed: Bool { if case .failed = status { return true } else { return false } }

    var elapsedString: String {
        let total = Int(elapsed)
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    // MARK: - Lifecycle

    func start() async {
        guard status == .idle || isFailed || status == .denied else { return }
        guard await recorder.requestPermission() else { status = .denied; return }
        _ = await engine.requestAuthorization() // Apple needs Speech auth; WhisperKit no-ops

        do {
            try recorder.start()
            elapsed = 0
            status = .recording
            startTimer()
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    func stopAndTranscribe() async {
        guard isRecording else { return }
        stopTimer()
        guard let url = recorder.stop() else {
            status = .failed("The recording was lost. Try again.")
            return
        }
        hasSavedAudio = true
        await process(url)
    }

    /// Re-runs transcription on the saved audio after a failure.
    func retry() async {
        guard hasSavedAudio, let url = recorder.fileURL else { status = .idle; return }
        await process(url)
    }

    /// Discards the recording/audio and returns to idle.
    func cancel() {
        stopTimer()
        recorder.cancel()
        hasSavedAudio = false
        status = .idle
    }

    // MARK: - Processing

    private func process(_ url: URL) async {
        status = .processing
        do {
            await engine.prepare()
            var text = try await engine.transcribe(url).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                status = .failed("No speech detected — your audio is saved. Try again.")
                return
            }
            if cleanup { text = await TranscriptCleaner.clean(text) }
            onTranscript?(text)
            recorder.discardFile()
            hasSavedAudio = false
            status = .idle
        } catch {
            // Keep the audio so the user can retry from the saved recording.
            status = .failed("Couldn't transcribe — your audio is saved. Try again.")
        }
    }

    // MARK: - Timer

    private func startTimer() {
        timerTask?.cancel()
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, self.isRecording else { break }
                self.elapsed += 1
            }
        }
    }

    private func stopTimer() {
        timerTask?.cancel()
        timerTask = nil
    }
}
