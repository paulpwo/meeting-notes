// WindowPlacement.swift
//
// Where the app's windows open and how big they are. "Filling the screen" always means the
// screen's visible area (below the menu bar, beside the Dock), never macOS full screen mode.
//
// - Main window: fills the screen the first time. Once the owner moves or resizes it, that frame is
//   saved, and every later opening (launch or "Open Meeting Notes") uses it (S29).
// - Settings: opens larger than its content needs, can be resized, and remembers its frame (S27).
// - Getting-started guide: fills the screen every time (S28).

import AppKit
import SwiftUI

/// The pure rules behind window frames, kept apart from AppKit so the smoke test can check them.
enum WindowFrameRules {
    /// The frame to open with: the saved one when it is a real size and enough of it is on a
    /// screen to grab it (at least 100 x 60 points on one screen), otherwise the fallback.
    static func frame(saved: CGRect?, screens: [CGRect], fallback: CGRect) -> CGRect {
        guard let saved, saved.width >= 200, saved.height >= 150 else { return fallback }
        let reachable = screens.contains { screen in
            let overlap = screen.intersection(saved)
            return !overlap.isNull && overlap.width >= 100 && overlap.height >= 60
        }
        return reachable ? saved : fallback
    }

    /// A frame of the wanted size centered on the screen's visible area, never larger than it.
    static func centered(_ size: CGSize, in visible: CGRect) -> CGRect {
        let width = min(size.width, visible.width), height = min(size.height, visible.height)
        return CGRect(x: (visible.midX - width / 2).rounded(), y: (visible.midY - height / 2).rounded(),
                      width: width, height: height)
    }

    static func encode(_ frame: CGRect) -> String { NSStringFromRect(frame) }

    /// nil for a missing or unreadable value (NSRectFromString answers a zero rect for garbage).
    static func decode(_ string: String?) -> CGRect? {
        guard let string else { return nil }
        let rect = NSRectFromString(string)
        return rect.width > 0 && rect.height > 0 ? rect : nil
    }
}

/// How a window is placed when it opens.
enum WindowPlacement {
    /// Fills the screen's visible area every time.
    case fillScreen
    /// Opens with the frame saved under `key`; the first time (or when the saved frame is off every
    /// screen) it opens as `firstTime` says. Moves and resizes by the owner are saved.
    case remembered(key: String, firstTime: FirstTime)

    enum FirstTime {
        case fillScreen
        case centered(CGSize)
    }
}

/// The UserDefaults keys of the remembered windows.
enum WindowFrameKeys {
    static let main = "mainWindowFrame"
    static let settings = "settingsWindowFrame"
}

/// Settings window sizes: opens at `size` (capped to the screen) and never smaller than `minSize`.
enum SettingsWindowSize {
    static let size = CGSize(width: 780, height: 900)
    static let minSize = CGSize(width: 620, height: 520)
}

/// Styles and places the window that hosts it, once, when the view lands in its window.
struct WindowConfigurator: NSViewRepresentable {
    var placement: WindowPlacement
    /// Main window and guide: the title bar takes the window color and hides its text.
    var blendTitleBar = true
    /// Settings windows are not resizable unless asked.
    var resizable = false
    var minSize: CGSize?
    /// Called when the window closes (the guide counts a close as seen).
    var onClose: (() -> Void)?

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { context.coordinator.attach(to: view.window, self) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard context.coordinator.window == nil else { return }
        DispatchQueue.main.async { context.coordinator.attach(to: nsView.window, self) }
    }

    func makeCoordinator() -> WindowFrameKeeper { WindowFrameKeeper() }
}

/// Applies the placement to one window and, for a remembered window, saves the frame each time the
/// owner moves or resizes it. Frames the app sets itself and full screen frames are not saved.
@MainActor
final class WindowFrameKeeper {
    private(set) weak var window: NSWindow?
    private var key: String?
    private var applying = false
    private var tokens: [NSObjectProtocol] = []
    private let defaults = UserDefaults.standard

    func attach(to window: NSWindow?, _ config: WindowConfigurator) {
        guard let window, self.window == nil else { return }
        self.window = window
        if config.blendTitleBar {
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
        }
        window.backgroundColor = Theme.canvasNS
        if config.resizable { window.styleMask.insert(.resizable) }
        if let minSize = config.minSize { window.contentMinSize = minSize }

        let screen = window.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? window.frame
        let frame: CGRect
        switch config.placement {
        case .fillScreen:
            frame = visible
        case .remembered(let key, let firstTime):
            self.key = key
            let fallback: CGRect
            switch firstTime {
            case .fillScreen: fallback = visible
            case .centered(let size): fallback = WindowFrameRules.centered(size, in: visible)
            }
            frame = WindowFrameRules.frame(saved: WindowFrameRules.decode(defaults.string(forKey: key)),
                                           screens: NSScreen.screens.map(\.visibleFrame), fallback: fallback)
            observe(window)
        }
        if let onClose = config.onClose {
            tokens.append(NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
                onClose()
            })
        }
        applying = true
        window.setFrame(frame, display: true, animate: false)
        // Notifications from this change can arrive after setFrame returns; ignore them too.
        DispatchQueue.main.async { [weak self] in self?.applying = false }
    }

    private func observe(_ window: NSWindow) {
        let center = NotificationCenter.default
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            tokens.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.save() }
            })
        }
    }

    private func save() {
        guard !applying, let key, let window, window.isVisible, !window.isMiniaturized,
              !window.styleMask.contains(.fullScreen) else { return }
        defaults.set(WindowFrameRules.encode(window.frame), forKey: key)
    }

    deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
}
