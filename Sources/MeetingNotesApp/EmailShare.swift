// EmailShare.swift
//
// Shares the minutes or the decisions map by email through the Mac's mail app (the system
// compose-email sharing service): the text goes in the body and the files as attachments
// (minutes.md, and a PNG picture of the map). Nothing is sent until the owner presses Send there.

import AppKit
import MeetingNotesCore
import SwiftUI

@MainActor
enum EmailShare {
    /// Opens a new email. Returns an error message when the mail app cannot compose one.
    static func compose(kind: MinutesEmail.Kind, session: MeetingSession, minutes: String?, insights: MeetingInsights?,
                        people: [String], store: SessionStore) -> String? {
        guard let service = NSSharingService(named: .composeEmail) else {
            return tr("This Mac has no mail app that can create an email.")
        }
        let spanish = AppLanguage.current == .es
        var body: [String] = []
        var attachments: [URL] = []
        if kind != .map, let minutes {
            body.append(MinutesEmail.minutesBody(minutes))
            let file = store.folder(for: session).appendingPathComponent(SessionFiles.minutes)
            if FileManager.default.fileExists(atPath: file.path) { attachments.append(file) }
        }
        if kind != .minutes, let insights {
            if kind == .both { body.append("") }
            body.append(MinutesEmail.mapOutline(insights, spanish: spanish))
            if let image = renderMap(insights: insights, people: people, name: session.id) { attachments.append(image) }
        }
        guard !body.isEmpty else { return tr("There is nothing to share yet.") }
        service.subject = MinutesEmail.subject(kind: kind, title: session.displayTitle, date: session.startedAt, spanish: spanish)
        let items: [Any] = [body.joined(separator: "\n")] + attachments
        guard service.canPerform(withItems: items) else {
            return tr("The mail app cannot create an email. Set up an account in Mail and try again.")
        }
        service.perform(withItems: items)
        return nil
    }

    /// A PNG of the whole map on a light background, in the caches folder (never the meetings store).
    private static func renderMap(insights: MeetingInsights, people: [String], name: String) -> URL? {
        guard let png = mapPNG(insights: insights, people: people) else { return nil }
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MeetingNotes/Share", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Mail reads the picture when the email is composed; pictures from earlier shares go after a day.
        let old = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in old {
            let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if date < Date().addingTimeInterval(-86_400) { try? FileManager.default.removeItem(at: file) }
        }
        let url = folder.appendingPathComponent("\(name)-\(tr("decisions-map")).png")
        do { try png.write(to: url, options: .atomic) } catch { return nil }
        return url
    }

    /// The whole map drawn at 2x on white, as PNG data.
    static func mapPNG(insights: MeetingInsights, people: [String]) -> Data? {
        let view = DecisionGraphView(insights: insights, people: people, onSeek: { _ in })
            .snapshotContent
            .padding(28)
            .background(Color.white)
            .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        var image: NSImage?
        // Theme colors are dynamic AppKit colors: resolve them in the light appearance.
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance { image = renderer.nsImage }
        guard let image, let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }
}
