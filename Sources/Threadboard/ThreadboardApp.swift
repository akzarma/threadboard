import Foundation
import ThreadboardCore

#if os(macOS)
import AppKit
import SwiftUI

@main
@MainActor
struct ThreadboardApp: App {
    @State private var model = BoardModel()

    init() {
        if ProcessInfo.processInfo.arguments.contains("--check-sources") {
            // The diagnostic uses the same readers without opening a window or changing the board.
            Task.detached {
                await checkSources()
                exit(EXIT_SUCCESS)
            }
            dispatchMain()
        }
    }

    var body: some Scene {
        Window("Threadboard", id: "board") {
            BoardView(model: model)
                .frame(minWidth: 820, minHeight: 535)
                .task { await model.run() }
        }
        .defaultSize(width: 1200, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Codex Chat") { model.create(.codex) }
                    .keyboardShortcut("n", modifiers: .command)
                Button("New Claude Code Chat") { model.create(.claude) }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
            }
            CommandMenu("Board") {
                Button("\(model.undoTitle) (⌘Z)") { model.undo() }
                    .disabled(model.board.undoCount == 0)
                Divider()
                Button("Search Chats") { NotificationCenter.default.post(name: .focusThreadboardSearch, object: nil) }
                    .keyboardShortcut("f", modifiers: .command)
                Button("Refresh Chats") { Task { await model.refresh() } }
                    .keyboardShortcut("r", modifiers: .command)
            }
        }
    }
}

extension Notification.Name {
    static let focusThreadboardSearch = Self("Threadboard.focusSearch")
}
#else
@main
struct ThreadboardApp {
    static func main() async {
        guard ProcessInfo.processInfo.arguments.contains("--check-sources") else {
            print("Threadboard’s window requires macOS 14 or later.")
            return
        }
        await checkSources()
    }
}
#endif

// Same readers as the app; this check deliberately emits no titles, paths or message text.
func checkSources() async {
    let reader = SessionReader()
    let snapshot = await reader.refresh()
    let query = ProcessInfo.processInfo.environment["THREADBOARD_CHECK_QUERY"].map(ChatSearch.init)
    let fullMatches: [String: Int]
    if let query, ProcessInfo.processInfo.arguments.contains("--search-history") {
        fullMatches = await reader.searchHistory(snapshot.chats, query: query)
    } else {
        fullMatches = [:]
    }
    for source in ChatSource.allCases {
        let chats = snapshot.chats.filter {
            $0.source == source && (query == nil || query?.score(for: $0) != nil || fullMatches[$0.id] != nil)
        }
        let activities: [Activity] = [.ready, .running, .finished, .interrupted, .checkSession]
        let counts = activities.map { activity in "\(activity.rawValue)=\(chats.filter { $0.activity == activity }.count)" }
        let access = snapshot.unreadableSources.contains(source) ? " (some files unreadable)" : ""
        print("\(source.name): \(chats.count) chats, \(counts.joined(separator: ", "))\(access)")
    }
}
