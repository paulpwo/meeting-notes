// MinutesEngineSection.swift
//
// Settings > Minutes: which AI writes the minutes. The installed agents (Claude Code, Pi, Gentle
// Shell, OpenCode) are detected and marked; each keeps its own model (the agent's list, or any id
// typed by hand, or the agent's default) and effort. The custom API takes a format (Claude or GPT),
// a base URL, a key (saved in the Keychain) and a model from the provider's list. "Test" sends a
// one-line prompt to check the whole chain before a real meeting is sent.

import AppKit
import MeetingNotesCore
import SwiftUI

/// The minutes settings shared by Settings, the meeting view and minutes generation.
@MainActor
final class MinutesEngineModel: ObservableObject {
    static let shared = MinutesEngineModel()

    @Published var settings: MinutesSettings {
        didSet {
            guard settings != oldValue else { return }
            do { try store.save(settings) } catch { errorMessage = error.localizedDescription }
            if settings.engine != oldValue.engine || settings.apiStyle != oldValue.apiStyle || settings.apiBaseURL != oldValue.apiBaseURL {
                models = []
                testResult = nil
            }
            refresh()
        }
    }
    @Published private(set) var readiness: MinutesEngineFactory.Readiness = .ready
    @Published private(set) var installed: [MinutesEngine: Bool] = [:]
    @Published private(set) var hasKey = false
    @Published private(set) var models: [AgentCLIMinutesGenerator.ModelOption] = []
    @Published private(set) var loadingModels = false
    @Published private(set) var testing = false
    @Published private(set) var testResult: Result<String, Error>?
    @Published var errorMessage: String?

    private let store: MinutesSettingsStore
    private let keyStore: APIKeyStore

    init(store: MinutesSettingsStore = .shared, keyStore: APIKeyStore = .shared) {
        self.store = store
        self.keyStore = keyStore
        settings = store.load()
        refresh()
    }

    func refresh() {
        var map: [MinutesEngine: Bool] = [:]
        for engine in MinutesEngine.allCases where engine.commandName != nil {
            map[engine] = AgentCLIMinutesGenerator.locate(engine) != nil
        }
        installed = map
        hasKey = keyStore.read() != nil
        readiness = MinutesEngineFactory.readiness(of: settings, keyStore: keyStore)
    }

    var isReady: Bool { readiness == .ready }

    /// Claude Desktop is installed but Claude Code is not: say what is missing.
    var hasClaudeDesktopOnly: Bool {
        installed[.claudeCode] != true && NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop") != nil
    }

    var choice: MinutesModelChoice {
        get { settings.choice(for: settings.engine) }
        set { settings.setChoice(newValue, for: settings.engine) }
    }

    /// "Claude Code · sonnet · medium", for the confirmation before sending.
    var summary: String { MinutesEngineFactory.summary(of: settings, defaultModel: tr("default model")) }

    /// One line on why the engine cannot run, or nil when it can.
    var problem: String? {
        switch readiness {
        case .ready: return nil
        case .notInstalled(let command):
            if settings.engine == .claudeCode && hasClaudeDesktopOnly {
                return tr("Claude Desktop is installed, but minutes need Claude Code (the claude command). Install Claude Code or choose another engine in Settings.")
            }
            return trf("%@ is not installed on this Mac (command %@). Install it or choose another engine in Settings.", settings.engine.displayName, command)
        case .missingModel: return tr("Choose the API model in Settings.")
        case .missingKey: return tr("Add the API key in Settings.")
        case .invalidURL(let message): return message
        }
    }

    func saveKey(_ key: String) {
        do { try keyStore.save(key) } catch { errorMessage = error.localizedDescription }
        testResult = nil
        refresh()
    }

    func removeKey() {
        do { try keyStore.delete() } catch { errorMessage = error.localizedDescription }
        testResult = nil
        refresh()
    }

    func loadModels() {
        guard !loadingModels else { return }
        loadingModels = true
        errorMessage = nil
        let settings = self.settings
        let keyStore = self.keyStore
        Task {
            do {
                if settings.engine == .customAPI {
                    let generator = APIMinutesGenerator(style: settings.apiStyle, baseURL: settings.apiBaseURL,
                                                        apiKey: keyStore.read() ?? "", model: "")
                    models = try await generator.listModels().map { AgentCLIMinutesGenerator.ModelOption(id: $0) }
                } else if let url = AgentCLIMinutesGenerator.locate(settings.engine) {
                    models = try await AgentCLIMinutesGenerator.listModels(agent: settings.engine, cliURL: url)
                }
                if models.isEmpty { errorMessage = tr("No models were listed.") }
            } catch {
                errorMessage = trf("Could not list the models: %@", error.localizedDescription)
            }
            loadingModels = false
        }
    }

    /// Whether the chosen model takes an effort (false only when the agent says it does not think).
    var modelTakesEffort: Bool {
        if settings.engine == .opencode && choice.model == nil { return false }
        guard let model = choice.model, let option = models.first(where: { $0.id == model }) else { return true }
        return option.supportsEffort
    }

    /// Sends a one-line prompt through the chosen engine.
    func test() {
        guard !testing else { return }
        testing = true
        testResult = nil
        let settings = self.settings
        let keyStore = self.keyStore
        Task {
            do {
                let generator = try MinutesEngineFactory.generator(for: settings, keyStore: keyStore, timeout: 120)
                let answer = try await generator.complete(prompt: "Reply with exactly the word OK and nothing else.")
                let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty { throw MeetingNotesError.processingFailed("the answer was empty") }
                testResult = .success(String(trimmed.prefix(60)))
            } catch {
                testResult = .failure(error)
            }
            testing = false
        }
    }
}

struct MinutesEngineSection: View {
    @ObservedObject private var engines = MinutesEngineModel.shared
    @State private var keyDraft = ""
    @State private var baseDraft = ""

    var body: some View {
        Section {
            Picker(tr("Engine"), selection: $engines.settings.engine) {
                ForEach(MinutesEngine.allCases) { engine in
                    Text(verbatim: engineLabel(engine)).tag(engine)
                }
            }
            if engines.settings.engine == .customAPI {
                apiFields
            } else {
                agentStatus
            }
            modelRow
            effortRow
            HStack {
                Button(tr("Test")) { engines.test() }
                    .disabled(engines.testing || !engines.isReady)
                if engines.testing { ProgressView().controlSize(.small) }
                testOutcome
                Spacer()
            }
            if let problem = engines.problem {
                Label(problem, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
            if let error = engines.errorMessage {
                Text(verbatim: error).font(.caption).foregroundStyle(.red)
            }
            Text(verbatim: tr("The engine runs with no tools: it only receives the transcript text, after you confirm. Each engine keeps its own model and effort."))
                .font(.caption).foregroundStyle(.secondary)
        } header: {
            Label(tr("Minutes"), systemImage: "sparkles")
        }
        .onAppear {
            engines.refresh()
            baseDraft = engines.settings.apiBaseURL
        }
    }

    private func engineLabel(_ engine: MinutesEngine) -> String {
        if engine == .customAPI { return tr("Custom API") }
        return engine.displayName + (engines.installed[engine] == true ? "  ✓" : "  — " + tr("not installed"))
    }

    @ViewBuilder private var agentStatus: some View {
        let engine = engines.settings.engine
        if engines.installed[engine] == true, let url = AgentCLIMinutesGenerator.locate(engine) {
            Label(trf("Installed: %@", url.path), systemImage: "checkmark.circle.fill")
                .font(.caption).foregroundStyle(.green)
        }
    }

    @ViewBuilder private var apiFields: some View {
        Picker(tr("Format"), selection: Binding(get: { engines.settings.apiStyle }, set: { style in
            // A base URL still at the other format's default follows the new format.
            let wasDefault = engines.settings.apiBaseURL == engines.settings.apiStyle.defaultBaseURL
            engines.settings.apiStyle = style
            if wasDefault { engines.settings.apiBaseURL = style.defaultBaseURL; baseDraft = style.defaultBaseURL }
        })) {
            ForEach(APIStyle.allCases) { style in Text(verbatim: style.displayName).tag(style) }
        }
        TextField(tr("Base URL"), text: $baseDraft, prompt: Text(verbatim: engines.settings.apiStyle.defaultBaseURL))
            .onSubmit { engines.settings.apiBaseURL = baseDraft.trimmingCharacters(in: .whitespacesAndNewlines) }
            .onChange(of: baseDraft) { _, value in engines.settings.apiBaseURL = value.trimmingCharacters(in: .whitespacesAndNewlines) }
        HStack {
            SecureField(tr("API key"), text: $keyDraft, prompt: Text(verbatim: engines.hasKey ? tr("Saved in the Keychain") : "sk-..."))
                .onSubmit { saveKey() }
            Button(tr("Save")) { saveKey() }.disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
            if engines.hasKey {
                Button(tr("Remove"), role: .destructive) { engines.removeKey() }
            }
        }
        if engines.hasKey {
            Label(tr("The key is saved in the macOS Keychain, not in the settings file."), systemImage: "lock.fill")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func saveKey() {
        engines.saveKey(keyDraft)
        keyDraft = ""
    }

    private var modelRow: some View {
        HStack {
            TextField(tr("Model"), text: Binding(get: { engines.choice.model ?? "" }, set: { value in
                engines.choice = MinutesModelChoice(model: value, effort: engines.choice.effort)
            }), prompt: Text(verbatim: engines.settings.engine == .customAPI ? tr("Required") : tr("Agent's default")))
            modelMenu
            Button { engines.loadModels() } label: {
                if engines.loadingModels { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
            }
            .help(tr("Load the models this engine offers"))
            .disabled(engines.loadingModels || (engines.settings.engine == .customAPI ? !engines.hasKey : engines.installed[engines.settings.engine] != true))
        }
    }

    /// The loaded models grouped by provider (the part before "/"), so long lists stay usable.
    private var modelMenu: some View {
        let groups = Dictionary(grouping: engines.models) { option in
            option.id.contains("/") ? String(option.id.split(separator: "/", maxSplits: 1)[0]) : ""
        }
        return Menu(tr("Choose")) {
            if engines.settings.engine != .customAPI {
                Button(tr("Agent's default")) { engines.choice = MinutesModelChoice(model: nil, effort: engines.choice.effort) }
                Divider()
            }
            if engines.models.isEmpty {
                Button(tr("Load the list first")) { engines.loadModels() }
            }
            ForEach(groups.keys.sorted(), id: \.self) { provider in
                let options = groups[provider] ?? []
                if provider.isEmpty || groups.count == 1 {
                    ForEach(options) { option in modelButton(option) }
                } else {
                    Menu(provider) { ForEach(options) { option in modelButton(option) } }
                }
            }
        }
        .fixedSize()
    }

    private func modelButton(_ option: AgentCLIMinutesGenerator.ModelOption) -> some View {
        Button(option.id) {
            var effort = engines.choice.effort
            if !option.supportsEffort { effort = nil }
            engines.choice = MinutesModelChoice(model: option.id, effort: effort)
        }
    }

    @ViewBuilder private var effortRow: some View {
        let levels = engines.settings.engine.effortLevels(apiStyle: engines.settings.apiStyle)
        Picker(tr("Effort"), selection: Binding(get: { engines.choice.effort ?? "" }, set: { value in
            engines.choice = MinutesModelChoice(model: engines.choice.model, effort: value)
        })) {
            Text(verbatim: tr("Default")).tag("")
            ForEach(levels, id: \.self) { level in Text(verbatim: effortName(level)).tag(level) }
        }
        .disabled(!engines.modelTakesEffort)
        if engines.settings.engine == .opencode && engines.choice.model == nil {
            Text(verbatim: tr("In OpenCode the effort is a variant of the model: choose a model to set it."))
                .font(.caption).foregroundStyle(.secondary)
        } else if !engines.modelTakesEffort {
            Text(verbatim: tr("This model does not reason, so it has no effort setting."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func effortName(_ level: String) -> String {
        switch level {
        case "off": return tr("effort off")
        case "none": return tr("effort none")
        case "minimal": return tr("effort minimal")
        case "low": return tr("effort low")
        case "medium": return tr("effort medium")
        case "high": return tr("effort high")
        case "xhigh": return tr("effort xhigh")
        case "max": return tr("effort max")
        default: return level
        }
    }

    @ViewBuilder private var testOutcome: some View {
        switch engines.testResult {
        case .success(let answer):
            Label(trf("Works (answered: %@)", answer), systemImage: "checkmark.circle.fill")
                .font(.caption).foregroundStyle(.green).lineLimit(1)
        case .failure(let error):
            Label(error.localizedDescription, systemImage: "xmark.octagon.fill")
                .font(.caption).foregroundStyle(.red).lineLimit(3)
        case nil:
            EmptyView()
        }
    }
}
