//
//  OpenAISpeechEngine.swift
//  Aranyak
//
//  Cloud transcription behind the SpeechEngine seam - the accuracy tier when
//  the OpenAI key is configured. The recorded clip is multipart-uploaded to
//  /v1/audio/transcriptions; on any failure the caller's error path keeps the
//  audio for retry (DictationController already handles that). WhisperKit /
//  Apple remain the on-device fallbacks when the cloud tier is off.
//
//  Privacy note: this is the one feature that sends raw audio off-device  - 
//  gated on the same explicit cloud toggle as answers, and labeled in Settings.
//

import Foundation
import os

final class OpenAISpeechEngine: SpeechEngine {
    /// The transcription model. gpt-4o-transcribe beats whisper-1 on accents
    /// and noisy audio at similar cost.
    private static let model = "gpt-4o-transcribe"

    private let logger = Logger(subsystem: "com.AMS.Aranyak", category: "OpenAISpeechEngine")

    static var isAvailable: Bool {
        OpenAICloudConfig.isConfigured
    }

    func requestAuthorization() async -> Bool {
        true // no OS permission beyond the microphone, which the recorder owns
    }

    func prepare() async {}

    func transcribe(_ audioURL: URL) async throws -> String {
        guard let key = OpenAICloudConfig.apiKey, !key.isEmpty else {
            throw SpeechEngineError.unavailable
        }
        let audioData = try Data(contentsOf: audioURL)

        let boundary = "aranyak-\(UUID().uuidString)"
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/audio/transcriptions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()
        func appendField(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        appendField("model", Self.model)
        appendField("response_format", "json")
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(audioURL.lastPathComponent)\"\r\nContent-Type: audio/m4a\r\n\r\n".utf8))
        body.append(audioData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        request.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let detail = String(data: data, encoding: .utf8)?.prefix(200) ?? ""
            logger.error("Transcription failed (\(http.statusCode)): \(detail, privacy: .public)")
            throw SpeechEngineError.unavailable
        }

        struct Transcription: Decodable { let text: String }
        let transcript = try JSONDecoder().decode(Transcription.self, from: data).text
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !transcript.isEmpty else { throw SpeechEngineError.emptyTranscript }
        return transcript
    }
}
