// MinutesEngineFactory.swift
//
// Turns the saved minutes settings into the engine that writes them, and says whether that engine
// can run on this Mac (the agent is installed; the custom API has a URL, a model and a key).

import Foundation

public enum MinutesEngineFactory {
    /// Whether the engine can run now, and why not.
    public enum Readiness: Equatable, Sendable {
        case ready
        case notInstalled(String)
        case missingModel
        case missingKey
        case invalidURL(String)
    }

    public static func readiness(of settings: MinutesSettings, keyStore: APIKeyStore = .shared) -> Readiness {
        let engine = settings.engine
        if let command = engine.commandName {
            return AgentCLIMinutesGenerator.locate(engine) == nil ? .notInstalled(command) : .ready
        }
        do { _ = try APIMinutesGenerator.endpoint(base: settings.apiBaseURL, path: "models") } catch {
            return .invalidURL(error.localizedDescription)
        }
        if settings.choice(for: .customAPI).model == nil { return .missingModel }
        if keyStore.read() == nil { return .missingKey }
        return .ready
    }

    /// The engine for these settings; throws when it cannot run (see `readiness`).
    public static func generator(for settings: MinutesSettings, ownerLabel: String = SpeakerLabels().owner,
                                 keyStore: APIKeyStore = .shared, timeout: TimeInterval? = nil,
                                 apiKey: String? = nil) throws -> any MinutesTextGenerating {
        let engine = settings.engine
        let choice = settings.choice(for: engine)
        if engine == .customAPI {
            guard let model = choice.model else {
                throw MeetingNotesError.processingFailed("choose the API model in Settings first")
            }
            guard let key = apiKey ?? keyStore.read() else {
                throw MeetingNotesError.processingFailed("add the API key in Settings first")
            }
            if let effort = choice.effort, !settings.apiStyle.effortLevels.contains(effort) {
                throw MeetingNotesError.processingFailed("unknown effort \(effort); use one of \(settings.apiStyle.effortLevels.joined(separator: ", "))")
            }
            return APIMinutesGenerator(style: settings.apiStyle, baseURL: settings.apiBaseURL, apiKey: key,
                                       model: model, effort: choice.effort, timeout: timeout ?? 900, ownerLabel: ownerLabel)
        }
        guard let url = AgentCLIMinutesGenerator.locate(engine) else {
            throw MeetingNotesError.notFound("\(engine.displayName) (\(engine.commandName ?? "")) is not installed on this Mac")
        }
        // OpenCode's effort is a model variant, so without a model it has nothing to attach to.
        let effort = engine == .opencode && choice.model == nil ? nil : choice.effort
        try AgentCLIMinutesGenerator.validate(model: choice.model, effort: effort, agent: engine)
        return AgentCLIMinutesGenerator(cliURL: url, agent: engine, model: choice.model, effort: effort,
                                        timeout: timeout ?? 600, ownerLabel: ownerLabel)
    }

    /// Engine, model and effort in one line ("Pi · anthropic/claude-sonnet-5-5 · high").
    public static func summary(of settings: MinutesSettings, defaultModel: String) -> String {
        let choice = settings.choice(for: settings.engine)
        var parts = [settings.engine == .customAPI ? settings.apiStyle.displayName : settings.engine.displayName]
        // For the custom API the destination host is what the owner must see before sending.
        if settings.engine == .customAPI {
            parts.append((try? APIMinutesGenerator.endpoint(base: settings.apiBaseURL, path: "models"))?.host ?? settings.apiBaseURL)
        }
        parts.append(choice.model ?? defaultModel)
        if let effort = choice.effort, !(settings.engine == .opencode && choice.model == nil) { parts.append(effort) }
        return parts.joined(separator: " · ")
    }
}
