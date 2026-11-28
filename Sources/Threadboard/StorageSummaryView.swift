#if os(macOS)
import SwiftUI
import ThreadboardCore

@MainActor
struct StorageSummaryView: View {
    let model: BoardModel
    @State private var showingDetails = false

    var body: some View {
        Button { showingDetails.toggle() } label: {
            HStack(spacing: 6) {
                Label("Local disk", systemImage: "internaldrive")
                Text("\(model.disk.allLocal?.label ?? "Calculating…")\(model.disk.allLocal?.partial == true ? "*" : "")")
                    .monospacedDigit()
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .font(.system(size: 11))
            .padding(.horizontal, 8)
            .frame(height: 26)
            .boardGlass()
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityHint("Show disk totals by provider, worktrees and chat data")
        .help("Approximate local disk usage. Click for provider, worktree and chat-data totals, refresh and estimate details.")
        .popover(isPresented: $showingDetails, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("Local disk", systemImage: "internaldrive")
                        .font(.system(size: 12, weight: .semibold))
                    Spacer()
                    refresh
                }
                VStack(alignment: .leading, spacing: 8) { values }
                    .font(.system(size: 12))
                Text("Approximate allocated storage for known local chat files, shared Codex indexes, referenced linked worktrees, and discovered Codex/Claude managed worktrees—including cleared and archived chats. Chat files refresh about every 10 minutes; directory estimates and managed-worktree discovery are cached up to an hour. Shared paths count once in All local; provider subtotals can overlap. Unmanaged orphan worktrees, cloud/SSH-only files, provider caches and APFS snapshots/clones aren’t fully accounted for. Partial or unreadable scans may underestimate; * marks partial totals. Clearing cards doesn’t free disk space.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(width: 380)
        }
    }

    @ViewBuilder private var values: some View {
        value("All local", model.disk.allLocal)
        value("Worktrees", model.disk.worktrees)
        value("Chat data", model.disk.chatData)
        value("Codex", model.disk.codex)
        value("Claude Code", model.disk.claude)
    }

    private func value(_ label: String, _ estimate: DiskEstimate?) -> some View {
        Text("\(label): \(estimate?.label ?? "Calculating…")\(estimate?.partial == true ? "*" : "")")
            .monospacedDigit()
            .lineLimit(1)
            .accessibilityLabel("\(label), \(estimate?.label ?? "not yet measured")\(estimate?.partial == true ? ", partial estimate" : "")")
    }

    private var refresh: some View {
        Button { Task { await model.refreshStorage(force: true) } } label: {
            Image(systemName: "arrow.clockwise").frame(width: 24, height: 22)
        }
        .buttonStyle(.plain)
        .disabled(model.isRefreshingStorage || !model.hasLoaded)
        .accessibilityLabel("Refresh disk estimates")
        .help("Refresh approximate disk usage. Deep scans run off the UI thread with time and entry limits. An asterisk marks a partial estimate.")
    }
}
#endif
