import XCTest
@testable import MeetingNotesCore

/// Token-to-word merge and the model/engine preference rules. No model is loaded: fake model folders in a
/// temporary directory stand in for the downloads, and the real cache is never touched.
final class AsrModelCatalogTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("asr-catalog-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func catalog() -> AsrModelCatalog {
        AsrModelCatalog(modelsDirectory: root.appendingPathComponent("Models"), settingsURL: root.appendingPathComponent("settings.json"))
    }

    private func touch(_ url: URL, _ text: String = "x") throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func fakeModel(_ c: AsrModelCatalog, _ engine: AsrEngine) throws {
        switch engine {
        case .nemotron:
            let dir = c.nemotronVariantDirectory()
            for m in ["preprocessor", "encoder_v2", "decoder_joint"] { try touch(dir.appendingPathComponent("\(m).mlmodelc/coremldata.bin")) }
            try touch(dir.appendingPathComponent("metadata.json"))
            try touch(dir.appendingPathComponent("tokenizer.json"))
        case .parakeet:
            let dir = c.folder(for: .parakeet)
            for m in ["Preprocessor", "Encoder", "Decoder", "JointDecisionv3"] { try touch(dir.appendingPathComponent("\(m).mlmodelc/coremldata.bin")) }
            try touch(dir.appendingPathComponent("parakeet_v3_vocab.json"))
        }
    }

    // MARK: token to word merge

    func testSubwordTokensJoinIntoWordsWithTimes() {
        let tokens = [AsrToken(text: "\u{2581}Ho", start: 0.5, end: 0.7), AsrToken(text: "la", start: 0.7, end: 0.9),
                      AsrToken(text: ",", start: 0.9, end: 0.95), AsrToken(text: " mundo", start: 1.2, end: 1.6),
                      AsrToken(text: ".", start: 1.6, end: 1.7)]
        XCTAssertEqual(AsrWordMerge.words(from: tokens), [TimedWord(word: "Hola,", start: 0.5, end: 0.95),
                                                         TimedWord(word: "mundo.", start: 1.2, end: 1.7)])
    }

    func testLeadingPadShiftsTimesBackAndDropsWordsInsideThePad() {
        let tokens = [AsrToken(text: "\u{2581}eh", start: 0.1, end: 0.3),           // entirely inside the 0.5 s pad
                      AsrToken(text: "\u{2581}Hola", start: 0.4, end: 0.9),          // straddles the pad end
                      AsrToken(text: "\u{2581}amigos", start: 1.0, end: 1.5)]
        XCTAssertEqual(AsrWordMerge.words(from: tokens, shift: 0.5), [TimedWord(word: "Hola", start: 0, end: 0.4),
                                                                      TimedWord(word: "amigos", start: 0.5, end: 1.0)])
    }

    func testUnknownTokensAreNotWords() {
        let tokens = [AsrToken(text: "\u{2581}un", start: 0, end: 0.2), AsrToken(text: "\u{2581}10", start: 0.3, end: 0.5),
                      AsrToken(text: "<unk>", start: 0.5, end: 0.6), AsrToken(text: "\u{2581}<unk>", start: 0.7, end: 0.8),
                      AsrToken(text: "\u{2581}más", start: 0.9, end: 1.1)]
        XCTAssertEqual(AsrWordMerge.words(from: tokens).map(\.word), ["un", "10", "más"])
    }

    func testFirstTokenWithoutMarkerStartsAWord() {
        let tokens = [AsrToken(text: "Hoy", start: 0, end: 0.3), AsrToken(text: "\u{2581}no", start: 0.4, end: 0.6)]
        XCTAssertEqual(AsrWordMerge.words(from: tokens).map(\.word), ["Hoy", "no"])
        XCTAssertTrue(AsrWordMerge.words(from: []).isEmpty)
    }

    func testOldTranscriptsWithoutEngineStillDecode() throws {
        let json = #"{"speakers":["Yo"],"turns":[]}"#.data(using: .utf8)!
        XCTAssertNil(try JSONDecoder().decode(Transcript.self, from: json).asrEngine)
        let withEngine = Transcript(speakers: [], turns: [], asrEngine: "nemotron")
        let back = try JSONDecoder().decode(Transcript.self, from: JSONEncoder().encode(withEngine))
        XCTAssertEqual(back.asrEngine, "nemotron")
    }

    // MARK: downloaded state and the active engine

    func testNothingDownloadedMeansNoActiveEngineAndAClearError() throws {
        let c = catalog()
        XCTAssertFalse(c.isDownloaded(.nemotron))
        XCTAssertNil(c.activeEngine())
        XCTAssertThrowsError(try c.plan()) { error in
            guard case MeetingNotesError.noModelDownloaded(let message)? = error as? MeetingNotesError else { return XCTFail("\(error)") }
            XCTAssertTrue(message.contains("Settings"))
        }
        XCTAssertThrowsError(try c.setActive(.parakeet))
    }

    func testIncompleteDownloadIsNotDownloaded() throws {
        let c = catalog()
        try fakeModel(c, .nemotron)
        XCTAssertTrue(c.isDownloaded(.nemotron))
        try touch(c.nemotronVariantDirectory().appendingPathComponent("encoder_v2.mlmodelc/weights/weight.bin.partial"))
        XCTAssertFalse(c.isDownloaded(.nemotron))
    }

    func testDefaultActiveIsNemotronThenTheOnlyDownloadedOne() throws {
        let c = catalog()
        try fakeModel(c, .parakeet)
        XCTAssertEqual(c.activeEngine(), .parakeet)
        try fakeModel(c, .nemotron)
        XCTAssertEqual(c.activeEngine(), .nemotron)
        try c.setActive(.parakeet)
        XCTAssertEqual(catalog().activeEngine(), .parakeet, "the choice is stored in settings.json")
        XCTAssertEqual(c.status().filter(\.isActive).map(\.engine), [.parakeet])
        XCTAssertGreaterThan(c.status().first { $0.engine == .nemotron }!.sizeOnDisk, 0)
    }

    func testDeletingTheActiveEngineSwitchesToTheOtherOrNone() throws {
        let c = catalog()
        try fakeModel(c, .nemotron)
        try fakeModel(c, .parakeet)
        try c.setActive(.nemotron)
        try c.delete(.nemotron)
        XCTAssertFalse(FileManager.default.fileExists(atPath: c.folder(for: .nemotron).path))
        XCTAssertEqual(c.activeEngine(), .parakeet)
        try c.delete(.parakeet)
        XCTAssertNil(c.activeEngine())
    }

    func testDeleteLeavesOtherFoldersAlone() throws {
        let c = catalog()
        try fakeModel(c, .nemotron)
        let neighbour = c.modelsDirectory.appendingPathComponent("speaker-diarization/model.bin")
        try touch(neighbour)
        try c.delete(.nemotron)
        XCTAssertTrue(FileManager.default.fileExists(atPath: neighbour.path))
    }

    func testDeleteIsRefusedWhileAJobUsesTheEngine() throws {
        let c = catalog()
        try fakeModel(c, .nemotron)
        let end = c.beginUse([.nemotron])
        XCTAssertThrowsError(try c.delete(.nemotron)) { error in
            guard case MeetingNotesError.modelInUse? = error as? MeetingNotesError else { return XCTFail("\(error)") }
        }
        XCTAssertTrue(c.isDownloaded(.nemotron))
        end()
        XCTAssertNoThrow(try c.delete(.nemotron))
    }

    // MARK: engine choice for a job

    func testPlanUsesActiveWithFallbackOnlyWhenTheOtherIsDownloaded() throws {
        let c = catalog()
        try fakeModel(c, .nemotron)
        XCTAssertEqual(try c.plan(), AsrEnginePlan(primary: .nemotron, fallback: nil))
        try fakeModel(c, .parakeet)
        XCTAssertEqual(try c.plan(), AsrEnginePlan(primary: .nemotron, fallback: .parakeet))
        try c.setActive(.parakeet)
        XCTAssertEqual(try c.plan(), AsrEnginePlan(primary: .parakeet, fallback: .nemotron))
    }

    func testOverrideBeatsActiveForOneRunButMustBeDownloaded() throws {
        let c = catalog()
        try fakeModel(c, .nemotron)
        XCTAssertThrowsError(try c.plan(override: .parakeet))
        try fakeModel(c, .parakeet)
        XCTAssertEqual(try c.plan(override: .parakeet).primary, .parakeet)
        XCTAssertEqual(c.activeEngine(), .nemotron, "an override never changes the stored choice")
    }

    func testSettingsFileKeepsOtherKeys() throws {
        let c = catalog()
        try touch(c.settingsURL, #"{"theme":"dark"}"#)
        try fakeModel(c, .parakeet)
        try c.setActive(.parakeet)
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: c.settingsURL)) as? [String: Any]
        XCTAssertEqual(object?["theme"] as? String, "dark")
        XCTAssertEqual(object?["activeAsrEngine"] as? String, "parakeet")
    }
}
