// OnboardingView.swift
//
// The getting-started guide (S28). It opens by itself on the first launch and again from
// Meeting Notes > Getting started guide… (right above Settings). It opens centered at 1200 x 820
// and walks through: what the app does and its language, how to record (the menu bar button, a
// microphone test, system audio, the two permissions), the owner's name and voice print, the
// transcription model download, the AI that writes the minutes, appearance and updates, what to do
// after recording, and a closing checklist. The settings steps show the same Section views as
// Settings, so both always agree.

import AppKit
import MeetingNotesCore
import SwiftUI

enum OnboardingWindow {
    static let id = "onboarding"
    static let size = CGSize(width: 1200, height: 820)
}

/// Whether the guide was already seen. Finishing it, skipping it or closing its window counts as
/// seen; quitting the app in the middle does not, so it comes back on the next launch.
enum OnboardingState {
    static let completedKey = "onboardingCompleted"

    static func shouldShowAtLaunch(_ defaults: UserDefaults = .standard) -> Bool {
        !defaults.bool(forKey: completedKey)
    }

    static func markCompleted(_ defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: completedKey)
    }

    /// Set when this launch asked for the guide (first launch or the menu item). The main window and
    /// the menu bar panel both ask on appear; only the first opens it. A guide window that macOS or
    /// SwiftUI reopened by itself after it was seen closes again (see OnboardingView.onAppear).
    @MainActor static var openedThisLaunch = false
}

/// The guide's steps, in order. Texts are English keys; Localizable.strings holds the Spanish.
enum OnboardingStep: Int, CaseIterable, Identifiable {
    case welcome, record, voice, model, minutes, options, afterRecording, done

    var id: Int { rawValue }

    /// The name in the step list on the left.
    var shortTitleKey: String {
        switch self {
        case .welcome: return "Welcome"
        case .record: return "Record"
        case .voice: return "Your voice"
        case .model: return "Local model"
        case .minutes: return "AI for minutes"
        case .options: return "Options"
        case .afterRecording: return "After recording"
        case .done: return "Ready"
        }
    }

    var titleKey: String {
        switch self {
        case .welcome: return "Welcome to Meeting Notes"
        case .record: return "How to record"
        case .voice: return "Your name and your voice"
        case .model: return "Download the transcription model"
        case .minutes: return "Choose the AI that writes the minutes"
        case .options: return "Make it yours"
        case .afterRecording: return "What to do after recording"
        case .done: return "All set"
        }
    }

    var subtitleKey: String {
        switch self {
        case .welcome:
            return "Record your meetings, transcribe them on this Mac and see who said what. This guide gets everything ready in a few minutes."
        case .record:
            return "Meeting Notes lives in the menu bar. From there you start and stop a recording, whatever app you are in."
        case .voice:
            return "So the transcript knows which voice is yours. The voice print is optional, but it helps a lot when other people are in the room."
        case .model:
            return "Meetings are transcribed on this Mac with a model you download once. Nemotron is recommended for meetings in Spanish."
        case .minutes:
            return "Optional. The minutes, the tasks and the decisions map are written by the AI you choose: an agent you already have or your own API key. Only the transcript text is sent, never the audio, and only when you confirm."
        case .options:
            return "How the transcript and the minutes look, and how the app stays up to date."
        case .afterRecording:
            return "When you stop, the meeting is saved and processed on its own. This is what you can do with it in the main window."
        case .done:
            return "This is how Meeting Notes is set up. You can change all of it later in Settings."
        }
    }

    var textKeys: [String] { [shortTitleKey, titleKey, subtitleKey] }
}

extension View {
    /// Opens the guide the first time the app starts (S28).
    func opensGuideOnFirstLaunch() -> some View { modifier(OpensGuideOnFirstLaunch()) }
}

private struct OpensGuideOnFirstLaunch: ViewModifier {
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onAppear {
            guard !OnboardingState.openedThisLaunch, OnboardingState.shouldShowAtLaunch() else { return }
            OnboardingState.openedThisLaunch = true
            // A moment after launch: opening a window while SwiftUI is still launching made it open
            // every Window scene (main window and Settings too), not only the guide.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                openWindow(id: OnboardingWindow.id)
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }
}

/// "Guía de inicio…" in the app menu, right above Settings.
struct OnboardingCommand: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(tr("Getting started guide…")) {
            OnboardingState.openedThisLaunch = true
            openWindow(id: OnboardingWindow.id)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

struct OnboardingView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var engines = MinutesEngineModel.shared
    /// Only for the closing checklist; the model step downloads through its own section.
    @StateObject private var transcription = TranscriptionModels()
    @State private var step: OnboardingStep = .welcome
    @State private var movingForward = true
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        HStack(spacing: 0) {
            OnboardingSidebar(current: step) { go(to: $0) }
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    header
                        .padding(.horizontal, Self.inset).padding(.top, 56).padding(.bottom, 18)
                    stepBody
                }
                // The width of a grouped Form (704 pt of content plus its 38 pt margins), so the
                // headers, the cards and the Settings sections all start at the same edge.
                .frame(maxWidth: 780)
                .padding(.horizontal, 32)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .id(step)
                .transition(.asymmetric(
                    insertion: .move(edge: movingForward ? .trailing : .leading).combined(with: .opacity),
                    removal: .opacity))
                // Only the steps are clipped while they slide; the backdrop still reaches the title bar.
                .clipped()
                footer
            }
            .background(backdrop)
        }
        .frame(minWidth: 960, minHeight: 640)
        .background(Theme.canvas)
        // Centered at the size the owner liked; closing the window counts as seen.
        .background(WindowConfigurator(placement: .centered(OnboardingWindow.size), blendTitleBar: false,
                                       onClose: { OnboardingState.markCompleted() }))
        .onChange(of: step) { _, _ in
            // Leaving the recording step ends a running microphone test.
            model.stopMicPreview()
            transcription.refresh()
        }
        .onAppear {
            // Nobody asked for it this launch and it was already seen: a window restored at launch.
            if !OnboardingState.openedThisLaunch && !OnboardingState.shouldShowAtLaunch() {
                dismissWindow(id: OnboardingWindow.id)
            }
        }
        .onDisappear { model.stopMicPreview() }
    }

    // MARK: Frame

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: trf("Step %d of %d", step.rawValue + 1, OnboardingStep.allCases.count).uppercased())
                .font(.system(size: 11.5, weight: .semibold)).tracking(0.8)
                .foregroundStyle(Theme.accent)
            Text(verbatim: tr(step.titleKey))
                .font(Typo.rounded(34, .bold))
            Text(verbatim: tr(step.subtitleKey))
                .font(.title3).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 720, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if step != .done {
                Button(tr("Skip the guide")) { finish() }
                    .buttonStyle(.link)
            }
            Spacer()
            if step != .welcome {
                Button { go(by: -1) } label: {
                    Label(tr("Back"), systemImage: "chevron.left")
                }
                .buttonStyle(SoftButtonStyle())
            }
            if step == .done {
                Button(tr("Start using Meeting Notes")) { finish() }
                    .buttonStyle(AccentButtonStyle())
                    .keyboardShortcut(.defaultAction)
            } else {
                Button { go(by: 1) } label: {
                    HStack(spacing: 6) {
                        Text(verbatim: tr("Continue"))
                        Image(systemName: "chevron.right")
                    }
                }
                .buttonStyle(AccentButtonStyle())
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 40).padding(.vertical, 16)
        .background(Theme.surface.opacity(0.75))
        .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 1) }
    }

    private var backdrop: some View {
        ZStack {
            Theme.canvas
            RadialGradient(colors: [Theme.accent.opacity(0.12), .clear], center: .topTrailing, startRadius: 10, endRadius: 640)
        }
        .ignoresSafeArea()
    }

    @ViewBuilder private var stepBody: some View {
        switch step {
        case .welcome: welcome
        case .record: record
        case .voice:
            formBody {
                OwnerNameSection(model: model)
                VoicePrintSection(model: model)
            }
        case .model:
            formBody { TranscriptionModelsSection() }
        case .minutes:
            formBody { MinutesEngineSection() }
        case .options:
            formBody {
                AppearanceSection()
                UpdatesSection()
                Section {
                    Label(tr("Everything in this guide can be changed later in Settings (⌘,)."), systemImage: "gearshape")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        case .afterRecording: afterRecording
        case .done: done
        }
    }

    private func formBody<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        Form { content() }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
    }

    /// The side margin a grouped Form gives its sections; headers and cards use the same one.
    private static let inset: CGFloat = 38

    private func scrollBody<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView {
            content()
                .padding(.horizontal, Self.inset).padding(.top, 4).padding(.bottom, 28)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Steps

    private var welcome: some View {
        scrollBody {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .top, spacing: 16) {
                    FeatureCard(symbol: "lock.laptopcomputer", title: tr("Everything on your Mac"),
                                text: tr("The audio is recorded and transcribed on this Mac. It is never uploaded to a server."))
                    FeatureCard(symbol: "person.2.wave.2", title: tr("Who said what"),
                                text: tr("Your microphone and the call are recorded apart, so every sentence keeps who said it."))
                    FeatureCard(symbol: "sparkles", title: tr("Minutes and decisions"),
                                text: tr("When you want, an AI writes the summary, the tasks with owners and a map of the decisions."))
                }
                .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label(tr("App language"), systemImage: "globe").font(.body.weight(.medium))
                        Spacer()
                        Picker(selection: $model.appLanguage) {
                            ForEach(AppLanguage.allCases) { language in
                                Text(verbatim: language.displayName).tag(language)
                            }
                        } label: {
                            Text(verbatim: tr("App language"))
                        }
                        .labelsHidden()
                        .frame(width: 180)
                    }
                    if model.languageNeedsRestart {
                        Label(tr("The menus change language the next time the app starts. You can restart it at the end of this guide."),
                              systemImage: "arrow.clockwise.circle")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
                .card(padding: 16)

                Label(tr("You can open this guide again whenever you want from Meeting Notes › Getting started guide…"),
                      systemImage: "questionmark.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var record: some View {
        scrollBody {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top, spacing: 20) {
                    MenuBarIllustration().frame(width: 300)
                    VStack(alignment: .leading, spacing: 16) {
                        NumberedRow(number: 1, text: tr("Click the waveform icon in the menu bar, at the top right of the screen."))
                        NumberedRow(number: 2, text: tr("Pick the microphone and whether to record the system audio."))
                        NumberedRow(number: 3, text: tr("Press the big button to start. The time runs and the meters move."))
                        NumberedRow(number: 4, text: tr("Press it again to stop. The meeting is saved and processed on its own."))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .card(padding: 20)
                }
                .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 12) {
                    Label(tr("Try your microphone"), systemImage: "mic.fill").font(Typo.rounded(16, .bold))
                    MicrophonePicker(model: model).disabled(model.isRecording)
                    LevelMeter(title: tr("Microphone"), symbol: "mic.fill", dBFS: model.displayedMicDBFS)
                    HStack {
                        Text(verbatim: tr("Speak and watch the meter move. The test stops by itself after 15 seconds."))
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button(model.isTestingMic ? tr("Stop test") : tr("Test microphone")) { model.toggleMicTest() }
                            .disabled(model.isRecording)
                    }
                    Divider()
                    Toggle(isOn: $model.captureSystemAudio) {
                        Text(verbatim: tr("Record system audio"))
                    }
                    .toggleStyle(.switch)
                    .disabled(model.isRecording)
                    Text(verbatim: tr("Leave it on for Meet, Teams or Zoom so the other people in the call are recorded. Turn it off for an in-person meeting."))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .card(padding: 18)

                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "hand.raised.fill").font(.title3).foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: tr("Two permissions the first time")).font(.headline)
                        Text(verbatim: tr("macOS asks for Microphone and System Audio Recording the first time you record. Allow both: without the second one, the other people in the call are not heard. If you denied one, turn it on in System Settings › Privacy & Security."))
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .card(padding: 16, tint: Color.orange.opacity(0.06))
            }
        }
    }

    private var afterRecording: some View {
        let cards: [(String, String, String)] = [
            ("gearshape.2", tr("It is processed on its own"),
             tr("The meeting is transcribed on this Mac and shows up in the main window with its status. You can keep working meanwhile.")),
            ("play.circle", tr("Listen and read"),
             tr("The player highlights the sentence and the word being spoken. Click any word to jump there.")),
            ("person.2", tr("Name the speakers"),
             tr("Change \"Persona 1\" to the real name with a click, or all of them at once with Edit names.")),
            ("sparkles", tr("Create the minutes"),
             tr("Create minutes with AI writes the summary, the decisions, the tasks with owners and the decisions map.")),
            ("square.and.arrow.up", tr("Share them"),
             tr("Send the minutes or the map by email, or export the minutes to Word, from Share.")),
            ("arrow.clockwise", tr("Process again"),
             tr("If you change the model or create your voice print, process the meeting again. Your recordings are never deleted.")),
        ]
        return scrollBody {
            Grid(horizontalSpacing: 16, verticalSpacing: 16) {
                ForEach(0..<(cards.count / 2), id: \.self) { row in
                    GridRow {
                        ForEach(0..<2, id: \.self) { column in
                            let card = cards[row * 2 + column]
                            FeatureCard(symbol: card.0, title: card.1, text: card.2)
                        }
                    }
                }
            }
        }
    }

    private var done: some View {
        let active = transcription.statuses.first { $0.isActive }
        return scrollBody {
            VStack(alignment: .leading, spacing: 20) {
                VStack(spacing: 0) {
                    if let active {
                        ChecklistRow(status: .done, title: tr("Transcription model"),
                                     value: TranscriptionModelsSection.name(active.engine))
                    } else {
                        ChecklistRow(status: .missing, title: tr("Transcription model"), value: tr("Not downloaded yet"),
                                     actionTitle: tr("Download")) { go(to: .model) }
                    }
                    Divider().padding(.leading, 52)
                    ChecklistRow(status: .done, title: tr("Microphone"), value: microphoneName)
                    Divider().padding(.leading, 52)
                    ChecklistRow(status: .done, title: tr("Your name in transcripts"), value: model.ownerName)
                    Divider().padding(.leading, 52)
                    if let print = model.voicePrint {
                        ChecklistRow(status: .done, title: tr("Voice print"),
                                     value: trf("Enrolled on %@ (%d s of speech)",
                                                print.createdAt.formatted(date: .abbreviated, time: .shortened),
                                                Int(print.seconds.rounded())))
                    } else {
                        ChecklistRow(status: .optional, title: tr("Voice print"), value: tr("Optional · not created"),
                                     actionTitle: tr("Create")) { go(to: .voice) }
                    }
                    Divider().padding(.leading, 52)
                    if engines.isReady {
                        ChecklistRow(status: .done, title: tr(OnboardingStep.minutes.shortTitleKey),
                                     value: engines.settings.engine.displayName)
                    } else {
                        ChecklistRow(status: .optional, title: tr(OnboardingStep.minutes.shortTitleKey),
                                     value: tr("Optional · not set up"), actionTitle: tr("Set up")) { go(to: .minutes) }
                    }
                }
                .card(padding: 6)

                if active == nil {
                    Label(tr("Download a model to be able to process meetings."), systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(.orange)
                }
                if model.languageNeedsRestart {
                    HStack {
                        Label(tr("Restart the app so the menus change language too."), systemImage: "arrow.clockwise.circle")
                            .font(.callout).foregroundStyle(.orange)
                        Spacer()
                        Button(tr("Restart now")) {
                            OnboardingState.markCompleted()
                            model.restartApp()
                        }
                    }
                    .card(padding: 14)
                }
                Label(tr("You can open this guide again whenever you want from Meeting Notes › Getting started guide…"),
                      systemImage: "questionmark.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .onAppear {
            transcription.refresh()
            engines.refresh()
        }
    }

    private var microphoneName: String {
        if let id = model.selectedMicID {
            return model.devices.first { $0.id == id }?.name ?? model.savedMicName ?? id
        }
        if let device = model.systemDefaultDevice { return trf("System default (%@)", device.name) }
        return tr("System default")
    }

    // MARK: Navigation

    private func go(to target: OnboardingStep) {
        guard target != step else { return }
        movingForward = target.rawValue > step.rawValue
        withAnimation(.easeInOut(duration: 0.28)) { step = target }
    }

    private func go(by delta: Int) {
        if let target = OnboardingStep(rawValue: step.rawValue + delta) { go(to: target) }
    }

    /// Finish or skip: seen, the microphone off, the main window in front, the guide closed.
    private func finish() {
        OnboardingState.markCompleted()
        model.stopMicPreview()
        openWindow(id: "main")
        dismissWindow(id: OnboardingWindow.id)
    }
}

/// The step list on the left: number (or a check once passed), name, and the current step tinted.
private struct OnboardingSidebar: View {
    let current: OnboardingStep
    let select: (OnboardingStep) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 44, height: 44)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: "Meeting Notes").font(Typo.rounded(17, .bold))
                    Text(verbatim: tr("Getting started")).font(.caption).foregroundStyle(Theme.textMuted)
                }
            }
            .padding(.horizontal, 10).padding(.bottom, 26)
            ForEach(OnboardingStep.allCases) { step in
                Button { select(step) } label: { row(step) }
                    .buttonStyle(.plain)
            }
            Spacer(minLength: 20)
            ProgressView(value: Double(current.rawValue), total: Double(OnboardingStep.allCases.count - 1))
                .tint(Theme.accent)
                .padding(.horizontal, 10)
        }
        .padding(.top, 52).padding(.horizontal, 14).padding(.bottom, 24)
        .frame(width: 270, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.sidebar.ignoresSafeArea())
    }

    private func row(_ step: OnboardingStep) -> some View {
        let isCurrent = step == current
        let isPassed = step.rawValue < current.rawValue
        return HStack(spacing: 12) {
            ZStack {
                Circle().fill(isCurrent ? AnyShapeStyle(Theme.accentGradient)
                                        : AnyShapeStyle(isPassed ? Theme.accent.opacity(0.18) : Theme.field))
                if isPassed {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.accent)
                } else {
                    Text(verbatim: "\(step.rawValue + 1)").font(Typo.rounded(12, .bold))
                        .foregroundStyle(isCurrent ? Color.white : Theme.textMuted)
                }
            }
            .frame(width: 26, height: 26)
            Text(verbatim: tr(step.shortTitleKey))
                .font(.system(size: 13.5, weight: isCurrent ? .semibold : .medium, design: .rounded))
                .foregroundStyle(isCurrent ? Color.primary : Color.secondary)
            Spacer()
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(isCurrent ? Theme.accent.opacity(0.14) : Color.clear))
        .contentShape(Rectangle())
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
    }
}

/// A rounded card with an icon tile on the accent gradient, a title and one or two lines of text.
private struct FeatureCard: View {
    let symbol: String
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Theme.accentGradient))
            Text(verbatim: title).font(Typo.rounded(16, .bold))
            Text(verbatim: text).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card(padding: 18)
    }
}

/// One numbered instruction.
private struct NumberedRow: View {
    let number: Int
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(verbatim: "\(number)")
                .font(Typo.rounded(13, .bold)).foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Theme.accentGradient))
            Text(verbatim: text).font(.body)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
        }
    }
}

/// A drawing of the menu bar with the app's icon marked, and the record button it opens.
private struct MenuBarIllustration: View {
    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 14) {
                Spacer()
                Image(systemName: "wifi")
                Image(systemName: "battery.75")
                Image(systemName: "waveform.circle")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .padding(4)
                    .background(Circle().fill(Theme.accent.opacity(0.16)))
                    .overlay(Circle().strokeBorder(Theme.accent, lineWidth: 1.5))
                Text(verbatim: "9:41")
            }
            .font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
            .padding(.horizontal, 14).frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.field))
            Image(systemName: "arrow.down").font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.accent)
            RecordButton(isRecording: false) {}
                .allowsHitTesting(false)
            Text(verbatim: tr("Ready to record")).font(Typo.rounded(15)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .card(padding: 20)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr("Click the waveform icon in the menu bar, at the top right of the screen."))
    }
}

/// A line of the closing checklist: state icon, what it is, how it is set, and a shortcut to its step.
private struct ChecklistRow: View {
    enum Status { case done, missing, optional }

    let status: Status
    let title: String
    let value: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.title3).foregroundStyle(color).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title).font(.body.weight(.semibold))
                Text(verbatim: value).font(.callout)
                    .foregroundStyle(status == .missing ? Color.orange : Color.secondary)
            }
            Spacer()
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(SoftButtonStyle())
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
    }

    private var icon: String {
        switch status {
        case .done: return "checkmark.circle.fill"
        case .missing: return "exclamationmark.circle.fill"
        case .optional: return "circle.dashed"
        }
    }

    private var color: Color {
        switch status {
        case .done: return .green
        case .missing: return .orange
        case .optional: return .secondary
        }
    }
}
