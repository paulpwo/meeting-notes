// SpeakerNamesSheet.swift
//
// "Edit names": one field per speaker of the meeting ("Yo", "Persona 1", "Persona 2"...), where the
// owner writes the name they want. Saving changes the names everywhere: the transcript, the
// minutes and the decisions map. An empty field brings back the original label.

import MeetingNotesCore
import SwiftUI

struct SpeakerNamesSheet: View {
    let speakers: [String]
    let current: [String: String]
    let onSave: ([String: String]) -> Void
    @State private var names: [String: String]
    @Environment(\.dismiss) private var dismiss

    init(speakers: [String], names: [String: String], onSave: @escaping ([String: String]) -> Void) {
        self.speakers = speakers
        self.current = names
        self.onSave = onSave
        _names = State(initialValue: Dictionary(uniqueKeysWithValues: speakers.map { ($0, names[$0] ?? "") }))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: tr("Speaker names")).font(Typo.rounded(18))
            Text(verbatim: tr("Write the name of each person. The transcript, the minutes and the decisions map change too. Leave a field empty to keep the original label. Read the minutes once after a change."))
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                    ForEach(speakers, id: \.self) { speaker in
                        GridRow {
                            HStack(spacing: 8) {
                                AvatarView(name: shown(speaker), color: SpeakerPalette.color(for: speaker, in: speakers), size: 22)
                                Text(verbatim: speaker).foregroundStyle(.secondary)
                            }
                            TextField(speaker, text: binding(for: speaker))
                                .textFieldStyle(.roundedBorder)
                                .frame(minWidth: 220)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(maxHeight: 360)
            HStack {
                if let duplicate {
                    Label(trf("Two people cannot both be called %@.", duplicate), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.red)
                }
                Spacer()
                Button(tr("Cancel"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(tr("Save")) {
                    onSave(names)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(duplicate != nil)
            }
        }
        .padding(22)
        .frame(width: 460)
    }

    private var duplicate: String? {
        SpeakerRename.duplicate(speakers: speakers, current: current, names: names)
    }

    private func shown(_ speaker: String) -> String {
        let name = (names[speaker] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? speaker : name
    }

    private func binding(for speaker: String) -> Binding<String> {
        Binding(get: { names[speaker] ?? "" }, set: { names[speaker] = $0 })
    }
}
