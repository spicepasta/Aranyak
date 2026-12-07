//
//  CloudInferenceEngine.swift
//  Aranyak
//
//  OpenAI chat behind the same InferenceEngine seam as FM and MLX - the
//  quality tier. GroundedPrompt strings pass through unchanged as the user
//  message; the thin system prompt mirrors FoundationModelsEngine's (behavior
//  lives in the prompt, identity lives here). Streaming parses SSE deltas and
//  yields CUMULATIVE snapshots per the protocol contract.
//

import Foundation
import os

final class CloudInferenceEngine: InferenceEngine {
    private let model: String
    private let logger = Logger(subsystem: "com.AMS.Aranyak", category: "CloudInferenceEngine")

    var displayName: String { model }

    private static let instructions = """
    You are Aranyak, a warm, private companion and personal chief of staff. \
    Follow the instructions in each prompt exactly — especially what may and \
    may not be claimed about the user. Never invent personal facts.
    """

    init(model: String = OpenAICloudConfig.chatModel) {
        self.model = model
    }

    var isAvailable: Bool {
        OpenAICloudConfig.isConfigured
    }

    // MARK: - Generate

    func generate(prompt: String) async throws -> String {
        let request = try makeRequest(prompt: prompt, stream: false)
        let (data, response) = try await URLSession.shared.data(for: request)
        try Self.checkStatus(response, data: data)

        struct Completion: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { let content: String? }
                let message: Message
            }
            let choices: [Choice]
        }
        let completion = try JSONDecoder().decode(Completion.self, from: data)
        guard let content = completion.choices.first?.message.content, !content.isEmpty else {
            throw CloudEngineError.emptyResponse
        }
        return content
    }

    // MARK: - Agent loop (streamed tool calling)

    private static let agentInstructions = instructions + """
     You can ACT for the user through tools: calendar events, tasks, habit \
    check-offs, and journal search. Use a tool whenever the user asks you to \
    do or record something, or when a journal search would materially improve \
    the answer. After acting, confirm naturally and concretely what you did \
    (name, date, time, which calendar). Never claim an action you didn't take.
    """

    /// Streams a reply that may call tools. Each iteration streams; content
    /// deltas yield cumulative snapshots to the UI, tool-call deltas
    /// accumulate until finish_reason == tool_calls, execute on the main
    /// actor, and the loop continues with the results appended. Capped
    /// iterations keep a confused model from looping forever.
    func agentStream(prompt: String, toolbox: AgentToolbox) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var messages: [[String: Any]] = [
                        ["role": "system", "content": Self.agentInstructions],
                        ["role": "user", "content": prompt]
                    ]

                    for _ in 0..<4 {
                        let request = try self.makeAgentRequest(messages: messages)
                        let (bytes, response) = try await URLSession.shared.bytes(for: request)
                        try Self.checkStatus(response, data: nil)

                        var accumulated = ""
                        var calls: [Int: (id: String, name: String, arguments: String)] = [:]
                        var finishReason: String?

                        for try await line in bytes.lines {
                            guard !Task.isCancelled else { return }
                            guard line.hasPrefix("data: ") else { continue }
                            let payload = String(line.dropFirst(6))
                            if payload == "[DONE]" { break }
                            guard let data = payload.data(using: .utf8),
                                  let chunk = try? JSONDecoder().decode(AgentDelta.self, from: data),
                                  let choice = chunk.choices.first else { continue }

                            if let piece = choice.delta.content, !piece.isEmpty {
                                accumulated += piece
                                continuation.yield(accumulated)
                            }
                            for fragment in choice.delta.tool_calls ?? [] {
                                var call = calls[fragment.index] ?? (id: "", name: "", arguments: "")
                                if let id = fragment.id { call.id = id }
                                if let name = fragment.function?.name { call.name += name }
                                if let args = fragment.function?.arguments { call.arguments += args }
                                calls[fragment.index] = call
                            }
                            if let reason = choice.finish_reason { finishReason = reason }
                        }

                        if finishReason == "tool_calls", !calls.isEmpty {
                            let ordered = calls.sorted { $0.key < $1.key }.map(\.value)
                            messages.append([
                                "role": "assistant",
                                "tool_calls": ordered.map { call in
                                    ["id": call.id, "type": "function",
                                     "function": ["name": call.name, "arguments": call.arguments]] as [String: Any]
                                }
                            ])
                            for call in ordered {
                                let result = await toolbox.execute(name: call.name, argumentsJSON: call.arguments)
                                messages.append(["role": "tool", "tool_call_id": call.id, "content": result])
                            }
                            continue
                        }

                        guard !accumulated.isEmpty else { throw CloudEngineError.emptyResponse }
                        continuation.finish()
                        return
                    }
                    throw CloudEngineError.emptyResponse // exceeded the iteration cap
                } catch {
                    self.logger.error("Agent stream failed: \(error.localizedDescription, privacy: .public)")
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private struct AgentDelta: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable {
                struct ToolCall: Decodable {
                    struct Function: Decodable {
                        let name: String?
                        let arguments: String?
                    }
                    let index: Int
                    let id: String?
                    let function: Function?
                }
                let content: String?
                let tool_calls: [ToolCall]?
            }
            let delta: Delta
            let finish_reason: String?
        }
        let choices: [Choice]
    }

    private func makeAgentRequest(messages: [[String: Any]]) throws -> URLRequest {
        guard let key = OpenAICloudConfig.apiKey, !key.isEmpty else {
            throw InferenceEngineError.unavailable
        }
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "model": model,
            "messages": messages,
            "tools": AgentToolbox.specs,
            "max_completion_tokens": 900,
            "stream": true
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    // MARK: - Vision (health reports)

    /// One-shot image analysis - used by the consent-gated health-report flow.
    /// The image leaves the device ONLY through this path, and only after the
    /// user named the report in chat.
    func analyzeImage(prompt: String, imageJPEG: Data) async throws -> String {
        guard let key = OpenAICloudConfig.apiKey, !key.isEmpty else {
            throw InferenceEngineError.unavailable
        }
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let dataURL = "data:image/jpeg;base64,\(imageJPEG.base64EncodedString())"
        let body: [String: Any] = [
            "model": model,
            "messages": [
                ["role": "system", "content": Self.instructions],
                ["role": "user", "content": [
                    ["type": "text", "text": prompt],
                    ["type": "image_url", "image_url": ["url": dataURL]]
                ]]
            ],
            "max_completion_tokens": 900
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        try Self.checkStatus(response, data: data)

        struct Completion: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { let content: String? }
                let message: Message
            }
            let choices: [Choice]
        }
        guard let content = try JSONDecoder().decode(Completion.self, from: data).choices.first?.message.content,
              !content.isEmpty else { throw CloudEngineError.emptyResponse }
        return content
    }

    // MARK: - Stream

    func generateStream(prompt: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let request = try self.makeRequest(prompt: prompt, stream: true)
                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    try Self.checkStatus(response, data: nil)

                    struct Delta: Decodable {
                        struct Choice: Decodable {
                            struct DeltaContent: Decodable { let content: String? }
                            let delta: DeltaContent
                        }
                        let choices: [Choice]
                    }

                    var accumulated = ""
                    for try await line in bytes.lines {
                        guard !Task.isCancelled else { break }
                        guard line.hasPrefix("data: ") else { continue }
                        let payload = String(line.dropFirst(6))
                        if payload == "[DONE]" { break }
                        guard let data = payload.data(using: .utf8),
                              let chunk = try? JSONDecoder().decode(Delta.self, from: data),
                              let piece = chunk.choices.first?.delta.content, !piece.isEmpty
                        else { continue }
                        accumulated += piece
                        continuation.yield(accumulated)
                    }
                    guard !accumulated.isEmpty else { throw CloudEngineError.emptyResponse }
                    continuation.finish()
                } catch {
                    self.logger.error("Cloud stream failed: \(error.localizedDescription, privacy: .public)")
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Request plumbing

    private func makeRequest(prompt: String, stream: Bool) throws -> URLRequest {
        guard let key = OpenAICloudConfig.apiKey, !key.isEmpty else {
            throw InferenceEngineError.unavailable
        }
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        var body: [String: Any] = [
            "model": model,
            "messages": [
                ["role": "system", "content": Self.instructions],
                ["role": "user", "content": prompt]
            ],
            "max_completion_tokens": 800
        ]
        if stream { body["stream"] = true }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private static func checkStatus(_ response: URLResponse, data: Data?) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            let detail = data.flatMap { String(data: $0, encoding: .utf8) }?.prefix(300)
            throw CloudEngineError.httpError(status: http.statusCode, detail: detail.map(String.init))
        }
    }
}

enum CloudEngineError: LocalizedError {
    case httpError(status: Int, detail: String?)
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .httpError(let status, let detail):
            return "OpenAI request failed (\(status)). \(detail ?? "")"
        case .emptyResponse:
            return "OpenAI returned an empty response."
        }
    }
}
