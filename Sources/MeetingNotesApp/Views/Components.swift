// Components.swift
//
// Small visual building blocks shared by the screens: rounded cards, speaker avatars, status
// pills, a rounded heading font, the primary gradient button, a word-wrapping layout and two
// invisible helpers that listen to keyboard and scroll-wheel events of the window.

import AppKit
import MeetingNotesCore
import SwiftUI

enum Typo {
    /// SF Rounded, used for headings and big numbers.
    static func rounded(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }
}

extension View {
    /// A soft rounded surface: a system background, a hairline border and a very light shadow, so
    /// it reads in both light and dark mode.
    func card(padding: CGFloat = 16, tint: Color? = nil) -> some View {
        self.padding(padding)
            .background {
                RoundedRectangle(cornerRadius: Theme.cornerRadius + 4, style: .continuous)
                    .fill(Theme.surface)
                    .overlay {
                        if let tint {
                            RoundedRectangle(cornerRadius: Theme.cornerRadius + 4, style: .continuous).fill(tint)
                        }
                    }
                    .overlay(RoundedRectangle(cornerRadius: Theme.cornerRadius + 4, style: .continuous)
                        .strokeBorder(Theme.hairline))
                    .shadow(color: .black.opacity(0.10), radius: 10, y: 4)
            }
    }
}

/// A round avatar with the speaker's initials on the speaker's color.
struct AvatarView: View {
    let name: String
    let color: Color
    var size: CGFloat = 30

    var body: some View {
        Text(verbatim: SpeakerPalette.initials(name))
            .font(Typo.rounded(size * 0.38, .bold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Circle().fill(color.gradient))
    }
}

/// The colored capsule that says what state a meeting is in.
struct StatusPill: View {
    let status: SessionStatus
    var processing = false
    /// Increased on a selected sidebar row, whose background is the accent color.
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        let shown: SessionStatus = processing ? .processing : status
        let onAccent = prominence == .increased
        let tint = onAccent ? Color.white : color(shown)
        HStack(spacing: 4) {
            Circle().fill(tint).frame(width: 6, height: 6)
            Text(verbatim: shown.displayName)
        }
        .font(.caption2.weight(.semibold))
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(tint.opacity(onAccent ? 0.22 : 0.15), in: Capsule())
        .foregroundStyle(tint)
    }

    private func color(_ status: SessionStatus) -> Color {
        switch status {
        case .recording, .failed: return .red
        case .recorded: return .secondary
        case .processing: return .orange
        case .processed: return Color(red: 0.16, green: 0.62, blue: 0.40)
        }
    }
}

/// The main call to action: white label on the accent gradient.
struct AccentButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.body, design: .rounded).weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(Capsule().fill(Theme.accentGradient))
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
            .shadow(color: Theme.accent.opacity(isEnabled ? 0.25 : 0), radius: 6, y: 2)
    }
}

/// The secondary action: a soft capsule on the field color with a hairline, quieter than the accent.
struct SoftButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.body, design: .rounded).weight(.medium))
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Capsule().fill(Theme.field))
            .overlay(Capsule().strokeBorder(Theme.hairline))
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
            .contentShape(Capsule())
    }
}

/// A friendly empty state: a big symbol, a headline, one line of explanation and an optional action.
struct EmptyStateView<Action: View>: View {
    let symbol: String
    let title: String
    let message: String
    @ViewBuilder var action: () -> Action

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(Theme.accentGradient)
            Text(verbatim: title).font(Typo.rounded(18))
            Text(verbatim: message)
                .font(.callout).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            action().padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension EmptyStateView where Action == EmptyView {
    init(symbol: String, title: String, message: String) {
        self.init(symbol: symbol, title: title, message: message) { EmptyView() }
    }
}

/// Lays children out left to right and wraps them like words in a paragraph.
struct FlowLayout: Layout {
    var spacing: CGFloat = 4
    var lineSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(width: bounds.width, subviews: subviews)
        for (index, frame) in result.frames.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                                  proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += rowHeight + lineSpacing; rowHeight = 0 }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (CGSize(width: widest, height: y + rowHeight), frames)
    }
}

/// An invisible view that watches this window's events (key presses, scroll wheel) without taking
/// them away from the controls. The handler returns the event to let it continue, nil to consume it.
struct WindowEventMonitor: NSViewRepresentable {
    let mask: NSEvent.EventTypeMask
    let handler: (NSEvent, NSView) -> NSEvent?

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.mask = mask
        view.handler = handler
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) { view.handler = handler }

    final class MonitorView: NSView {
        var mask: NSEvent.EventTypeMask = []
        var handler: ((NSEvent, NSView) -> NSEvent?)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                return self.handler?(event, self) ?? nil
            }
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}

extension WindowEventMonitor {
    /// Space bar toggles playback, but only while the player is ready and the key is not meant for
    /// something else: a text field, a sheet, or a focused button, segmented control, list or table
    /// (the first responder or one of its ancestors) that handles Space itself.
    static func spaceBar(isReady: @escaping () -> Bool, _ toggle: @escaping () -> Void) -> WindowEventMonitor {
        WindowEventMonitor(mask: .keyDown) { event, view in
            guard event.keyCode == 49,
                  event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                  isReady(),
                  let window = view.window, window.attachedSheet == nil,
                  !handlesSpaceItself(window.firstResponder) else { return event }
            toggle()
            return nil
        }
    }

    /// True when the responder, or a view above it, is a control or text/list view that uses Space.
    private static func handlesSpaceItself(_ responder: NSResponder?) -> Bool {
        if responder is NSText { return true }
        var view = responder as? NSView
        while let current = view {
            if current is NSControl || current is NSText || current is NSTableView || current is NSOutlineView { return true }
            view = current.superview
        }
        return false
    }

    /// Calls "onScroll" when the owner scrolls with the wheel or trackpad over this view's area.
    static func userScroll(_ onScroll: @escaping () -> Void) -> WindowEventMonitor {
        WindowEventMonitor(mask: .scrollWheel) { event, view in
            if view.bounds.contains(view.convert(event.locationInWindow, from: nil)) { onScroll() }
            return event
        }
    }
}
