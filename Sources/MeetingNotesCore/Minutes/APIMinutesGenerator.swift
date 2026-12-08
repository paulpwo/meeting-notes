// APIMinutesGenerator.swift
//
// The custom API engine: one HTTPS request to a model provider chosen by the owner, with their own
// key. Two wire formats: the Anthropic Messages API (Claude) and the OpenAI Chat Completions API
// (GPT, and the many servers that copy it: OpenRouter, Ollama, LM Studio, vLLM...).
//
// PRIVACY: this sends the whole transcript to the configured URL. It runs only after the owner
// confirms. The key travels only to that URL, and only over HTTPS (plain HTTP is allowed for a
// server on this Mac or the local network, where the key never crosses the internet).

import Foundation

public struct APIMinutesGenerator: MinutesTextGenerating {
    public let style: APIStyle
    public let baseURL: String
    let apiKey: String
    public let model: String
    public let effort: String?
    let timeout: TimeInterval
    public let ownerLabel: String
    let session: URLSession

    /// Output cap of one answer: room for long minutes, the decisions map JSON and the thinking.
    static let maxTokens = 32_000
    static let anthropicVersion = "2026-10-21"

    public init(style: APIStyle, baseURL: String, apiKey: String, model: String, effort: String? = nil,
                timeout: TimeInterval = 900, ownerLabel: String = SpeakerLabels().owner, session: URLSession = .shared) {
        self.style = style
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
        self.effort = effort
        self.timeout = timeout
        self.ownerLabel = ownerLabel
        self.session = session
    }

    public var sourceLabel: String { "the API" }

    // MARK: URLs

    /// `{base}/v1/<path>`, or `{base}/<path>` when the base already ends in a version
    /// ("https://api.openai.com/v1", "https://openrouter.ai/api/v1"). Refuses plain HTTP except for
    /// this Mac and the local network, so the key never crosses the internet unencrypted.
    public static func endpoint(base: String, path: String) throws -> URL {
        var trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        // Parsers disagree on backslashes, user info and escaped hosts ("http://evil.com\\@localhost"),
        // so a base URL with any of them is refused instead of guessed.
        let authority = trimmed.components(separatedBy: "://").dropFirst().first?.split(separator: "/", maxSplits: 1).first ?? ""
        if trimmed.contains("\\") || trimmed.contains(where: \.isWhitespace) || authority.contains("@") || authority.contains("%") {
            throw MeetingNotesError.processingFailed("the API URL is not valid: \(base)")
        }
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(),
              !host.isEmpty else {
            throw MeetingNotesError.processingFailed("the API URL is not valid: \(base)")
        }
        let local = host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]" || host.hasSuffix(".local")
        guard scheme == "https" || (scheme == "http" && local) else {
            throw MeetingNotesError.processingFailed("the API URL must start with https:// (http:// only for a server on this Mac: localhost, 127.0.0.1 or a .local name)")
        }
        let last = url.lastPathComponent
        let versioned = last.range(of: "^v[0-9]+[a-z0-9]*$", options: .regularExpression) != nil
        guard let full = URL(string: trimmed + (versioned ? "/" : "/v1/") + path) else {
            throw MeetingNotesError.processingFailed("the API URL is not valid: \(base)")
        }
        return full
    }

    // MARK: Requests

    /// The request for one answer. Pure, so it can be tested.
    public func request(prompt: String) throws -> URLRequest {
        let url = try Self.endpoint(base: baseURL, path: style == .anthropic ? "messages" : "chat/completions")
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["model": model, "messages": [["role": "user", "content": prompt]]]
        switch style {
        case .anthropic:
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            request.setValue(Self.anthropicVersion, forHTTPHeaderField: "anthropic-version")
            body["max_tokens"] = Self.maxTokens
            if let effort { body["output_config"] = ["effort": effort] }
        case .openai:
            request.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization")
            if let effort { body["reasoning_effort"] = effort }
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    public func complete(prompt: String) async throws -> String {
        guard !apiKey.isEmpty else { throw MeetingNotesError.processingFailed("the API key is missing; add it in Settings") }
        guard !model.isEmpty else { throw MeetingNotesError.processingFailed("the API model is missing; choose one in Settings") }
        let (data, response) = try await send(request(prompt: prompt))
        return try Self.parseAnswer(style: style, data: data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    private func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            // The key headers would follow a redirect to any host; only same-origin redirects pass.
            return try await session.data(for: request, delegate: SameOriginRedirects())
        } catch {
            throw MeetingNotesError.processingFailed("could not reach the API: \(error.localizedDescription)")
        }
    }

    /// The answer text, or an error carrying the provider's own message. Pure, so it can be tested.
    public static func parseAnswer(style: APIStyle, data: Data, status: Int) throws -> String {
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard (200..<300).contains(status) else {
            throw MeetingNotesError.processingFailed("the API answered \(status): \(errorMessage(object, data: data))")
        }
        guard let object else { throw MeetingNotesError.processingFailed("the API answer is not JSON") }
        switch style {
        case .anthropic:
            let stop = object["stop_reason"] as? String
            if stop == "refusal" {
                throw MeetingNotesError.processingFailed("the model declined to write these minutes")
            }
            let blocks = object["content"] as? [[String: Any]] ?? []
            let text = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
            if stop == "max_tokens" {
                throw MeetingNotesError.processingFailed("the answer was cut off at the output limit; try a lower effort")
            }
            return text
        case .openai:
            let choice = (object["choices"] as? [[String: Any]])?.first
            let message = choice?["message"] as? [String: Any]
            if let refusal = message?["refusal"] as? String, !refusal.isEmpty {
                throw MeetingNotesError.processingFailed("the model declined to write these minutes: \(refusal)")
            }
            if choice?["finish_reason"] as? String == "length" {
                throw MeetingNotesError.processingFailed("the answer was cut off at the output limit; try a lower effort")
            }
            if let text = message?["content"] as? String { return text }
            // Some compatible servers send content as a list of parts.
            let parts = message?["content"] as? [[String: Any]] ?? []
            return parts.compactMap { $0["text"] as? String }.joined()
        }
    }

    /// The provider's error text: {"error": {"message": ...}}, {"error": "..."} or the raw body.
    static func errorMessage(_ object: [String: Any]?, data: Data) -> String {
        if let error = object?["error"] as? [String: Any], let message = error["message"] as? String { return message }
        if let message = object?["error"] as? String { return message }
        if let message = object?["message"] as? String { return message }
        let raw = String(decoding: data.prefix(300), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? "no details" : raw
    }

    // MARK: Models

    /// The model ids the provider lists at {base}/v1/models (both formats answer {"data": [{"id"}]}).
    public func listModels() async throws -> [String] {
        guard !apiKey.isEmpty else { throw MeetingNotesError.processingFailed("the API key is missing; add it in Settings") }
        var url = try Self.endpoint(base: baseURL, path: "models")
        if style == .anthropic, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            parts.queryItems = [URLQueryItem(name: "limit", value: "1000")]
            url = parts.url ?? url
        }
        var request = URLRequest(url: url, timeoutInterval: 30)
        switch style {
        case .anthropic:
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            request.setValue(Self.anthropicVersion, forHTTPHeaderField: "anthropic-version")
        case .openai:
            request.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await send(request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard (200..<300).contains(status) else {
            throw MeetingNotesError.processingFailed("the API answered \(status): \(Self.errorMessage(object, data: data))")
        }
        let ids = (object?["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        return Array(Set(ids)).sorted()
    }
}

/// Refuses redirects to another scheme, host or port, so the API key never reaches a host the owner
/// did not type. A refused redirect ends the request with the redirect response itself.
final class SameOriginRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard let from = task.originalRequest?.url, let to = request.url,
              from.scheme?.lowercased() == to.scheme?.lowercased(),
              from.host?.lowercased() == to.host?.lowercased(), from.port == to.port else { return nil }
        return request
    }
}
