// PlayerModel.swift
//
// The audio player of one meeting: an AVPlayer over the mixed listening file (PlaybackAudio), a
// ~10 Hz clock, speed, seeking and scrubbing. The transcript follows it through "cursor", a tiny
// separate object that only publishes when the active turn or word changes, so the long transcript
// does not redraw ten times a second.

import AVFoundation
import Foundation
import MeetingNotesCore

/// The turn and word being played; changes only when one of them changes.
@MainActor
final class PlaybackCursor: ObservableObject {
    @Published private(set) var turn: Int?
    @Published private(set) var word: Int?

    func update(turn: Int?, word: Int?) {
        if self.turn != turn { self.turn = turn }
        if self.word != word { self.word = word }
    }
}

@MainActor
final class PlayerModel: ObservableObject {
    enum AudioState: Equatable {
        /// Nothing to play yet (the meeting is still being recorded).
        case idle
        case preparing
        case ready
        case failed(String)
    }

    static let skipSeconds = 15.0
    static let speeds: [Double] = [1, 1.25, 1.5, 2]

    @Published private(set) var state: AudioState = .idle
    @Published private(set) var isPlaying = false
    @Published private(set) var currentTime = 0.0
    @Published private(set) var duration = 0.0
    @Published private(set) var speed = 1.0
    let cursor = PlaybackCursor()

    private var player: AVPlayer?
    private var loadedURL: URL?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var turns: [TranscriptTurn] = []
    private var isScrubbing = false
    private var loadGeneration = 0

    /// Tells the player which transcript the cursor follows.
    func setTranscript(_ transcript: Transcript?) {
        turns = transcript?.turns ?? []
        updateCursor()
    }

    /// Prepares the listening file (building it when needed) and loads it. Never throws: a failure
    /// becomes the "failed" state with a message the owner can read, and Retry calls this again.
    func load(session: MeetingSession, store: SessionStore) async {
        guard session.status != .recording else { state = .idle; return }
        loadGeneration += 1
        let generation = loadGeneration
        if player == nil { state = .preparing }
        do {
            let url = try await PlaybackAudio.ensure(for: session, store: store)
            guard generation == loadGeneration else { return }
            if url == loadedURL, player != nil { state = .ready; return }
            let item = AVPlayerItem(url: url)
            let length = try await item.asset.load(.duration).seconds
            guard generation == loadGeneration else { return }
            install(item: item, url: url, length: length.isFinite && length > 0 ? length : session.duration)
            state = .ready
        } catch {
            guard generation == loadGeneration else { return }
            // A failed reload must not leave the previous player alive behind the error message.
            stop()
            if let known = error as? MeetingNotesError, case .notImplemented = known {
                state = .failed(tr("The listening audio is not available yet."))
            } else {
                state = .failed(trf("Could not prepare the audio: %@", error.localizedDescription))
            }
        }
    }

    private func install(item: AVPlayerItem, url: URL, length: Double) {
        stop()
        isScrubbing = false
        let newPlayer = AVPlayer(playerItem: item)
        newPlayer.defaultRate = Float(speed)
        player = newPlayer
        loadedURL = url
        duration = length
        currentTime = 0
        isPlaying = false
        timeObserver = newPlayer.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finished() }
        }
    }

    /// Releases the observers when the model itself goes away, so nothing outlives it.
    isolated deinit { stop() }

    /// Pauses and releases the player (the meeting view went away). A load still in flight is
    /// invalidated so it cannot install a player afterwards, and a drag that never ended is forgotten.
    func stop() {
        loadGeneration += 1
        isScrubbing = false
        if state == .preparing || state == .ready { state = .idle }
        player?.pause()
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        timeObserver = nil
        endObserver = nil
        player = nil
        loadedURL = nil
        isPlaying = false
    }

    private func tick(_ seconds: Double) {
        guard !isScrubbing, seconds.isFinite else { return }
        currentTime = seconds
        updateCursor()
    }

    private func finished() {
        isPlaying = false
    }

    private func updateCursor() {
        let turn = TranscriptTimeline.activeTurn(in: turns, at: currentTime)
        let word = turn.flatMap { TranscriptTimeline.activeWord(in: turns[$0], at: currentTime) }
        cursor.update(turn: turn, word: word)
    }

    // MARK: Controls

    func togglePlay() {
        guard let player, state == .ready else { return }
        isScrubbing = false   // a drag whose end never arrived must not freeze the clock
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            if duration > 0, currentTime >= duration - 0.2 { seek(to: 0) }
            player.defaultRate = Float(speed)
            player.rate = Float(speed)
            isPlaying = true
        }
    }

    func skip(by seconds: Double) { seek(to: currentTime + seconds) }

    /// Jumps to a time (clicking a turn, a word or a node of the decisions map).
    func seek(to seconds: Double) {
        guard let player, state == .ready else { return }
        // A click or skip ends any drag whose end never arrived, so the clock moves again.
        isScrubbing = false
        let target = min(max(0, seconds), duration > 0 ? duration : seconds)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = target
        updateCursor()
    }

    /// While the owner drags the scrubber: follows the finger without waiting for the audio.
    func scrub(to seconds: Double) {
        guard let player, state == .ready else { return }
        isScrubbing = true
        let target = min(max(0, seconds), duration)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .positiveInfinity, toleranceAfter: .positiveInfinity)
        currentTime = target
        updateCursor()
    }

    func endScrub(at seconds: Double) {
        isScrubbing = false
        seek(to: seconds)
    }

    func setSpeed(_ value: Double) {
        speed = value
        player?.defaultRate = Float(value)
        if isPlaying { player?.rate = Float(value) }
    }
}
