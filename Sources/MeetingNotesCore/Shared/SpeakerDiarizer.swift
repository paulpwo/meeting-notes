// SpeakerDiarizer.swift
//
// Offline diarization (FluidAudio: pyannote segmentation + embeddings + VBx clustering) shared by
// the pipeline and the voice print. Both must use this type: the owner's voice print is compared
// with the embeddings it produces, so enrolment and matching have to come from the same model and
// configuration.

import FluidAudio
import Foundation

public actor SpeakerDiarizer {
    /// One loaded model set for the whole process; loading takes seconds, so it is reused.
    public static let shared = SpeakerDiarizer()

    private var manager: OfflineDiarizerManager?

    public init() {}

    /// Speaker segments of 16 kHz mono audio, each with the embedding the diarizer computed.
    /// Speaker IDs are only meaningful within one call.
    public func segments(samples: [Float]) async throws -> [SpeakerSegment] {
        guard !samples.isEmpty else { return [] }
        let manager = try await loaded()
        let result = try await manager.process(audio: samples)
        return result.segments.map {
            SpeakerSegment(speakerID: $0.speakerId, start: Double($0.startTimeSeconds),
                           end: Double($0.endTimeSeconds), embedding: $0.embedding)
        }
    }

    /// Downloads (first run only) and loads the models.
    private func loaded() async throws -> OfflineDiarizerManager {
        if let manager { return manager }
        let created = OfflineDiarizerManager(config: .default)
        try await created.prepareModels()
        manager = created
        return created
    }
}
