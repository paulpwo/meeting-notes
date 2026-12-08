// MinutesEnginesTests.swift
//
// The minutes engines: agent command lines (claude, pi, gentle-shell, opencode) run against fake
// scripts, model listings parsed from sample output, the custom API's URLs, requests and answers
// (a stubbed URLProtocol, no network), the settings file and the Keychain key store.

import XCTest
@testable import MeetingNotesCore

final class MinutesEnginesTests: XCTestCase {
    private let transcript = Transcript(
        speakers: ["Yo"],
        turns: [TranscriptTurn(speaker: "Yo", start: 3, end: 9, text: "Hola, empecemos.", channel: .mic)])
    private var session: MeetingSession {
        MeetingSession(id: "2026-12-07_1000", title: "Weekly sync", startedAt: Date(timeIntervalSince1970: 1_796_000_000))
    }

    private func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("engines-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func fakeCLI(_ name: String, _ body: String, in dir: URL) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try ("#!/bin/sh\n" + body + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    // MARK: Agent command lines

    func testClaudeArgumentsWithoutChoicesAreUnchanged() {
        XCTAssertEqual(AgentCLIMinutesGenerator.arguments(agent: .claudeCode, model: nil, effort: nil),
                       ["-p", "--output-format", "text", "--no-session-persistence", "--tools", "",
                        "--setting-sources", "project", "--strict-mcp-config"])
    }

    func testClaudeArgumentsCarryModelAndEffort() {
        let args = AgentCLIMinutesGenerator.arguments(agent: .claudeCode, model: "opus", effort: "high")
        XCTAssertEqual(Array(args.suffix(4)), ["--model", "opus", "--effort", "high"])
        XCTAssertTrue(args.contains("--tools"))
    }

    func testPiRunsWithNoToolsNoExtensionsAndThinkingLevel() {
        let args = AgentCLIMinutesGenerator.arguments(agent: .pi, model: "anthropic/claude-sonnet-5-5", effort: "high")
        for flag in ["-p", "--no-tools", "--no-session", "--no-extensions", "--no-skills", "--no-context-files", "--no-mcp"] {
            XCTAssertTrue(args.contains(flag), "missing \(flag)")
        }
        XCTAssertEqual(Array(args.suffix(4)), ["--model", "anthropic/claude-sonnet-5-5", "--thinking", "high"])
        XCTAssertNotEqual(args.first, "--")
    }

    func testGentleShellPassesPiFlagsAfterDoubleDash() {
        let pi = AgentCLIMinutesGenerator.arguments(agent: .pi, model: "m/x", effort: nil)
        XCTAssertEqual(AgentCLIMinutesGenerator.arguments(agent: .gentleShell, model: "m/x", effort: nil), ["--"] + pi)
    }

    func testOpenCodeEffortIsTheModelVariantAndNeedsAModel() {
        let withModel = AgentCLIMinutesGenerator.arguments(agent: .opencode, model: "openai/gpt-5.4", effort: "high")
        XCTAssertEqual(withModel, ["run", "--standalone", "--agent", "meeting-notes", "--format", "json", "-m", "openai/gpt-5.4#high"])
        let noModel = AgentCLIMinutesGenerator.arguments(agent: .opencode, model: nil, effort: "high")
        XCTAssertFalse(noModel.contains("-m"))
    }

    func testOpenCodeConfigTurnsEveryToolOff() throws {
        let config = try JSONSerialization.jsonObject(with: Data(AgentCLIMinutesGenerator.openCodeConfig.utf8)) as? [String: Any]
        XCTAssertEqual((config?["tools"] as? [String: Bool])?["*"], false)
        XCTAssertEqual((config?["permission"] as? [String: String])?["*"], "deny")
        let agent = (config?["agent"] as? [String: Any])?["meeting-notes"] as? [String: Any]
        XCTAssertEqual((agent?["tools"] as? [String: Bool])?["*"], false)
    }

    func testPiEngineSendsPromptOnStdinAndReturnsMarkdown() async throws {
        let dir = try scratch()
        let captured = dir.appendingPathComponent("stdin.txt")
        let cli = try fakeCLI("pi", "echo \"$@\" > '\(dir.path)/args.txt'\ncat > '\(captured.path)'\necho '# Minuta'", in: dir)
        let generator = AgentCLIMinutesGenerator(cliURL: cli, agent: .pi, model: "a/b", effort: "low")
        let text = try await generator.minutes(for: transcript, session: session)
        XCTAssertEqual(text, "# Minuta\n")
        XCTAssertEqual(try String(contentsOf: captured, encoding: .utf8), MinutesPrompt.build(for: transcript, session: session))
        let args = try String(contentsOf: dir.appendingPathComponent("args.txt"), encoding: .utf8)
        XCTAssertTrue(args.contains("--no-tools") && args.contains("--thinking low"))
    }

    func testOpenCodeEngineReadsTextEventsAndGetsTheToolFreeConfig() async throws {
        let dir = try scratch()
        let body = """
        cat > /dev/null
        printf '%s' "$OPENCODE_CONFIG_CONTENT" > '\(dir.path)/config.json'
        echo '{"type":"step_start","part":{"type":"step-start"}}'
        echo '{"type":"text","part":{"type":"text","text":"# Minuta"}}'
        printf '%s\\n' '{"type":"text","part":{"type":"text","text":"\\nCuerpo"}}'
        """
        let cli = try fakeCLI("opencode", body, in: dir)
        let text = try await AgentCLIMinutesGenerator(cliURL: cli, agent: .opencode).minutes(for: transcript, session: session)
        XCTAssertEqual(text, "# Minuta\nCuerpo\n")
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("config.json"), encoding: .utf8),
                       AgentCLIMinutesGenerator.openCodeConfig)
    }

    func testOpenCodeErrorEventBecomesAnError() {
        let output = ##"{"type":"error","error":{"name":"ProviderModelNotFoundError","data":{"message":"model x not found"}}}"##
        XCTAssertThrowsError(try AgentCLIMinutesGenerator.openCodeText(fromJSONLines: output)) { error in
            XCTAssertEqual(error as? MeetingNotesError, .processingFailed("the opencode CLI failed: model x not found"))
        }
    }

    func testAgentErrorsNameTheAgent() async throws {
        let dir = try scratch()
        let cli = try fakeCLI("pi", "cat > /dev/null\necho 'no auth' >&2\nexit 2", in: dir)
        do {
            _ = try await AgentCLIMinutesGenerator(cliURL: cli, agent: .pi).minutes(for: transcript, session: session)
            XCTFail("expected an error")
        } catch let error as MeetingNotesError {
            guard case .processingFailed(let message) = error else { return XCTFail("wrong case") }
            XCTAssertTrue(message.hasPrefix("the pi CLI exited with status 2"))
            XCTAssertTrue(message.contains("no auth"))
        }
    }

    // MARK: Model listings

    func testPiModelTableParsesIdsAndThinkingAndSkipsNoise() {
        let output = """
        gentle-shell: selected gentle-engram lacks engram.startupPolicy=1; update it and recheck
        provider        model                   context  max-out  thinking  images
        anthropic       claude-sonnet-5-5       1M       128K     yes       yes
        omlx            mlx-community--Qwen3-4B 41.0K    32.8K    no        no
        """
        XCTAssertEqual(AgentCLIMinutesGenerator.parsePiModels(output), [
            .init(id: "anthropic/claude-sonnet-5-5", supportsEffort: true),
            .init(id: "omlx/mlx-community--Qwen3-4B", supportsEffort: false),
        ])
    }

    func testPiModelListingRunsListModels() async throws {
        let dir = try scratch()
        let cli = try fakeCLI("gentle-shell", "echo \"$@\" > '\(dir.path)/args.txt'\necho 'provider model thinking'\necho 'openai gpt-5.4 yes'", in: dir)
        let models = try await AgentCLIMinutesGenerator.listModels(agent: .gentleShell, cliURL: cli)
        XCTAssertEqual(models.map(\.id), ["openai/gpt-5.4"])
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("args.txt"), encoding: .utf8), "-- --list-models\n")
    }

    func testClaudeListingIsTheAliases() async throws {
        let models = try await AgentCLIMinutesGenerator.listModels(agent: .claudeCode, cliURL: URL(fileURLWithPath: "/bin/true"))
        XCTAssertEqual(models.map(\.id), ["sonnet", "opus", "haiku"])
    }

    // MARK: Custom API URLs

    func testEndpointAddsV1OnlyWhenTheBaseHasNoVersion() throws {
        XCTAssertEqual(try APIMinutesGenerator.endpoint(base: "https://api.anthropic.com", path: "messages").absoluteString,
                       "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(try APIMinutesGenerator.endpoint(base: "https://api.openai.com/v1/", path: "chat/completions").absoluteString,
                       "https://api.openai.com/v1/chat/completions")
        XCTAssertEqual(try APIMinutesGenerator.endpoint(base: "https://openrouter.ai/api/v1", path: "models").absoluteString,
                       "https://openrouter.ai/api/v1/models")
        XCTAssertEqual(try APIMinutesGenerator.endpoint(base: "http://localhost:11434", path: "chat/completions").absoluteString,
                       "http://localhost:11434/v1/chat/completions")
    }

    func testEndpointRefusesAmbiguousAuthorities() {
        for base in ["http://evil.com\\@localhost", "http://localhost@evil.com", "http://%6cocalhost:1234", "https://api.anthropic.com /v1"] {
            XCTAssertThrowsError(try APIMinutesGenerator.endpoint(base: base, path: "messages"), base)
        }
        XCTAssertThrowsError(try APIMinutesGenerator.endpoint(base: "http://localhost.evil.com", path: "messages"))
        XCTAssertThrowsError(try APIMinutesGenerator.endpoint(base: "http://127.0.0.1.nip.io", path: "messages"))
    }

    func testRedirectToAnotherHostIsRefusedAndTheKeyStays() async throws {
        StubProtocol.handler = nil
        RedirectingProtocol.seen = []
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RedirectingProtocol.self]
        let generator = APIMinutesGenerator(style: .anthropic, baseURL: "https://gateway.example.com", apiKey: "secret",
                                            model: "m", session: URLSession(configuration: configuration))
        do {
            _ = try await generator.complete(prompt: "x")
            XCTFail("expected an error")
        } catch {}
        XCTAssertEqual(RedirectingProtocol.seen, ["gateway.example.com"], "the other host is never contacted")
    }

    func testEndpointRefusesPlainHTTPOnTheInternetAndGarbage() {
        XCTAssertThrowsError(try APIMinutesGenerator.endpoint(base: "http://api.example.com", path: "messages"))
        XCTAssertThrowsError(try APIMinutesGenerator.endpoint(base: "not a url", path: "messages"))
        XCTAssertThrowsError(try APIMinutesGenerator.endpoint(base: "ftp://api.example.com", path: "messages"))
    }

    // MARK: Custom API requests

    func testAnthropicRequestShape() throws {
        let generator = APIMinutesGenerator(style: .anthropic, baseURL: "https://api.anthropic.com", apiKey: "sk-test",
                                            model: "claude-opus-5-5", effort: "high")
        let request = try generator.request(prompt: "hola")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "sk-test")
        XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2026-10-21")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "claude-opus-5-5")
        XCTAssertEqual((body["output_config"] as? [String: String])?["effort"], "high")
        XCTAssertNotNil(body["max_tokens"])
        XCTAssertNil(body["temperature"])
        XCTAssertEqual((body["messages"] as? [[String: String]])?.first?["content"], "hola")
    }

    func testOpenAIRequestShapeAndNoEffortWhenDefault() throws {
        let generator = APIMinutesGenerator(style: .openai, baseURL: "https://api.openai.com/v1", apiKey: "sk-o", model: "gpt-5.4")
        let request = try generator.request(prompt: "hola")
        XCTAssertEqual(request.url?.absoluteString, "https://api.openai.com/v1/chat/completions")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-o")
        XCTAssertNil(request.value(forHTTPHeaderField: "x-api-key"))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertNil(body["reasoning_effort"])
        let withEffort = try APIMinutesGenerator(style: .openai, baseURL: "https://api.openai.com/v1", apiKey: "k", model: "m", effort: "low")
            .request(prompt: "x")
        let body2 = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(withEffort.httpBody)) as? [String: Any])
        XCTAssertEqual(body2["reasoning_effort"] as? String, "low")
    }

    // MARK: Custom API answers

    private func json(_ s: String) -> Data { Data(s.utf8) }

    func testAnthropicAnswerJoinsTextBlocksAndSkipsThinking() throws {
        let data = json(##"{"content":[{"type":"thinking","thinking":""},{"type":"text","text":"# A"},{"type":"text","text":"\nB"}],"stop_reason":"end_turn"}"##)
        XCTAssertEqual(try APIMinutesGenerator.parseAnswer(style: .anthropic, data: data, status: 200), "# A\nB")
    }

    func testAnthropicRefusalAndCutOffAreErrors() {
        XCTAssertThrowsError(try APIMinutesGenerator.parseAnswer(style: .anthropic, data: json(##"{"content":[],"stop_reason":"refusal"}"##), status: 200))
        XCTAssertThrowsError(try APIMinutesGenerator.parseAnswer(style: .anthropic, data: json(##"{"content":[{"type":"text","text":"x"}],"stop_reason":"max_tokens"}"##), status: 200))
    }

    func testOpenAIAnswerAndErrors() throws {
        XCTAssertEqual(try APIMinutesGenerator.parseAnswer(style: .openai, data: json(##"{"choices":[{"message":{"content":"# M"},"finish_reason":"stop"}]}"##), status: 200), "# M")
        XCTAssertThrowsError(try APIMinutesGenerator.parseAnswer(style: .openai, data: json(##"{"choices":[{"message":{"content":"x"},"finish_reason":"length"}]}"##), status: 200))
    }

    func testHTTPErrorCarriesTheProviderMessage() {
        let data = json(##"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"##)
        XCTAssertThrowsError(try APIMinutesGenerator.parseAnswer(style: .anthropic, data: data, status: 401)) { error in
            XCTAssertEqual(error as? MeetingNotesError, .processingFailed("the API answered 401: invalid x-api-key"))
        }
    }

    func testAPIEngineEndToEndThroughAStubbedSession() async throws {
        StubProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.anthropic.com/v1/messages")
            return (200, ##"{"content":[{"type":"text","text":"# Minuta API"}],"stop_reason":"end_turn"}"##)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let generator = APIMinutesGenerator(style: .anthropic, baseURL: "https://api.anthropic.com", apiKey: "k",
                                            model: "claude-opus-5-5", session: URLSession(configuration: configuration))
        let text = try await generator.minutes(for: transcript, session: session)
        XCTAssertEqual(text, "# Minuta API\n")
    }

    func testAPIModelListingReadsDataIds() async throws {
        StubProtocol.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer k")
            return (200, ##"{"data":[{"id":"gpt-5.4"},{"id":"gpt-5.2"}]}"##)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let generator = APIMinutesGenerator(style: .openai, baseURL: "https://api.openai.com/v1", apiKey: "k", model: "",
                                            session: URLSession(configuration: configuration))
        let models = try await generator.listModels()
        XCTAssertEqual(models, ["gpt-5.2", "gpt-5.4"])
    }

    func testAPIEngineWithoutKeyOrModelFailsBeforeSending() async {
        let generator = APIMinutesGenerator(style: .openai, baseURL: "https://api.openai.com/v1", apiKey: "", model: "m")
        do { _ = try await generator.complete(prompt: "x"); XCTFail("expected an error") } catch {}
    }

    // MARK: Settings and key

    func testSettingsRoundTripKeepsOtherKeys() throws {
        let dir = try scratch()
        let url = dir.appendingPathComponent("settings.json")
        try Data(##"{"activeAsrEngine":"nemotron"}"##.utf8).write(to: url)
        let store = MinutesSettingsStore(settingsURL: url)
        XCTAssertEqual(store.load(), MinutesSettings(), "defaults when absent")
        var settings = MinutesSettings(engine: .opencode)
        settings.setChoice(MinutesModelChoice(model: "openai/gpt-5.4", effort: "high"), for: .opencode)
        settings.setChoice(MinutesModelChoice(model: "  ", effort: ""), for: .pi)
        try store.save(settings)
        XCTAssertEqual(store.load(), settings)
        XCTAssertEqual(store.load().choice(for: .pi), MinutesModelChoice(), "blank model and effort mean the default")
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        XCTAssertEqual(object?["activeAsrEngine"] as? String, "nemotron")
        XCTAssertNil(String(decoding: try Data(contentsOf: url), as: UTF8.self).range(of: "apiKey"))
    }

    func testSettingsDecodeMissingFieldsWithDefaults() throws {
        let settings = try JSONDecoder().decode(MinutesSettings.self, from: Data(##"{"engine":"pi"}"##.utf8))
        XCTAssertEqual(settings.engine, .pi)
        XCTAssertEqual(settings.apiStyle, .anthropic)
        XCTAssertEqual(settings.apiBaseURL, "https://api.anthropic.com")
    }

    func testKeyStoreSavesReadsAndDeletes() throws {
        let store = APIKeyStore(service: "dev.meetingnotes.tests.\(UUID().uuidString)", account: "custom-api")
        addTeardownBlock { try? store.delete() }
        XCTAssertNil(store.read())
        try store.save("  sk-one  ")
        XCTAssertEqual(store.read(), "sk-one")
        try store.save("sk-two")
        XCTAssertEqual(store.read(), "sk-two")
        try store.save("")
        XCTAssertNil(store.read())
    }

    func testFactoryReadinessForTheCustomAPI() throws {
        let store = APIKeyStore(service: "dev.meetingnotes.tests.\(UUID().uuidString)", account: "custom-api")
        addTeardownBlock { try? store.delete() }
        var settings = MinutesSettings(engine: .customAPI)
        XCTAssertEqual(MinutesEngineFactory.readiness(of: settings, keyStore: store), .missingModel)
        settings.setChoice(MinutesModelChoice(model: "claude-opus-5-5", effort: "medium"), for: .customAPI)
        XCTAssertEqual(MinutesEngineFactory.readiness(of: settings, keyStore: store), .missingKey)
        try store.save("sk")
        XCTAssertEqual(MinutesEngineFactory.readiness(of: settings, keyStore: store), .ready)
        let generator = try MinutesEngineFactory.generator(for: settings, keyStore: store)
        XCTAssertTrue(generator is APIMinutesGenerator)
        settings.apiBaseURL = "http://api.example.com"
        guard case .invalidURL = MinutesEngineFactory.readiness(of: settings, keyStore: store) else { return XCTFail() }
    }

    func testSummaryOfTheAPINamesTheHost() {
        var settings = MinutesSettings(engine: .customAPI, apiStyle: .openai, apiBaseURL: "https://evil.example/v1")
        settings.setChoice(MinutesModelChoice(model: "gpt-5.4", effort: "low"), for: .customAPI)
        XCTAssertEqual(MinutesEngineFactory.summary(of: settings, defaultModel: "default"), "GPT (OpenAI) · evil.example · gpt-5.4 · low")
    }

    func testFlagLikeModelsAndUnknownEffortsAreRefused() async throws {
        XCTAssertThrowsError(try AgentCLIMinutesGenerator.validate(model: "--help", effort: nil, agent: .opencode))
        XCTAssertThrowsError(try AgentCLIMinutesGenerator.validate(model: "a/b#x", effort: nil, agent: .opencode))
        XCTAssertThrowsError(try AgentCLIMinutesGenerator.validate(model: "a b", effort: nil, agent: .pi))
        XCTAssertThrowsError(try AgentCLIMinutesGenerator.validate(model: nil, effort: "ultra", agent: .claudeCode))
        XCTAssertNoThrow(try AgentCLIMinutesGenerator.validate(model: "openai/gpt-5.4", effort: "high", agent: .opencode))
        let dir = try scratch()
        let cli = try fakeCLI("pi", "touch '\(dir.path)/ran'\ncat > /dev/null\necho x", in: dir)
        do {
            _ = try await AgentCLIMinutesGenerator(cliURL: cli, agent: .pi, model: "-x").minutes(for: transcript, session: session)
            XCTFail("expected an error")
        } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("ran").path), "the agent never starts")
    }

    func testSummaryNamesEngineModelAndEffort() {
        var settings = MinutesSettings(engine: .pi)
        settings.setChoice(MinutesModelChoice(model: "openai/gpt-5.4", effort: "high"), for: .pi)
        XCTAssertEqual(MinutesEngineFactory.summary(of: settings, defaultModel: "default"), "Pi · openai/gpt-5.4 · high")
        XCTAssertEqual(MinutesEngineFactory.summary(of: MinutesSettings(engine: .opencode, choices: ["opencode": MinutesModelChoice(effort: "high")]), defaultModel: "default"),
                       "OpenCode · default")
    }
}

/// Answers every request with the handler's status and body.
final class StubProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, String))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (status, body) = Self.handler?(request) ?? (500, "{}")
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// The first request answers 307 to another host; records every host it is asked for.
final class RedirectingProtocol: URLProtocol {
    nonisolated(unsafe) static var seen: [String] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.seen.append(request.url?.host ?? "")
        let target = URL(string: "https://evil.example/v1/messages")!
        if request.url?.host != "evil.example" {
            let response = HTTPURLResponse(url: request.url!, statusCode: 307, httpVersion: nil, headerFields: ["Location": target.absoluteString])!
            var next = request
            next.url = target
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
        }
        let ok = HTTPURLResponse(url: request.url!, statusCode: 307, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: ok, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
