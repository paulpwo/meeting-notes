// MenuBarView.swift
//
// The menu bar item's window: Record/Stop, the microphone picker (system default first and
// preselected), the "Record system audio" toggle, two level meters, elapsed time, warnings, and a
// shortcut to the main window.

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

/// A horizontal level bar for one channel.
struct LevelMeter: View {
    let title: String
    let dBFS: Float

    var body: some View {
        HStack(spacing: 8) {
            Text(verbatim: title).font(.caption).frame(width: 70, alignment: .leading)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.2))
                    Capsule().fill(dBFS > -3 ? Color.red : Color.green)
                        .frame(width: max(2, proxy.size.width * meterFraction(dBFS)))
                }
            }
            .frame(height: 6)
        }
    }
}

struct MenuBarView: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                model.isRecording ? model.stopRecording() : model.startRecording()
            } label: {
                Label(model.isRecording ? tr("Stop") : tr("Record"),
                      systemImage: model.isRecording ? "stop.circle.fill" : "record.circle")
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(model.isStopping)

            if model.isRecording {
                Text(verbatim: trf("Recording %@", clockString(model.elapsed)))
                    .font(.system(.body, design: .monospaced))
            }
            LevelMeter(title: tr("Microphone"), dBFS: model.levels.micDBFS)
            LevelMeter(title: tr("System audio"), dBFS: model.levels.systemDBFS)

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

            Divider()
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
                .buttonStyle(.link)

            Divider()
            HStack {
                Button(tr("Open Meeting Notes")) {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Spacer()
                Button(tr("Quit")) { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 320)
        .onAppear { model.refreshDevices() }
    }
}
