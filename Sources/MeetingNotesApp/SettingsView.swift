// SettingsView.swift
//
// Settings window, grouped: app language (Spanish by default; a change asks for a restart so the
// system menus follow), the owner's name (used as the speaker label for the owner), the
// microphone, and the voice print (record, status, remove). The voice print is recorded from the
// selected microphone only and never touches the meetings store.

import MeetingNotesCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @State private var confirmRemove = false
    @AppStorage(ReadingStyle.fontKey) private var readingFont = ReadingStyle.defaultFont
    @AppStorage(ReadingStyle.sizeKey) private var readingSize = ReadingStyle.defaultSize
    private let families = ReadingStyle.installedFamilies

    /// Spanish on purpose: the owner reads it aloud, and the voice print is made from Spanish speech.
    private let passage = tr("voice print passage")

    var body: some View {
        // Same ink background as the main window instead of the system grey form.
        Form {
            Section {
                Picker(tr("App language"), selection: $model.appLanguage) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(verbatim: language.displayName).tag(language)
                    }
                }
                if model.languageNeedsRestart {
                    HStack {
                        Label(tr("Restart the app so the menus change language too."), systemImage: "arrow.clockwise.circle")
                            .font(.caption).foregroundStyle(.orange)
                        Spacer()
                        Button(tr("Restart now")) { model.restartApp() }.controlSize(.small)
                    }
                }
            } header: {
                Label(tr("Language"), systemImage: "globe")
            }
            appearance
            TranscriptionModelsSection()
            MinutesEngineSection()
            UpdatesSection()
            Section {
                TextField(tr("Your name in transcripts"), text: $model.ownerName)
                Text(verbatim: tr("Used as the label for your voice. Changing it affects meetings processed from now on."))
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Label(tr("General"), systemImage: "person.crop.circle")
            }
            Section {
                MicrophonePicker(model: model)
                Button(tr("Refresh devices")) { model.refreshDevices() }
            } header: {
                Label(tr("Microphone"), systemImage: "mic")
            }
            Section {
                voicePrintStatus
                switch model.voicePrintTask {
                case .idle, .failed:
                    Text(verbatim: tr("Read this paragraph aloud at a normal pace when you press the button:"))
                        .font(.caption).foregroundStyle(.secondary)
                    Text(verbatim: passage).padding(8)
                        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                    HStack {
                        Button(model.voicePrint == nil ? tr("Record voice print") : tr("Record voice print again")) {
                            model.recordVoicePrint()
                        }
                        .disabled(model.isRecording || model.isStopping)
                        if model.voicePrint != nil {
                            Button(tr("Remove voice print"), role: .destructive) { confirmRemove = true }
                        }
                    }
                    if model.isRecording {
                        Text(verbatim: tr("Stop the current recording before recording a voice print."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if case .failed(let message) = model.voicePrintTask {
                        Text(verbatim: message).font(.caption).foregroundStyle(.red)
                    }
                case .recording:
                    HStack {
                        Image(systemName: "record.circle.fill").foregroundStyle(.red)
                        Text(verbatim: trf("Recording... %d s left. Keep reading.", model.voicePrintRemaining))
                        Spacer()
                        Button(tr("Cancel")) { model.cancelVoicePrint() }
                    }
                    Text(verbatim: passage).padding(8)
                        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                case .enrolling:
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(verbatim: tr("Creating the voice print..."))
                    }
                }
                Text(verbatim: tr("With a voice print, only your voice is labelled with your name; other people near the microphone are labelled separately. Without one, everything the microphone hears is labelled as you."))
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Label(tr("Voice print"), systemImage: "waveform.badge.person.crop")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(Theme.canvas)
        .frame(width: 540, height: 720)
        .confirmationDialog(tr("Remove the voice print?"), isPresented: $confirmRemove) {
            Button(tr("Remove voice print"), role: .destructive) { model.removeVoicePrint() }
            Button(tr("Cancel"), role: .cancel) {}
        } message: {
            Text(verbatim: tr("Only the voice print file is removed. Your meetings and recordings are not touched."))
        }
    }

    /// Settings > Appearance: the reading font (four styles, then every installed family) and the
    /// text size, with a live preview of a transcript line.
    private var appearance: some View {
        Section {
            Picker(tr("Font"), selection: $readingFont) {
                Text(verbatim: tr("System")).tag("system")
                Text(verbatim: tr("Rounded")).tag("rounded")
                Text(verbatim: tr("Serif")).tag("serif")
                Text(verbatim: tr("Monospaced")).tag("mono")
                Divider()
                ForEach(families, id: \.self) { family in
                    Text(verbatim: family).tag("family:" + family)
                }
            }
            HStack(spacing: 10) {
                Text(verbatim: tr("Text size"))
                Image(systemName: "textformat.size.smaller").foregroundStyle(.secondary)
                Slider(value: $readingSize, in: ReadingStyle.sizeRange, step: 1)
                Image(systemName: "textformat.size.larger").foregroundStyle(.secondary)
                Text(verbatim: "\(Int(readingSize)) pt").monospacedDigit().frame(width: 44, alignment: .trailing)
            }
            let style = ReadingStyle(font: readingFont, size: readingSize)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: tr("Meetings")).font(style.font(1.2, .bold))
                Text(verbatim: tr("This is how the transcript and the minutes will look."))
                    .font(style.font())
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.field, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            Button(tr("Restore defaults")) {
                readingFont = ReadingStyle.defaultFont
                readingSize = ReadingStyle.defaultSize
            }
            .disabled(readingFont == ReadingStyle.defaultFont && readingSize == ReadingStyle.defaultSize)
        } header: {
            Label(tr("Appearance"), systemImage: "textformat")
        }
    }

    @ViewBuilder private var voicePrintStatus: some View {
        if let print = model.voicePrint {
            Label(trf("Enrolled on %@ (%d s of speech)",
                      print.createdAt.formatted(date: .abbreviated, time: .shortened), Int(print.seconds.rounded())),
                  systemImage: "checkmark.seal.fill").foregroundStyle(.green)
        } else {
            Label(tr("No voice print"), systemImage: "waveform.slash").foregroundStyle(.secondary)
        }
    }
}
