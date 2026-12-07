// VoicePrint.swift
//
// The owner's voice print: why it exists and how it is used.
//
// The owner records with plain microphone input (macOS voice processing is off because it records
// silence on macOS 27), so the microphone also hears TVs, colleagues and anybody else in the room.
// A voice print lets the pipeline keep only the owner's voice under the owner's label: the
// microphone channel is diarized with `SpeakerDiarizer.shared`, and the speakers whose embedding is
// close to this print are the owner; the rest are labelled as room voices.
//
// Everything here compares embeddings produced by the SAME diarizer model. A print is meaningless
// against embeddings from another model, which is why enrolment uses `SpeakerDiarizer.shared` too.
// The calibration of the default threshold is documented in docs/voiceprint.md.

import Foundation

/// The owner's voice print: one L2-normalized speaker embedding plus the bookkeeping the settings
/// screen shows (when, how much speech) and the similarity threshold used to match it.
public struct VoicePrint: Codable, Sendable, Equatable {
    /// Cosine similarity at or above which a speaker counts as the owner. Calibrated by experiment,
    /// see docs/voiceprint.md.
    public static let defaultThreshold: Float = 0.6

    public var embedding: [Float]
    public var createdAt: Date
    /// Seconds of the owner's speech the embedding was computed from.
    public var seconds: Double
    public var threshold: Float

    public init(embedding: [Float], createdAt: Date, seconds: Double, threshold: Float) {
        self.embedding = embedding
        self.createdAt = createdAt
        self.seconds = seconds
        self.threshold = threshold
    }
}

// MARK: - Embedding math

/// Small vector helpers shared by enrolment and matching.
public enum VoiceEmbedding {
    /// Mean of the segments' embeddings weighted by segment duration, L2-normalized. Segments with
    /// no embedding, a different dimension than the first one, or no duration are ignored.
    /// Returns nil when nothing usable remains or the mean is the zero vector.
    public static func weightedMean(of segments: [SpeakerSegment]) -> [Float]? {
        guard let dimension = segments.first(where: { !$0.embedding.isEmpty })?.embedding.count else { return nil }
        var sum = [Double](repeating: 0, count: dimension)
        var totalWeight = 0.0
        for segment in segments where segment.embedding.count == dimension {
            let weight = max(segment.end - segment.start, 0)
            guard weight > 0 else { continue }
            for index in 0..<dimension { sum[index] += Double(segment.embedding[index]) * weight }
            totalWeight += weight
        }
        guard totalWeight > 0 else { return nil }
        return normalized(sum.map { Float($0 / totalWeight) })
    }

    /// The vector scaled to unit length; nil for an empty or all-zero vector.
    public static func normalized(_ vector: [Float]) -> [Float]? {
        var squares = 0.0
        for value in vector { squares += Double(value) * Double(value) }
        let norm = squares.squareRoot()
        guard norm > 0, norm.isFinite else { return nil }
        return vector.map { Float(Double($0) / norm) }
    }

    /// Cosine similarity in [-1, 1]; 0 when the vectors differ in length or either is all zeros.
    public static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot = 0.0, na = 0.0, nb = 0.0
        for index in 0..<a.count {
            dot += Double(a[index]) * Double(b[index])
            na += Double(a[index]) * Double(a[index])
            nb += Double(b[index]) * Double(b[index])
        }
        guard na > 0, nb > 0 else { return 0 }
        return Float(dot / (na.squareRoot() * nb.squareRoot()))
    }
}

// MARK: - Store

/// Keeps the voice print as a JSON file. Only that file is ever touched: `clear()` never removes
/// the folder or any other file next to it.
public final class VoicePrintStore: @unchecked Sendable {
    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MeetingNotes/voiceprint.json")
    }

    private let url: URL

    public init(url: URL = VoicePrintStore.defaultURL) {
        self.url = url
    }

    /// The saved print, or nil when there is none or the file cannot be read as a print.
    public func load() -> VoicePrint? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(VoicePrint.self, from: data)
    }

    /// Writes the print atomically, creating the folders on the way.
    public func save(_ print: VoicePrint) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(print).write(to: url, options: .atomic)
        } catch {
            throw MeetingNotesError.processingFailed("could not save the voice print: \(error.localizedDescription)")
        }
    }

    /// Removes the voice print file (and nothing else). Succeeds when there is none.
    public func clear() throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            throw MeetingNotesError.processingFailed("could not remove the voice print: \(error.localizedDescription)")
        }
    }
}

// MARK: - Enrolment

/// Builds a voice print from a recording of the owner speaking alone.
public final class VoicePrintEnroller: @unchecked Sendable {
    /// Minimum seconds of the dominant speaker for a usable print.
    public static let minimumSpeechSeconds = 10.0
    /// A second speaker holding more than this share of the speech means the recording is not the owner alone.
    public static let maximumOtherSpeakerShare = 0.25

    private let diarize: @Sendable ([Float]) async throws -> [SpeakerSegment]

    /// Production enroller: diarizes with `SpeakerDiarizer.shared`, the same model the pipeline uses.
    public init() {
        self.diarize = { samples in try await SpeakerDiarizer.shared.segments(samples: samples) }
    }

    /// Enroller with an injected diarizer, for tests.
    public init(diarize: @escaping @Sendable ([Float]) async throws -> [SpeakerSegment]) {
        self.diarize = diarize
    }

    public func enroll(audioURL: URL) async throws -> VoicePrint {
        let samples = try AudioIO.load16kMono(audioURL)
        let segments = try await diarize(samples)
        return try Self.makePrint(from: segments)
    }

    /// The enrolment rule on diarized segments: dominant speaker (most seconds), at least
    /// `minimumSpeechSeconds` of them, nobody else above `maximumOtherSpeakerShare` of the speech;
    /// embedding is the duration-weighted mean of the dominant speaker's embeddings, normalized.
    public static func makePrint(from segments: [SpeakerSegment], now: Date = Date()) throws -> VoicePrint {
        var seconds: [String: Double] = [:]
        for segment in segments { seconds[segment.speakerID, default: 0] += max(segment.end - segment.start, 0) }
        let total = seconds.values.reduce(0, +)
        guard let dominant = seconds.max(by: { $0.value < $1.value }) else {
            throw MeetingNotesError.processingFailed("no speech was found in the enrolment recording")
        }
        guard dominant.value >= minimumSpeechSeconds else {
            throw MeetingNotesError.processingFailed(
                "the enrolment recording holds only \(Int(dominant.value)) s of speech; at least \(Int(minimumSpeechSeconds)) s are needed")
        }
        let others = seconds.filter { $0.key != dominant.key }
        if let second = others.max(by: { $0.value < $1.value }), second.value / total > maximumOtherSpeakerShare {
            throw MeetingNotesError.processingFailed(
                "a second voice holds \(Int(second.value / total * 100)) % of the enrolment recording; record yourself alone")
        }
        let own = segments.filter { $0.speakerID == dominant.key }
        guard let embedding = VoiceEmbedding.weightedMean(of: own) else {
            throw MeetingNotesError.processingFailed("the diarizer returned no voice embedding for the enrolment recording")
        }
        return VoicePrint(embedding: embedding, createdAt: now, seconds: dominant.value, threshold: VoicePrint.defaultThreshold)
    }
}

// MARK: - Matching

/// Decides which diarized speakers of the microphone channel are the owner: the ones whose
/// duration-weighted mean embedding is at or above the print's threshold. Several IDs may pass
/// (the diarizer sometimes splits one voice in two); all of them are the owner.
public struct OwnerVoiceMatcher: OwnerVoiceMatching {
    private let voicePrint: VoicePrint

    public init(print: VoicePrint) {
        self.voicePrint = print
    }

    /// Cosine similarity of every speaker ID with the print, for diagnostics and calibration.
    public func similarities(in segments: [SpeakerSegment]) -> [String: Float] {
        var bySpeaker: [String: [SpeakerSegment]] = [:]
        for segment in segments { bySpeaker[segment.speakerID, default: []].append(segment) }
        var result: [String: Float] = [:]
        for (speaker, own) in bySpeaker {
            guard let mean = VoiceEmbedding.weightedMean(of: own) else { continue }
            result[speaker] = VoiceEmbedding.cosineSimilarity(mean, voicePrint.embedding)
        }
        return result
    }

    public func ownerSpeakerIDs(in segments: [SpeakerSegment]) -> Set<String> {
        Set(similarities(in: segments).filter { $0.value >= voicePrint.threshold }.keys)
    }
}
