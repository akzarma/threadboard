#if os(macOS)
import AppKit
import SwiftUI

@MainActor
struct CardShortcutMonitor: NSViewRepresentable {
    let model: BoardModel
    let textInputActive: Bool

    func makeNSView(context: Context) -> CardKeyView { CardKeyView() }

    func updateNSView(_ view: CardKeyView, context: Context) {
        view.textInputActive = textInputActive
        view.handleKey = { model.handleCardKey($0) }
        view.undoBoard = { model.undo() }
    }

    static func dismantleNSView(_ view: CardKeyView, coordinator: ()) { view.stopMonitoring() }
}

@MainActor
final class CardKeyView: NSView {
    var textInputActive = false
    var handleKey: ((String) -> Bool)?
    var undoBoard: (() -> Void)?
    private var monitor: Any?
    private var menuObservers: [NSObjectProtocol] = []
    private var menuDepth = 0

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopMonitoring()
        guard window != nil else { return }
        let center = NotificationCenter.default
        menuObservers = [
            center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.menuDepth += 1 }
            },
            center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.menuDepth = max(0, self.menuDepth - 1)
                }
            },
        ]
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated {
                guard let self, let window = self.window, event.window === window, window.isKeyWindow, NSApp.isActive,
                      NSApp.modalWindow == nil, window.attachedSheet == nil, self.menuDepth == 0,
                      !self.textInputActive, !(window.firstResponder is NSTextView), !(window.firstResponder is NSTextField),
                      !event.isARepeat, let characters = event.charactersIgnoringModifiers else { return false }
                let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
                if modifiers == .command, characters.lowercased() == "z" {
                    self.undoBoard?()
                    return true
                }
                guard modifiers.intersection([.command, .control, .option]).isEmpty else { return false }
                return self.handleKey?(characters) == true
            }
            return handled ? nil : event
        }
    }

    func stopMonitoring() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        for observer in menuObservers { NotificationCenter.default.removeObserver(observer) }
        menuObservers = []
        menuDepth = 0
    }
}
#endif
