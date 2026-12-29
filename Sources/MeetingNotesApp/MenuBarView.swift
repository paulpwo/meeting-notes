// MenuBarView.swift
//
// The menu bar item's panel: a large round record button on the accent gradient that pulses while
// recording, the elapsed time in big monospaced digits, two lively segmented level meters,
// warnings, the microphone picker (system default first and preselected), the "Record system
// audio" toggle, and a shortcut to the main window. Closing the panel ends a running microphone
// test so the microphone is never left on.

import AppKit
import MeetingNotesCore
import SwiftUI

/// Microphone picker shared by the menu bar item and Settings. "System default" is the nil choice;
/// a saved microphone that is no longer connected stays listed as unavailable.
struct MicrophonePicker: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Picker(selection: $model.selectedMicID) {
            Text(verbatim: defaultLabel).tag(String?.none)
            if model.savedMicUnavailable, let id = model.selectedMicID {
                Text(verbatim: trf("%@ (unavailable)", model.savedMicName ?? id)).tag(Optional(id))
            }
            ForEach(model.devices) { device in
                Text(verbatim: device.pickerLabel).tag(Optional(device.id))
            }
        } label: {
            Text(verbatim: tr("Microphone"))
        }
        .onAppear { model.refreshDevices() }
    }

    private var defaultLabel: String {
        if let device = model.systemDefaultDevice {
            return trf("System default (%@)", device.name)
        }
        return tr("System default")
    }
}

/// A segmented level meter for one channel: lit segments go green, then amber, then red near full
/// scale, and fall smoothly (the model smooths the level; the animation adds the glide).
struct LevelMeter: View {
    let title: String
    let symbol: String
    let dBFS: Float

    private let segments = 22

    var body: some View {
        let lit = Int((meterFraction(dBFS) * Double(segments)).rounded())
        HStack(spacing: 8) {
            Label { Text(verbatim: title).font(.caption) } icon: { Image(systemName: symbol) }
                .frame(width: 112, alignment: .leading)
                .foregroundStyle(.secondary)
            HStack(spacing: 2) {
                ForEach(0..<segments, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(index < lit ? color(index) : Color.primary.opacity(0.10))
                        .frame(height: 12)
                }
            }
            .animation(.easeOut(duration: 0.12), value: lit)
        }
    }

    private func color(_ index: Int) -> Color {
        let position = Double(index) / Double(segments)
        if position > 0.9 { return .red }
        if position > 0.72 { return .orange }
        return Color(red: 0.22, green: 0.72, blue: 0.48)
    }
}

/// The big round record/stop button. While recording a soft ring pulses around it.
struct RecordButton: View {
    let isRecording: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isRecording)) { context in
                let phase = isRecording ? (sin(context.date.timeIntervalSinceReferenceDate * 2.6) + 1) / 2 : 0
                ZStack {
                    Circle()
                        .fill(Theme.accent.opacity(0.28 * (1 - phase)))
                        .scaleEffect(1 + 0.38 * phase)
                    Circle()
                        .fill(Theme.accentGradient)
                        .shadow(color: Theme.accent.opacity(0.45), radius: isRecording ? 12 : 8, y: 3)
                        .padding(8)
                    if isRecording {
                        RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.white).frame(width: 26, height: 26)
                    } else {
                        Circle().fill(.white).frame(width: 28, height: 28)
                    }
                }
                .frame(width: 104, height: 104)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isRecording ? tr("Stop") : tr("Record"))
    }
}

struct MenuBarView: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 12) {
            VStack(spacing: 6) {
                RecordButton(isRecording: model.isRecording) {
                    model.isRecording ? model.stopRecording() : model.startRecording()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.isStopping)
                if model.isRecording {
                    Text(verbatim: clockString(model.elapsed))
                        .font(.system(size: 38, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                    Text(verbatim: tr("Recording"))
                        .font(.caption.weight(.semibold)).foregroundStyle(Theme.accent)
                } else {
                    Text(verbatim: model.isStopping ? tr("Saving...") : tr("Ready to record"))
                        .font(Typo.rounded(16)).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity)

            VStack(spacing: 8) {
                LevelMeter(title: tr("Microphone"), symbol: "mic.fill", dBFS: model.displayedMicDBFS)
                LevelMeter(title: tr("System audio"), symbol: "speaker.wave.2.fill", dBFS: model.levels.systemDBFS)
                if !model.isRecording {
                    HStack {
                        Text(verbatim: tr("The system audio level shows while recording."))
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button(model.isTestingMic ? tr("Stop test") : tr("Test microphone")) { model.toggleMicTest() }
                            .controlSize(.small)
                    }
                }
            }
            .card(padding: 12)

            if let warning = model.visibleWarning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let notice = model.fallbackNotice, model.isRecording {
                Label(notice, systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = model.errorMessage {
                Text(verbatim: error).font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 8) {
                MicrophonePicker(model: model).disabled(model.isRecording)
                if model.savedMicUnavailable {
                    Text(verbatim: tr("The saved microphone is not connected. The system default will be used."))
                        .font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Toggle(isOn: $model.captureSystemAudio) {
                    Text(verbatim: tr("Record system audio"))
                }
                .disabled(model.isRecording)
                Text(verbatim: tr("Turn it off for an in-person meeting."))
                    .font(.caption).foregroundStyle(.secondary)
                Button(tr("Refresh devices")) { model.refreshDevices() }
                    .buttonStyle(.link).font(.caption)
            }

            Divider()
            Button {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
                model.chooseFilesToImport()
            } label: {
                Label(tr("Import audio or video"), systemImage: "square.and.arrow.down").frame(maxWidth: .infinity)
            }
            .disabled(model.currentImport != nil)
            HStack {
                Button {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                } label: {
                    Label(tr("Open Meeting Notes"), systemImage: "rectangle.on.rectangle")
                }
                Spacer()
                Button(tr("Quit")) { NSApp.terminate(nil) }
            }
        }
        .padding(16)
        .frame(width: 360)
        .onAppear { model.refreshDevices() }
        // In case the main window did not open at launch, the guide opens with the panel instead.
        .opensGuideOnFirstLaunch()
        // A MenuBarExtra panel never reports onDisappear; closing the panel resigns its window's key
        // status, which ends a running microphone test so the microphone is not left on.
        .background(PanelKeyObserver(
            onOpen: { model.refreshDevices() },
            onClose: { model.stopMicPreview() }))
    }
}

/// Calls `onOpen` / `onClose` when the window hosting this view becomes or stops being key.
struct PanelKeyObserver: NSViewRepresentable {
    let onOpen: () -> Void
    let onClose: () -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { context.coordinator.attach(to: view.window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onOpen = onOpen
        context.coordinator.onClose = onClose
        if context.coordinator.window == nil {
            DispatchQueue.main.async { context.coordinator.attach(to: nsView.window) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onOpen: onOpen, onClose: onClose) }

    final class Coordinator {
        var onOpen: () -> Void
        var onClose: () -> Void
        weak var window: NSWindow?
        private var tokens: [NSObjectProtocol] = []

        init(onOpen: @escaping () -> Void, onClose: @escaping () -> Void) {
            self.onOpen = onOpen
            self.onClose = onClose
        }

        func attach(to window: NSWindow?) {
            guard let window, self.window == nil else { return }
            self.window = window
            let center = NotificationCenter.default
            tokens.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                self?.onOpen()
            })
            tokens.append(center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                self?.onClose()
            })
        }

        deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
    }
}
