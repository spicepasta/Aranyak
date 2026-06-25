//
//  AudioRecorder.swift
//  Aranyak
//
//  Records the microphone to a temporary 16 kHz mono WAV file — the format
//  Whisper (and Apple's recognizer) want. Batch capture: start, talk, stop,
//  then hand the file to a SpeechEngine. No live streaming.
//

import Foundation
import AVFoundation

@MainActor
final class AudioRecorder {
    private var recorder: AVAudioRecorder?
    private(set) var fileURL: URL?

    func requestPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { continuation.resume(returning: $0) }
        }
    }

    /// Begins recording to a fresh temp file. Returns its URL.
    @discardableResult
    func start() throws -> URL {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: [.duckOthers])
        try session.setActive(true, options: .notifyOthersOnDeactivation)

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("recording-\(UUID().uuidString).wav")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ]
        let recorder = try AVAudioRecorder(url: url, settings: settings)
        guard recorder.record() else {
            throw NSError(domain: "Aranyak.AudioRecorder", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "Couldn't start recording."])
        }
        self.recorder = recorder
        self.fileURL = url
        return url
    }

    /// Stops recording and returns the finished file URL.
    @discardableResult
    func stop() -> URL? {
        recorder?.stop()
        recorder = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        return fileURL
    }

    /// Stops and deletes the recording (user cancelled).
    func cancel() {
        recorder?.stop()
        recorder = nil
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
        fileURL = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Deletes the kept file after a successful transcription.
    func discardFile() {
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
        fileURL = nil
    }
}
