#if os(macOS)
import AppKit
import Foundation
import ThreadboardCore

@MainActor
enum ChatLauncher {
    enum Failure: Error { case missingApp, unavailableSession }

    static func create(_ source: ChatSource) async throws {
        switch source {
        case .codex:
            try await openURL(URL(string: "codex://threads/new")!)
        case .claude:
            try await openURL(URL(string: "claude://code/new")!)
        }
    }

    static func open(_ destination: ChatDestination?) async throws {
        guard let url = destination?.link else { throw Failure.unavailableSession }
        try await openURL(url)
    }

    static func openClaudeSearch() async throws {
        try await openURL(URL(string: "claude://code/search")!)
    }

    private static func openURL(_ url: URL) async throws {
        let workspace = NSWorkspace.shared
        guard let application = workspace.urlForApplication(toOpen: url) else { throw Failure.missingApp }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        _ = try await workspace.open([url], withApplicationAt: application, configuration: configuration)
    }
}
#endif
