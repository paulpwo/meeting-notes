// MinutesEngine.swift
//
// Which AI writes the minutes, and with which model and effort. The agents the owner already has
// installed (Claude Code, Pi, Gentle Shell, OpenCode), run once with no tools, and a custom API
// (base URL + key) that speaks the Anthropic Messages API (Claude) or the OpenAI Chat Completions
// API (GPT and compatible servers). The choice lives under "minutes" in settings.json, next to the
// active speech model; the custom API key lives in the macOS Keychain, never in settings.json.

import Foundation
import Security

/// Where the minutes are written.
public enum MinutesEngine: String, Codable, CaseIterable, Sendable, Identifiable {
    case claudeCode = "claude"
    case pi
    case gentleShell = "gentle-shell"
    case opencode
    case customAPI = "api"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .pi: return "Pi"
        case .gentleShell: return "Gentle Shell"
        case .opencode: return "OpenCode"
        case .customAPI: return "API"
        }
    }

    /// The command line tool behind an agent engine; nil for the custom API.
    public var commandName: String? {
        switch self {
        case .claudeCode: return "claude"
        case .pi: return "pi"
        case .gentleShell: return "gentle-shell"
        case .opencode: return "opencode"
        case .customAPI: return nil
        }
    }

    /// Effort levels the engine accepts, lowest first.
    public func effortLevels(apiStyle: APIStyle = .anthropic) -> [String] {
        switch self {
        case .claudeCode: return ["low", "medium", "high", "xhigh", "max"]
        case .pi, .gentleShell: return ["off", "minimal", "low", "medium", "high", "xhigh", "max"]
        // OpenCode takes the effort as the model variant (provider/model#variant).
        case .opencode: return ["minimal", "low", "medium", "high", "xhigh", "max"]
        case .customAPI: return apiStyle.effortLevels
        }
    }
}

/// The wire format of a custom API.
public enum APIStyle: String, Codable, CaseIterable, Sendable, Identifiable {
    /// POST {base}/v1/messages with x-api-key (Claude, and Anthropic-compatible gateways).
    case anthropic
    /// POST {base}/v1/chat/completions with a Bearer key (GPT, OpenRouter, Ollama, LM Studio...).
    case openai

    public var id: String { rawValue }
    public var displayName: String { self == .anthropic ? "Claude (Anthropic)" : "GPT (OpenAI)" }
    public var defaultBaseURL: String { self == .anthropic ? "https://api.anthropic.com" : "https://api.openai.com/v1" }
    public var effortLevels: [String] {
        self == .anthropic ? ["low", "medium", "high", "xhigh", "max"] : ["none", "minimal", "low", "medium", "high", "xhigh"]
    }
}

/// Model and effort for one engine. nil means the engine's own default.
public struct MinutesModelChoice: Codable, Equatable, Sendable {
    public var model: String?
    public var effort: String?
    public init(model: String? = nil, effort: String? = nil) {
        self.model = model.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        self.effort = effort.flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// Everything the owner chose about minutes. Each engine keeps its own model and effort, so
/// switching engines and back restores the earlier choice.
public struct MinutesSettings: Codable, Equatable, Sendable {
    public var engine: MinutesEngine
    public var choices: [String: MinutesModelChoice]
    public var apiStyle: APIStyle
    public var apiBaseURL: String

    /// Effort a new choice starts with.
    public static let defaultEffort = "medium"

    public init(engine: MinutesEngine = .claudeCode, choices: [String: MinutesModelChoice] = [:],
                apiStyle: APIStyle = .anthropic, apiBaseURL: String? = nil) {
        self.engine = engine
        self.choices = choices
        self.apiStyle = apiStyle
        self.apiBaseURL = apiBaseURL ?? apiStyle.defaultBaseURL
    }

    /// The saved choice, or the starting one: the agent's default model at medium effort. OpenCode
    /// (effort is a model variant) and the custom API (not every model takes an effort) start
    /// without an effort.
    public func choice(for engine: MinutesEngine) -> MinutesModelChoice {
        if let saved = choices[engine.rawValue] { return saved }
        return MinutesModelChoice(effort: engine == .opencode || engine == .customAPI ? nil : Self.defaultEffort)
    }

    public mutating func setChoice(_ choice: MinutesModelChoice, for engine: MinutesEngine) {
        choices[engine.rawValue] = choice
    }

    // Older or hand-edited files may miss fields: decode each with a default.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        engine = (try? c.decode(MinutesEngine.self, forKey: .engine)) ?? .claudeCode
        choices = (try? c.decode([String: MinutesModelChoice].self, forKey: .choices)) ?? [:]
        apiStyle = (try? c.decode(APIStyle.self, forKey: .apiStyle)) ?? .anthropic
        apiBaseURL = (try? c.decode(String.self, forKey: .apiBaseURL)) ?? apiStyle.defaultBaseURL
    }
}

/// Reads and writes the "minutes" key of settings.json, keeping every other key (the active
/// speech model lives in the same file).
public final class MinutesSettingsStore: @unchecked Sendable {
    public static let shared = MinutesSettingsStore()
    private static let key = "minutes"

    public let settingsURL: URL
    private let lock = NSLock()

    public init(settingsURL: URL = AsrModelCatalog.defaultSettingsURL) {
        self.settingsURL = settingsURL
    }

    public func load() -> MinutesSettings {
        lock.lock(); defer { lock.unlock() }
        guard let object = readObject(), let value = object[Self.key],
              let data = try? JSONSerialization.data(withJSONObject: value),
              let settings = try? JSONDecoder().decode(MinutesSettings.self, from: data) else { return MinutesSettings() }
        return settings
    }

    public func save(_ settings: MinutesSettings) throws {
        lock.lock(); defer { lock.unlock() }
        var object = readObject() ?? [:]
        let data = try JSONEncoder().encode(settings)
        object[Self.key] = try JSONSerialization.jsonObject(with: data)
        try FileManager.default.createDirectory(at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
            .write(to: settingsURL, options: .atomic)
    }

    private func readObject() -> [String: Any]? {
        (try? Data(contentsOf: settingsURL)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
}

/// The custom API key, in the login Keychain as a generic password of this app.
public struct APIKeyStore: Sendable {
    public static let shared = APIKeyStore()
    public let service: String
    public let account: String

    public init(service: String = "dev.meetingnotes.app.minutes-api", account: String = "custom-api") {
        self.service = service
        self.account = account
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    public func read() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data,
              let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        return key
    }

    /// Saves the key; an empty key removes it.
    public func save(_ key: String) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return try delete() }
        let data = Data(trimmed.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
            let added = SecItemAdd(add as CFDictionary, nil)
            guard added == errSecSuccess else { throw MeetingNotesError.processingFailed("could not save the API key in the Keychain (\(added))") }
        } else if status != errSecSuccess {
            throw MeetingNotesError.processingFailed("could not save the API key in the Keychain (\(status))")
        }
    }

    public func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw MeetingNotesError.processingFailed("could not remove the API key from the Keychain (\(status))")
        }
    }
}
