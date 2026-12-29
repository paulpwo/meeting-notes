// MainWindowView.swift
//
// The main window: a sidebar with the meetings grouped by day (Today, Yesterday, then dates), each
// row with title, time, duration and a colored status pill, and the detail pane of the selected
// meeting (SessionDetailView). There is deliberately no delete action anywhere: recordings are the
// owner's information (S6).

import AppKit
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
    @AppStorage(ReadingStyle.fontKey) private var readingFont = ReadingStyle.defaultFont
    @AppStorage(ReadingStyle.sizeKey) private var readingSize = ReadingStyle.defaultSize

    var body: some View {
        NavigationSplitView {
            SessionSidebar(model: model)
                .navigationSplitViewColumnWidth(min: 250, ideal: 290, max: 360)
        } detail: {
            ZStack {
                Theme.canvas.ignoresSafeArea()
                if let session = model.session(id: model.selectedSessionID) {
                    SessionDetailView(model: model, session: session)
                        .id(session.id)
                } else {
                    EmptyStateView(symbol: "text.quote", title: tr("Pick a meeting"),
                                   message: tr("Its transcript, minutes and decisions map will show up here."))
                }
            }
        }
        .frame(minWidth: 900, minHeight: 680)
        .environment(\.readingStyle, ReadingStyle(font: readingFont, size: readingSize))
        // Fills the screen the first time, then opens where and as big as the owner left it (S29).
        .background(WindowConfigurator(placement: .remembered(key: WindowFrameKeys.main, firstTime: .fillScreen)))
        .opensGuideOnFirstLaunch()
        .modifier(MediaDropTarget(model: model))
        .alert(tr("Something went wrong"), isPresented: Binding(
            get: { model.errorMessage != nil && !model.isRecording },
            set: { if !$0 { model.errorMessage = nil } })) {
            Button(tr("OK")) { model.errorMessage = nil }
        } message: {
            Text(verbatim: model.errorMessage ?? "")
        }
    }
}

/// The sidebar: a heading with the number of meetings, then the meetings grouped by day as soft
/// rounded rows. The selected row gets an accent tint and a bar on its left edge instead of the
/// heavy system highlight. Up and down arrows move the selection.
struct SessionSidebar: View {
    @ObservedObject var model: AppModel
    /// Clicking a meeting focuses the list, so the arrow keys keep working from there.
    @FocusState private var focused: Bool

    var body: some View {
        let groups = DayGrouping.groups(model.sessions)
        let ordered = groups.flatMap(\.sessions)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: tr("Meetings")).font(Typo.rounded(22, .bold))
                        Spacer()
                        if !model.sessions.isEmpty {
                            Text(verbatim: "\(model.sessions.count)")
                                .font(.caption.weight(.semibold)).monospacedDigit()
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(Theme.field, in: Capsule())
                                .foregroundStyle(Theme.textMuted)
                        }
                    }
                    .padding(.horizontal, 10).padding(.bottom, 10)

                    ImportControl(model: model)
                        .padding(.horizontal, 10).padding(.bottom, 4)

                    ForEach(groups) { group in
                        Text(verbatim: DayGrouping.title(for: group.day).uppercased())
                            .font(.system(size: 10.5, weight: .semibold)).tracking(0.7)
                            .foregroundStyle(Theme.textMuted)
                            .padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 4)
                        ForEach(group.sessions) { session in
                            // A button, so the whole card answers the click: title, time, status and gaps.
                            Button {
                                model.selectedSessionID = session.id
                                focused = true
                            } label: {
                                SessionRow(session: session, stage: model.stages[session.id],
                                           isSelected: model.selectedSessionID == session.id)
                            }
                            .buttonStyle(.plain)
                            .focusable(false)
                            .id(session.id)
                        }
                    }
                }
                .padding(.horizontal, 8).padding(.top, 6).padding(.bottom, 16)
            }
            .overlay {
                if model.sessions.isEmpty {
                    EmptyStateView(symbol: "mic.circle", title: tr("No meetings yet"),
                                   message: tr("Press the record button in the menu bar to start your first meeting, or import an audio or video file."))
                }
            }
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onKeyPress(.downArrow) { move(1, in: ordered, proxy: proxy) }
            .onKeyPress(.upArrow) { move(-1, in: ordered, proxy: proxy) }
        }
        .background(Theme.sidebar.ignoresSafeArea())
    }

    private func move(_ step: Int, in ordered: [MeetingSession], proxy: ScrollViewProxy) -> KeyPress.Result {
        guard !ordered.isEmpty else { return .ignored }
        let current = ordered.firstIndex { $0.id == model.selectedSessionID } ?? (step > 0 ? -1 : ordered.count)
        let next = min(max(0, current + step), ordered.count - 1)
        model.selectedSessionID = ordered[next].id
        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(ordered[next].id) }
        return .handled
    }
}

/// The sidebar button that transcribes a file as a new meeting, or the file being imported.
private struct ImportControl: View {
    @ObservedObject var model: AppModel

    var body: some View {
        if let current = model.currentImport {
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: trf("Importing %@", current.name))
                    .font(.caption).foregroundStyle(Theme.textMuted)
                    .lineLimit(1).truncationMode(.middle)
                ProgressView(value: current.fraction).tint(Theme.accent)
            }
            .padding(.vertical, 4)
        } else {
            Button { model.chooseFilesToImport() } label: {
                Label(tr("Import audio or video"), systemImage: "square.and.arrow.down")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(SoftButtonStyle())
            .help(tr("Transcribes an MP3, WAV, M4A or video file as a new meeting. You can also drop files on this window."))
        }
    }
}

/// Lets the owner drop audio and video files anywhere on the main window to import them.
private struct MediaDropTarget: ViewModifier {
    @ObservedObject var model: AppModel
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .dropDestination(for: URL.self) { urls, _ in
                let files = urls.filter(\.isFileURL)
                model.importFiles(files)
                return !files.isEmpty
            } isTargeted: { targeted = $0 }
            .overlay {
                if targeted {
                    EmptyStateView(symbol: "square.and.arrow.down", title: tr("Drop to transcribe"),
                                   message: tr("Each audio or video file becomes a new meeting."))
                        .background(.regularMaterial)
                        .allowsHitTesting(false)
                }
            }
    }
}

struct SessionRow: View {
    let session: MeetingSession
    let stage: ProcessingStage?
    var isSelected = false
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Capsule()
                .fill(isSelected ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Color.clear))
                .frame(width: 3, height: 30)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: session.displayTitle)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium, design: .rounded))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(session.startedAt, format: .dateTime.hour().minute())
                    Text(verbatim: "·")
                    Text(verbatim: clockString(session.duration))
                    Spacer(minLength: 4)
                    StatusPill(status: session.status, processing: stage != nil)
                }
                .font(.caption).foregroundStyle(Theme.textMuted)
            }
        }
        .padding(.vertical, 8).padding(.trailing, 10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isSelected ? Theme.accent.opacity(0.14) : (hovering ? Theme.field : Color.clear)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: isSelected)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}
