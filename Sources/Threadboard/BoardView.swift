#if os(macOS)
import AppKit
import SwiftUI
import ThreadboardCore
import UniformTypeIdentifiers

@MainActor
struct BoardView: View {
    @Bindable var model: BoardModel
    @State private var preferences: BoardPreferences
    @State private var appliedQuery: String
    @State private var backlogTargeted = false
    @FocusState private var searchFocused: Bool

    private var page: BoardPage { preferences.page }

    init(model: BoardModel) {
        self.model = model
        let restored = BoardPreferencesStore().load()
        _preferences = State(initialValue: restored)
        _appliedQuery = State(initialValue: restored.query)
    }

    var body: some View {
        let visible = model.visibleChats
        let backlogCount = visible.filter { model.board.lane(for: $0) == .backlog }.count
        let reviewCount = visible.filter { model.board.lane(for: $0) == .review }.count
        VStack(spacing: 0) {
            BoardGlassGroup {
                VStack(spacing: 0) {
                    toolbar(backlogCount: backlogCount, reviewCount: reviewCount)
                    Divider().opacity(0.45)
                    HStack(spacing: 12) {
                        UsageSummaryView()
                        Spacer(minLength: 8)
                        StorageSummaryView(model: model)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 4)
                    filters
                        .padding(.horizontal, 16)
                        .padding(.vertical, 5)
                }
            }
            BoardContent(model: model, preferences: renderedPreferences) { preferences.resetFilters(); appliedQuery = "" }
                .equatable()
        }
        .background { BoardBackdrop() }
        .background { CardShortcutMonitor(model: model, textInputActive: searchFocused) }
        .tint(BoardColors.accent)
        .onChange(of: preferences) { _, value in BoardPreferencesStore().save(value) }
        .onReceive(NotificationCenter.default.publisher(for: .focusThreadboardSearch)) { _ in searchFocused = true }
        .task { await model.runStorage() }
        .task { await model.runRemote() }
        .task(id: preferences.query) {
            let submitted = preferences.query
            do {
                let value = try await SearchDebounce.value(for: submitted)
                guard !Task.isCancelled, preferences.query == submitted else { return }
                appliedQuery = value
            } catch { return }
        }
        .sheet(item: $model.selectedChat) { chat in
            HandoffView(chat: chat)
        }
        .sheet(item: $model.pendingAction) { request in
            ChatActionView(request: request, model: model)
        }
        .alert("Action wasn’t confirmed", isPresented: Binding(
            get: { model.operationProblem != nil }, set: { if !$0 { model.operationProblem = nil } }
        )) {
            Button("OK", role: .cancel) { model.operationProblem = nil }
        } message: {
            Text(model.operationProblem ?? "")
        }
        .alert("Couldn’t open a new chat", isPresented: Binding(
            get: { model.openProblem != nil }, set: { if !$0 { model.openProblem = nil } }
        )) {
            Button("OK", role: .cancel) { model.openProblem = nil }
        } message: {
            Text(model.openProblem ?? "")
        }
    }

    private var renderedPreferences: BoardPreferences {
        var value = preferences
        value.query = appliedQuery
        return value
    }

    private func toolbar(backlogCount: Int, reviewCount: Int) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "rectangle.split.3x1.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(BoardColors.accent)
                    .frame(width: 24, height: 24)
                    .background(BoardColors.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                    .accessibilityHidden(true)
                Text(page == .backlog ? "Backlog" : page == .review ? "In Review" : "Threadboard")
                    .font(.system(size: 13, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            .fixedSize()
            pageControl(reviewCount: reviewCount)
            Spacer(minLength: 8)
            Button { model.undo() } label: {
                HStack(spacing: 6) {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                    if model.board.undoCount > 0 {
                        Text(model.board.undoCount.formatted())
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    }
                }
            }
            .buttonStyle(ToolbarButtonStyle(compact: true))
            .disabled(model.board.undoCount == 0)
            .accessibilityLabel(model.undoTitle)
            .help("\(model.undoTitle) (⌘Z). Keeps the last five board actions, including Clear All, even after reopening.")
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search chats", text: $preferences.query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .accessibilityLabel("Search chats")
                    .help("Search titles, folders and local conversation text. Remote SSH cards support title/folder search, not remote message-content search. Use quotes for a phrase.")
                    .onExitCommand { clearSearch(); searchFocused = false }
                if preferences.query.isEmpty {
                    Text("⌘F").font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                } else {
                    Button { clearSearch(); searchFocused = true } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 10)
            .frame(width: 200, height: 28)
            .boardGlass()
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(
                searchFocused ? BoardColors.accent.opacity(0.65) : BoardColors.line, lineWidth: 1
            ))
            Button {
                preferences.page = page == .backlog ? .board : .backlog
            } label: {
                HStack(spacing: 6) {
                    Label("Backlog", systemImage: "tray")
                    if backlogCount > 0 {
                        Text(backlogCount.formatted()).font(.system(size: 10, weight: .semibold, design: .monospaced))
                    }
                }
            }
            .buttonStyle(ToolbarButtonStyle(selected: page == .backlog || backlogTargeted, compact: true))
            .help("Show parked and archived chats. You can drop a card here.")
            .onDrop(of: [CardDrag.type], isTargeted: $backlogTargeted) { CardDrag.drop($0, model: model, into: .backlog) }

            Menu {
                ForEach(ChatSource.allCases, id: \.self) { source in
                    Button { model.create(source) } label: { Label("New \(source.name) chat", systemImage: source.symbol) }
                }
            } label: {
                Label("New Chat", systemImage: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 9)
                    .frame(height: 28)
                    .foregroundStyle(.white)
                    .background(BoardColors.action.gradient, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.2), lineWidth: 1))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    private func pageControl(reviewCount: Int) -> some View {
        Group {
            if page == .board {
                Button { preferences.page = .review } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "eye")
                        Text("\(reviewCount.formatted()) to review")
                        Image(systemName: "arrow.right")
                            .font(.system(size: 9, weight: .semibold))
                            .accessibilityHidden(true)
                    }
                }
                .buttonStyle(ToolbarButtonStyle(selected: true, compact: true))
                .help("Show all chats waiting for review")
            } else {
                Button { preferences.page = .board } label: { Label("Board", systemImage: "arrow.left") }
                    .buttonStyle(ToolbarButtonStyle(compact: true))
            }
        }
        .fixedSize()
    }

    private var filters: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                datePills
                providerPills
                surfacePills
                locationPills
                RefreshButton(model: model)
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    datePills
                    providerPills
                    Spacer(minLength: 0)
                    RefreshButton(model: model)
                }
                ScrollView(.horizontal) {
                    HStack(spacing: 8) { surfacePills; locationPills }
                        .fixedSize(horizontal: true, vertical: false)
                }
                .scrollIndicators(.hidden)
                .frame(height: 28)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var datePills: some View {
        filterGroup {
            ForEach(DateFilter.allCases, id: \.self) { item in
                filterPill(item.title, selected: preferences.dateFilter == item) { preferences.dateFilter = item }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Date filter")
    }

    private var providerPills: some View {
        filterGroup {
            filterPill("All apps", symbol: "square.stack", selected: preferences.source == nil) { preferences.source = nil }
            ForEach([ChatSource.claude, .codex], id: \.self) { item in
                filterPill(item.name, symbol: item.symbol, selected: preferences.source == item) { preferences.source = item }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Provider filter")
    }

    private var surfacePills: some View {
        filterGroup {
            ForEach(SurfaceFilter.allCases, id: \.self) { item in
                filterPill(item.title, selected: preferences.surfaceFilter == item) { preferences.surfaceFilter = item }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Session interface filter")
        .help("App includes desktop and IDE sessions. Terminal includes CLI-only sessions. Unknown means no interface was recorded.")
    }

    private var locationPills: some View {
        filterGroup {
            ForEach(LocationFilter.allCases, id: \.self) { item in
                filterPill(item.title, selected: preferences.locationFilter == item) { preferences.locationFilter = item }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Session location filter")
        .help("Remote includes SSH. Location uses provider metadata, not host names mentioned in messages. Unknown means no location was recorded.")
    }

    private func filterGroup<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 3) { content() }
            .padding(2)
            .background(BoardColors.well, in: RoundedRectangle(cornerRadius: 10))
    }

    private func filterPill(_ title: String, symbol: String? = nil, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if let symbol { Label(title, systemImage: symbol) }
            else { Text(title) }
        }
        .buttonStyle(FilterButtonStyle(selected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .fixedSize()
    }

    private func clearSearch() {
        preferences.query = ""
        appliedQuery = ""
    }
}

@MainActor
private struct BoardContent: View, Equatable {
    let model: BoardModel
    let preferences: BoardPreferences
    let resetFilters: () -> Void
    @State private var fullSearchResults: [String: Int] = [:]
    @State private var isSearchingHistory = false
    @State private var searchedQuery = ""

    nonisolated static func == (left: Self, right: Self) -> Bool {
        left.model === right.model && left.preferences == right.preferences
    }

    var body: some View {
        let query = preferences.query
        let search = ChatSearch(query)
        let visible = model.visibleChats
        let eligible = visible.filter { preferences.includes($0, activityDate: model.board.date(for: $0)) }
        let matches = eligible.filter { chat in
            search.score(for: chat) != nil || (searchedQuery == query && fullSearchResults[chat.id] != nil)
        }
        let lanes = lanes(for: search)
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                if model.isPreparingAction { notice("Checking the selected chat and worktree…") }
                if let message = model.operationMessage { notice(message) }
                if let message = model.storageProblem { notice(message) }
                if !model.remoteProblems.isEmpty { notice(model.remoteProblems.values.sorted().joined(separator: " ")) }
                if !model.unreadableSources.isEmpty {
                    let names = model.unreadableSources.map(\.name).sorted().joined(separator: " and ")
                    notice("Some \(names) chats couldn’t be read. Use Refresh to try again.")
                }
                if visible.isEmpty && !model.hasLoaded {
                    placeholder("Looking for local chats…", "arrow.trianglehead.clockwise")
                } else if model.chats.isEmpty {
                    placeholder("No local chats yet", "bubble.left.and.bubble.right", detail: "Start a chat in Codex or Claude Code. It will show up here automatically.")
                } else if matches.isEmpty && !search.isEmpty && (isSearchingHistory || searchedQuery != query) {
                    placeholder("Searching conversation history…", "magnifyingglass")
                } else if matches.isEmpty {
                    placeholder("No matching chats", "magnifyingglass", detail: "Try a different search or clear the filters.", reset: true)
                } else {
                    board(lanes, matches: matches)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer(count: matches.filter { lanes.contains(model.board.lane(for: $0)) }.count)
        }
        .task(id: HistoryRequest(
            query: query, source: preferences.source, date: preferences.dateFilter,
            surface: preferences.surfaceFilter, location: preferences.locationFilter, hasLoaded: model.hasLoaded
        )) {
            let submitted = query
            searchedQuery = submitted
            fullSearchResults = [:]
            isSearchingHistory = !search.isEmpty && !eligible.isEmpty
            guard isSearchingHistory else { return }
            let matches = await model.searchHistory(eligible, query: search)
            guard !Task.isCancelled else { return }
            fullSearchResults = matches
            isSearchingHistory = false
        }
    }

    private func board(_ lanes: [Lane], matches: [Chat]) -> some View {
        GeometryReader { bounds in
            let available = (bounds.size.width - 12 * CGFloat(lanes.count - 1)) / CGFloat(lanes.count)
            let width = lanes.count == 1 ? min(available, 480) : max(available, 188)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(lanes, id: \.self) { lane in
                        let cards = model.board.ordered(matches, in: lane)
                        BoardColumn(
                            lane: lane, chats: cards, model: model,
                            drop: { providers, anchor in drop(providers, into: lane, before: anchor) }
                        )
                        .frame(width: width, height: max(bounds.size.height - 3, 0))
                    }
                }
            }
        }
    }

    private func lanes(for search: ChatSearch) -> [Lane] {
        switch preferences.page {
        case .review: [.review]
        case .backlog: [.backlog]
        case .board: search.isEmpty ? Lane.allCases.filter { $0 != .backlog } : Lane.allCases
        }
    }

    private func drop(_ providers: [NSItemProvider], into lane: Lane, before anchor: String? = nil) -> Bool {
        CardDrag.drop(providers, model: model, into: lane, before: anchor)
    }

    private func placeholder(_ title: String, _ symbol: String, detail: String? = nil, reset: Bool = false) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 24, weight: .regular))
                .foregroundStyle(BoardColors.accent)
                .accessibilityHidden(true)
            Text(title).font(.system(size: 15, weight: .semibold))
            if let detail { Text(detail).font(.system(size: 12)).foregroundStyle(.secondary) }
            if reset {
                Button("Clear filters", action: resetFilters)
                    .buttonStyle(ToolbarButtonStyle())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(BoardColors.well, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(BoardColors.line, lineWidth: 1))
    }

    private func notice(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.circle")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func footer(count: Int) -> some View {
        HStack {
            Label("On-device search", systemImage: "lock")
                .help("Conversation search runs on this Mac, including locally indexed remote sessions.")
            Text("·").accessibilityHidden(true)
            Text(count == 1 ? "1 chat" : "\(count.formatted()) chats")
                .monospacedDigit()
            Text(model.connectedRemoteHosts.isEmpty ? "· Mac only" : "· Mac + \(model.connectedRemoteHosts.count) remote host(s)")
                .help("Remote Codex metadata comes from configured, trusted SSH readers. Remote history-content search and disk measurement aren’t included.")
            Spacer()
            RefreshStatus(model: model, searching: isSearchingHistory)
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 24)
        .frame(height: 29)
    }
}

@MainActor
private struct RefreshButton: View {
    let model: BoardModel

    var body: some View {
        Button { Task { await model.refresh() } } label: {
            Label("Refresh", systemImage: "arrow.clockwise")
        }
        .buttonStyle(ToolbarButtonStyle(compact: true))
        .disabled(model.isRefreshing)
        .help("Refresh chats now (⌘R)")
    }
}

@MainActor
private struct RefreshStatus: View {
    let model: BoardModel
    let searching: Bool

    var body: some View {
        Text(searching ? "Searching older messages…" : model.isRefreshing ? "Refreshing…" : "Refreshes automatically")
    }
}

private struct HistoryRequest: Equatable {
    let query: String
    let source: ChatSource?
    let date: DateFilter
    let surface: SurfaceFilter
    let location: LocationFilter
    let hasLoaded: Bool
}

#endif
