#if os(macOS)
import AppKit
import SwiftUI
import ThreadboardCore

enum ChatManagementAction {
    case cleanup
    case provider(ProviderChatAction)

    var title: String {
        switch self {
        case .cleanup: "Free worktree disk space"
        case .provider(let action): action.title + " chat"
        }
    }
}

struct ChatActionRequest: Identifiable {
    let id = UUID()
    let chat: Chat
    let action: ChatManagementAction
    let cleanup: WorktreeCleanupPlan?

    var manual: Bool {
        if case .provider = action { return !ProviderActions.supportsNative(chat) }
        return false
    }

    var permanent: Bool {
        if case .cleanup = action { return true }
        if case .provider(.delete) = action { return true }
        return false
    }
}

@MainActor
struct ChatActionView: View {
    let request: ChatActionRequest
    @Bindable var model: BoardModel
    @State private var acknowledged = false
    @State private var deleteWord = ""
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(request.action.title).font(.system(size: 19, weight: .semibold))
            Text(request.chat.title).font(.system(size: 13)).lineLimit(3)
            if request.manual {
                Text("This installed provider doesn’t expose a safe external action for this chat. Complete the action in \(request.chat.source.name). Threadboard won’t edit its private files or pretend the chat was removed.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                if let failure { Text(failure).font(.system(size: 12)).foregroundStyle(.secondary) }
            } else {
                explanation
                if request.permanent {
                    Toggle("I understand this can’t be undone with Threadboard’s Undo.", isOn: $acknowledged)
                        .font(.system(size: 12))
                    if case .provider(.delete) = request.action {
                        TextField("Type DELETE to confirm permanent deletion", text: $deleteWord)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel("Type DELETE to confirm permanent deletion")
                    }
                }
            }
            HStack {
                Button("Cancel") { model.pendingAction = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                if request.manual {
                    if request.chat.source == .claude {
                        Button("Copy Title & Open Search") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(request.chat.title, forType: .string)
                            Task {
                                do { try await ChatLauncher.openClaudeSearch(); model.pendingAction = nil }
                                catch { failure = "Couldn’t open Claude. The title was copied." }
                            }
                        }
                    }
                    Button("Open Exact Chat") {
                        Task {
                            do { try await model.openProviderChat(request.chat); model.pendingAction = nil }
                            catch { failure = "An exact chat link wasn’t available. Use the provider’s search, including Archived chats if needed." }
                        }
                    }
                } else {
                    Button(request.action.title, role: request.permanent ? .destructive : nil) { model.confirmAction(request) }
                        .disabled(!canConfirm)
                }
            }
        }
        .padding(24)
        .frame(width: 540)
    }

    private var canConfirm: Bool {
        guard !request.permanent || acknowledged else { return false }
        if case .provider(.delete) = request.action { return deleteWord == "DELETE" }
        return true
    }

    @ViewBuilder private var explanation: some View {
        if let plan = request.cleanup {
            Text(plan.worktree.root.path).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
            if let estimate = model.disk.chats[request.chat.id]?.worktreeSize {
                Text("Approximate checkout size: \(estimate.label). Actual reclaimed space can differ.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Text("Removes this linked checkout, including ignored files such as dependencies, build output, and local configuration. Copy any ignored files you need first. Saved Git branches and tags and the chat history are kept. You may need to recreate a worktree before resuming this chat. Primary, active, shared, locked, dirty, and unsafe checkouts are refused; removal never uses force.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
        } else if case .provider(.delete) = request.action {
            Text("Permanently deletes this Codex chat and its spawned descendant chats from Codex’s local history, using Codex’s native API. This is not board-only clearing and cannot be undone here. This action does not clean a worktree.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
        } else {
            Text("Uses Codex’s native archive/unarchive API, not a board-only move. Archived chats leave Codex’s active list but remain in its archive and Threadboard’s Backlog. Archiving does not free worktree space. Undo on the board won’t reverse this provider action; use Unarchive instead.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }
}
#endif
