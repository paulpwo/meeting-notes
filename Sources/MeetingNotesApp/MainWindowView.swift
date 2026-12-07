// MainWindowView.swift
//
// The main window: a sidebar with the meetings grouped by day (Today, Yesterday, then dates), each
// row with title, time, duration and a colored status pill, and the detail pane of the selected
// meeting (SessionDetailView). There is deliberately no delete action anywhere: recordings are the
// owner's information (S6).

import MeetingNotesCore
import SwiftUI

/// Groups sessions by calendar day and names the days ("Hoy", "Ayer", "lunes 7 de diciembre").
enum DayGrouping {
    struct Group: Identifiable {
        let day: Date
        let sessions: [MeetingSession]
        var id: Date { day }
    }

    /// Sessions grouped by day, newest day first and newest meeting first inside each day.
    static func groups(_ sessions: [MeetingSession], calendar: Calendar = .current) -> [Group] {
        Dictionary(grouping: sessions) { calendar.startOfDay(for: $0.startedAt) }
            .map { Group(day: $0.key, sessions: $0.value.sorted { $0.startedAt > $1.startedAt }) }
            .sorted { $0.day > $1.day }
    }

    /// "Hoy", "Ayer" or the full date, in the app language.
    static func title(for day: Date, now: Date = Date(), calendar: Calendar = .current, locale: Locale = AppLanguage.current.locale) -> String {
        if calendar.isDate(day, inSameDayAs: now) { return tr("Today") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(day, inSameDayAs: yesterday) {
            return tr("Yesterday")
        }
        let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: now)
        var style = Date.FormatStyle(locale: locale, calendar: calendar).weekday(.wide).day().month(.wide)
        if !sameYear { style = style.year() }
        return day.formatted(style).capitalizedFirst
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

extension MeetingSession {
    /// The title to show. A title the recorder generated ("Meeting 2026-12-07 14:57") is shown in
    /// the app language ("Reunión del 7 dic, 14:57"); a title the owner typed is shown as is.
    var displayTitle: String {
        if title.isEmpty { return id }
        guard title.range(of: #"^Meeting \d{4}-\d{2}-\d{2} \d{2}:\d{2}$"#, options: .regularExpression) != nil else { return title }
        let style = Date.FormatStyle(locale: AppLanguage.current.locale).day().month(.abbreviated).hour().minute()
        return trf("Meeting on %@", startedAt.formatted(style))
    }
}

struct MainWindowView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        NavigationSplitView {
            List(selection: $model.selectedSessionID) {
                ForEach(DayGrouping.groups(model.sessions)) { group in
                    Section {
                        ForEach(group.sessions) { session in
                            SessionRow(session: session, stage: model.stages[session.id])
                                .tag(session.id)
                        }
                    } header: {
                        Text(verbatim: DayGrouping.title(for: group.day))
                            .font(Typo.rounded(12)).textCase(nil)
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 240, ideal: 280)
            .overlay {
                if model.sessions.isEmpty {
                    EmptyStateView(symbol: "mic.circle", title: tr("No meetings yet"),
                                   message: tr("Press the record button in the menu bar to start your first meeting."))
                }
            }
        } detail: {
            if let session = model.session(id: model.selectedSessionID) {
                SessionDetailView(model: model, session: session)
                    .id(session.id)
            } else {
                EmptyStateView(symbol: "text.quote", title: tr("Pick a meeting"),
                               message: tr("Its transcript, minutes and decisions map will show up here."))
            }
        }
        .frame(minWidth: 900, minHeight: 680)
        .alert(tr("Something went wrong"), isPresented: Binding(
            get: { model.errorMessage != nil && !model.isRecording },
            set: { if !$0 { model.errorMessage = nil } })) {
            Button(tr("OK")) { model.errorMessage = nil }
        } message: {
            Text(verbatim: model.errorMessage ?? "")
        }
    }
}

struct SessionRow: View {
    let session: MeetingSession
    let stage: ProcessingStage?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: session.displayTitle)
                .font(Typo.rounded(14)).lineLimit(1)
            HStack(spacing: 6) {
                Text(session.startedAt, format: .dateTime.hour().minute())
                Text(verbatim: "·")
                Text(verbatim: clockString(session.duration))
                Spacer(minLength: 4)
                StatusPill(status: session.status, processing: stage != nil)
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
    }
}
