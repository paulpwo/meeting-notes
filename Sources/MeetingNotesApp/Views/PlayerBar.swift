// PlayerBar.swift
//
// The player pinned at the bottom of a meeting: play/pause (space bar), back and forward 15 s, a
// scrubber whose track shows who spoke when (thin segments in each speaker's color), elapsed and
// total time, and the speed. While the listening file is being prepared, or when it fails, the bar
// says so instead of crashing or staying silent.

import MeetingNotesCore
import SwiftUI

struct PlayerBar: View {
    @ObservedObject var player: PlayerModel
    let transcript: Transcript?
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            switch player.state {
            case .idle:
                Text(verbatim: tr("The audio will be ready when the recording ends."))
                    .font(.callout).foregroundStyle(.secondary)
            case .preparing:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(verbatim: tr("Preparing the audio..."))
                }
                .font(.callout).foregroundStyle(.secondary)
            case .failed(let message):
                HStack(spacing: 10) {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(.orange)
                    Button(tr("Try again"), action: onRetry).controlSize(.small)
                }
            case .ready:
                controls
            }
        }
        .frame(maxWidth: .infinity, minHeight: 60)
        .padding(.horizontal, 18).padding(.vertical, 8)
        // A floating bar: a raised rounded surface with a soft shadow, inset from the window edges.
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.surfaceRaised))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.hairline))
        .shadow(color: .black.opacity(0.22), radius: 18, y: 6)
        .padding(.horizontal, 20).padding(.bottom, 14).padding(.top, 4)
        .background(WindowEventMonitor.spaceBar(isReady: { player.state == .ready }) { player.togglePlay() })
    }

    private var controls: some View {
        HStack(spacing: 14) {
            HStack(spacing: 6) {
                Button { player.skip(by: -PlayerModel.skipSeconds) } label: {
                    Image(systemName: "gobackward.15").font(.title3)
                }
                .help(tr("Back 15 seconds"))
                .accessibilityLabel(tr("Back 15 seconds"))
                Button { player.togglePlay() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .background(Circle().fill(Theme.accentGradient))
                }
                .help(player.isPlaying ? tr("Pause (space bar)") : tr("Play (space bar)"))
                .accessibilityLabel(player.isPlaying ? tr("Pause (space bar)") : tr("Play (space bar)"))
                Button { player.skip(by: PlayerModel.skipSeconds) } label: {
                    Image(systemName: "goforward.15").font(.title3)
                }
                .help(tr("Forward 15 seconds"))
                .accessibilityLabel(tr("Forward 15 seconds"))
            }
            .buttonStyle(.plain)

            Text(verbatim: clockString(player.currentTime))
                .font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary)
                .frame(width: 58, alignment: .trailing)
            Scrubber(player: player, segments: TranscriptTimeline.speakerSegments(transcript?.turns ?? []),
                     speakers: transcript?.speakers ?? [])
            Text(verbatim: clockString(player.duration))
                .font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary)
                .frame(width: 58, alignment: .leading)

            Menu {
                ForEach(PlayerModel.speeds, id: \.self) { value in
                    Button { player.setSpeed(value) } label: {
                        if value == player.speed { Label(Self.speedLabel(value), systemImage: "checkmark") }
                        else { Text(verbatim: Self.speedLabel(value)) }
                    }
                }
            } label: {
                Text(verbatim: Self.speedLabel(player.speed))
                    .font(.system(.callout, design: .rounded).weight(.semibold))
            }
            .menuStyle(.borderlessButton).fixedSize()
            .help(tr("Playback speed"))
        }
    }

    /// "1×", "1.25×", "1.5×", "2×".
    static func speedLabel(_ value: Double) -> String {
        (value == value.rounded() ? String(Int(value)) : String(value)) + "×"
    }
}

/// The seek bar. Its track is the meeting timeline drawn as speaker-colored segments; the part
/// already played is solid, the rest dimmed.
private struct Scrubber: View {
    @ObservedObject var player: PlayerModel
    let segments: [TranscriptTimeline.SpeakerSegment]
    let speakers: [String]

    private let height: CGFloat = 26

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let total = max(player.duration, 0.001)
            let playedX = width * min(1, player.currentTime / total)
            ZStack(alignment: .leading) {
                Canvas { context, size in
                    let track = CGRect(x: 0, y: (size.height - 10) / 2, width: size.width, height: 10)
                    context.fill(Path(roundedRect: track, cornerRadius: 5), with: .color(.primary.opacity(0.08)))
                    for segment in segments {
                        let x0 = size.width * segment.start / total
                        let x1 = max(x0 + 1.5, size.width * segment.end / total)
                        let rect = CGRect(x: x0, y: track.minY, width: min(x1, size.width) - x0, height: track.height)
                        let color = SpeakerPalette.color(for: segment.speaker, in: speakers)
                        context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(color.opacity(x1 <= playedX ? 1 : 0.38)))
                    }
                }
                Capsule().fill(.white)
                    .frame(width: 4, height: height - 4)
                    .overlay(Capsule().strokeBorder(Color.black.opacity(0.25), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.3), radius: 2)
                    .offset(x: min(max(0, playedX - 2), width - 4))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in player.scrub(to: time(at: value.location.x, width: width, total: total)) }
                .onEnded { value in player.endScrub(at: time(at: value.location.x, width: width, total: total)) })
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel(tr("Position in the meeting"))
        .accessibilityValue(clockString(player.currentTime))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: player.skip(by: PlayerModel.skipSeconds)
            case .decrement: player.skip(by: -PlayerModel.skipSeconds)
            @unknown default: break
            }
        }
    }

    private func time(at x: CGFloat, width: CGFloat, total: Double) -> Double {
        guard width > 0 else { return 0 }
        return Double(min(max(0, x), width) / width) * total
    }
}
