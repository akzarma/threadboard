#if os(macOS)
import AppKit
import SwiftUI
import ThreadboardCore

@MainActor
struct HandoffView: View {
    let chat: Chat
    @Environment(\.dismiss) private var dismiss
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Open in \(chat.source.name)", systemImage: chat.source.symbol)
                .font(.system(size: 18, weight: .semibold))
            Text(chat.title).font(.system(size: 13)).lineLimit(3)
            if chat.source == .claude {
                if case .claudeCLI(_, true) = chat.destination {
                    Text("This chat is still running outside Claude Desktop. Continue it there, or run /desktop in its terminal.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                } else if case .claudeCLI = chat.destination {
                    Text("Threadboard won’t import a transcript as a new Desktop chat. Resume the original in its terminal, or search for its existing Claude Code chat.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                } else {
                    Text("The existing session couldn’t be opened safely. Search for the copied title in Claude Code. If it’s archived, check Archived sessions. No new chat was imported.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                if failed { Text("Couldn’t open Claude. The title was copied.").foregroundStyle(.secondary) }
                HStack {
                    Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    if case .claudeCLI(let session, false) = chat.destination {
                        Button("Copy Resume Command") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString("claude --resume \(session.uuidString.lowercased())", forType: .string)
                            dismiss()
                        }
                    }
                    Button("Copy Title & Open Search") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(chat.title, forType: .string)
                        Task {
                            do { try await ChatLauncher.openClaudeSearch(); dismiss() }
                            catch { failed = true }
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                }
            } else {
                Text("Check that the Codex desktop app is installed and up to date.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(23)
        .frame(width: 450)
    }
}

enum BoardColors {
    static let canvas = Color(nsColor: .windowBackgroundColor)
    static let surface = Color(nsColor: .controlBackgroundColor)
    static let well = Color(nsColor: .underPageBackgroundColor).opacity(0.35)
    static let line = Color.primary.opacity(0.085)
    static let accent = Color(nsColor: .systemBlue)
    static let action = Color(red: 0.12, green: 0.33, blue: 0.79)
}

struct ToolbarButtonStyle: ButtonStyle {
    var selected = false
    var compact = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, compact ? 8 : 10)
            .frame(height: compact ? 28 : 32)
            .boardGlass(selected: selected)
            .opacity(configuration.isPressed ? 0.74 : 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct FilterButtonStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: selected ? .semibold : .medium))
            .foregroundStyle(selected ? Color.primary : Color.secondary)
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(selected ? BoardColors.surface : .clear, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(selected ? BoardColors.line : .clear, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.74 : 1)
    }
}

extension Lane {
    var symbol: String {
        switch self {
        case .toDo: "circle.dashed"
        case .inProgress: "circle.lefthalf.filled"
        case .review: "eye"
        case .done: "checkmark.circle"
        case .canceled: "minus.circle"
        case .backlog: "tray"
        }
    }

    var color: Color {
        switch self {
        case .toDo, .canceled, .backlog: .secondary
        case .inProgress: Color(nsColor: .systemBlue)
        case .review: BoardColors.accent
        case .done: Color(nsColor: .systemGreen)
        }
    }
}

extension ChatSource {
    var symbol: String { self == .codex ? "terminal" : "sparkle" }
    var color: Color { self == .codex ? Color(nsColor: .systemIndigo) : Color(nsColor: .systemOrange) }
}
#endif
