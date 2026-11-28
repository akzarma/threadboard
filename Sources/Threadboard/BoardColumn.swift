#if os(macOS)
import AppKit
import SwiftUI
import ThreadboardCore
import UniformTypeIdentifiers

@MainActor
struct BoardColumn: View {
    let lane: Lane
    let chats: [Chat]
    let model: BoardModel
    let drop: ([NSItemProvider], String?) -> Bool
    @State private var targeted = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: lane.symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(lane.color)
                    .accessibilityHidden(true)
                Text(lane.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                if lane == .done || lane == .canceled {
                    Button("Clear All") { model.clear(chats, in: lane) }
                        .buttonStyle(.plain)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .disabled(chats.isEmpty)
                        .accessibilityLabel("Clear all visible \(lane.title) cards")
                        .help("Hide all cards currently shown in \(lane.title). Chats aren’t deleted and return after new activity.")
                }
                Text(chats.count.formatted())
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(BoardColors.surface, in: Capsule())
                    .accessibilityLabel("\(chats.count) chats")
            }
            .padding(.horizontal, 11)
            .frame(height: 42)
            Divider().padding(.horizontal, 9)
            GeometryReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(chats) { chat in
                            ChatCard(chat: chat, lane: lane, model: model) { drop($0, chat.id) }
                        }
                        if chats.isEmpty {
                            VStack(spacing: 6) {
                                Image(systemName: lane == .review ? "checkmark.seal" : "tray")
                                    .font(.system(size: 17))
                                    .accessibilityHidden(true)
                                Text(lane == .review ? "Nothing to review" : "No chats")
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 76)
                            .background {
                                RoundedRectangle(cornerRadius: 8).strokeBorder(
                                    BoardColors.line, style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                                )
                            }
                        }
                        Color.clear.frame(height: 18).accessibilityHidden(true)
                    }
                    .padding(8)
                    .frame(minHeight: proxy.size.height, alignment: .top)
                    .contentShape(Rectangle())
                }
                .scrollIndicators(.automatic)
            }
        }
        .background(BoardColors.well, in: RoundedRectangle(cornerRadius: 16))
        .background(lane == .review ? BoardColors.accent.opacity(0.045) : .clear, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(
            targeted ? BoardColors.accent : (lane == .review ? BoardColors.accent.opacity(0.18) : BoardColors.line),
            lineWidth: targeted ? 2 : 1
        ))
        .contentShape(Rectangle())
        .onDrop(of: [CardDrag.type], isTargeted: $targeted) { drop($0, nil) }
    }
}

@MainActor
private struct ChatCard: View {
    let chat: Chat
    let lane: Lane
    let model: BoardModel
    let drop: ([NSItemProvider]) -> Bool
    @State private var hovered = false
    @State private var targeted = false
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Label(chat.source.name, systemImage: chat.source.symbol)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(chat.source.color)
                if chat.hostId != nil {
                    Text("Remote").font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
                }
                if chat.activity == .running {
                    Circle().fill(BoardColors.accent).frame(width: 5, height: 5)
                        .accessibilityLabel("Running")
                }
                Spacer(minLength: 2)
                Menu {
                    actions
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 25, height: 21)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Actions for \(chat.title)")
            }
            VStack(alignment: .leading, spacing: 7) {
                Text(chat.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(.primary)
                if lane == .review && (chat.activity == .checkSession || chat.activity == .interrupted) {
                    Label(chat.activity == .interrupted ? "Interrupted" : "Needs a check", systemImage: "exclamationmark.circle")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 5) {
                    if let project = chat.project {
                        Label(project, systemImage: "folder")
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 3)
                    CardRecency(date: chat.updatedAt)
                        .lineLimit(1)
                        .monospacedDigit()
                }
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                Label(chat.hostId != nil ? "Remote disk not measured" : model.disk.chats[chat.id]?.label ?? "Disk: calculating…", systemImage: "internaldrive")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help("Approximate known local chat data and linked worktree storage. Shared worktrees are not exclusive to this chat. Remote-only data isn’t measured; deep directory estimates may be up to an hour old.")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded { model.open(chat) })
            .onDrag { CardDrag.provider(chat.id) }
            .help("Open in \(chat.source.name). Last activity \(chat.updatedAt.formatted(date: .abbreviated, time: .shortened)).")
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { model.open(chat) }
            .accessibilityHint("Opens in \(chat.source.name)")
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .background(BoardColors.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(
            targeted || focused ? BoardColors.accent : hovered ? BoardColors.accent.opacity(0.45) : BoardColors.line,
            lineWidth: targeted || focused ? 2 : 1
        ))
        .shadow(color: .black.opacity(0.035), radius: 3, y: 2)
        .offset(y: hovered ? -1 : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovered)
        .focusable()
        .focused($focused)
        .onChange(of: focused) { _, value in
            if value { model.focusedCardID = chat.id }
            else if model.focusedCardID == chat.id { model.focusedCardID = nil }
        }
        .onHover { value in
            hovered = value
            if value { model.hoveredCardID = chat.id }
            else if model.hoveredCardID == chat.id { model.hoveredCardID = nil }
        }
        .onDisappear { model.leaveCard(chat.id) }
        .help("Drag anywhere on the card. Hover or focus it for shortcuts: O open, C mark Done, B Backlog. Nothing deletes the conversation.")
        .contentShape(Rectangle())
        .contextMenu { actions }
        .onDrag { CardDrag.provider(chat.id) }
        .onDrop(of: [CardDrag.type], isTargeted: $targeted, perform: drop)
    }

    @ViewBuilder private var actions: some View {
        action(.open, title: "Open in \(chat.source.name)")
        if chat.source == .claude {
            action(.find)
        }
        if lane != .done {
            action(.done)
        }
        Menu("Move to") {
            ForEach(Lane.allCases.filter { $0 != lane }, id: \.self) { target in
                action(.move(to: target), title: target.title)
            }
        }
        if lane != .canceled {
            action(.canceled)
        }
        if model.board.isManual(chat) {
            action(.followApp)
        }
        Divider()
        Button("Free Worktree Disk Space…") { model.requestAction(.cleanup, for: chat) }
            .disabled(chat.context.location != .local || model.isPreparingAction || model.isPerformingAction)
        Button("\(chat.archived ? "Unarchive" : "Archive") in \(chat.source.name)…\(ProviderActions.supportsNative(chat) ? "" : " (manual)")") {
            model.requestAction(.provider(chat.archived ? .unarchive : .archive), for: chat)
        }
        .disabled(model.isPreparingAction || model.isPerformingAction)
        Button("Delete from \(chat.source.name)…\(ProviderActions.supportsNative(chat) ? "" : " (manual)")", role: .destructive) {
            model.requestAction(.provider(.delete), for: chat)
        }
        .disabled(model.isPreparingAction || model.isPerformingAction)
        Divider()
        Text("Keys work on a hovered or focused card")
    }

    private func action(_ command: CardCommand, title: String? = nil) -> some View {
        Button("\(title ?? command.title)  (\(command.key.uppercased()))") {
            _ = model.perform(command, on: chat.id)
        }
    }
}

private struct CardRecency: View {
    let date: Date

    var body: some View {
        TimelineView(.everyMinute) { context in
            Text(ChatRecency.label(since: date, now: context.date))
        }
        .accessibilityLabel("Last activity \(date.formatted(date: .abbreviated, time: .shortened))")
    }
}

enum CardDrag {
    static let type = UTType(exportedAs: "dev.threadboard.card")

    static func provider(_ id: String) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .ownProcess) { completion in
            completion(Data(id.utf8), nil)
            return nil
        }
        return provider
    }

    static func drop(_ providers: [NSItemProvider], model: BoardModel, into lane: Lane, before anchor: String? = nil) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(type.identifier) }) else { return false }
        provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
            guard let data, data.count < 512, let id = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor in model.move(id, to: lane, before: anchor) }
        }
        return true
    }
}

#endif
