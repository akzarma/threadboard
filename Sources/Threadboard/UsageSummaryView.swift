#if os(macOS)
import Observation
import SwiftUI
import ThreadboardCore

@MainActor
@Observable
private final class UsageModel {
    private(set) var codex = ProviderUsage(source: .codex)
    private(set) var claude = ProviderUsage(source: .claude)
    private(set) var isRefreshing = false
    @ObservationIgnored private let reader = UsageReader()

    func run() async {
        while !Task.isCancelled {
            await refresh()
            do { try await Task.sleep(for: .seconds(300)) }
            catch { return }
        }
    }

    func refresh() async {
        guard !isRefreshing, !Task.isCancelled else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let reader = reader
        await withTaskGroup(of: ProviderUsage.self) { group in
            for source in ChatSource.allCases { group.addTask { await reader.read(source) } }
            for await usage in group {
                guard !Task.isCancelled else { group.cancelAll(); return }
                if usage.source == .codex { codex = usage }
                else { claude = usage }
            }
        }
    }
}

@MainActor
struct UsageSummaryView: View {
    @State private var model = UsageModel()

    var body: some View {
        HStack(spacing: 8) {
            UsageCard(usage: model.claude)
            UsageCard(usage: model.codex)
            Button { Task { await model.refresh() } } label: {
                Image(systemName: "arrow.clockwise")
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .disabled(model.isRefreshing)
            .accessibilityLabel("Refresh account usage")
            .help("Usage refreshes every 5 minutes. Read-only: never consumes a reset or buys credits.")
        }
        .fixedSize(horizontal: true, vertical: false)
        .task { await model.run() }
    }
}

private struct UsageCard: View {
    let usage: ProviderUsage
    @State private var showingDetails = false

    var body: some View {
        TimelineView(.everyMinute) { context in
            let now = context.date
            Button { showingDetails.toggle() } label: {
                HStack(spacing: 6) {
                    Label(usage.source.name, systemImage: usage.source.symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(usage.source.color)
                    Text("\(percent(now: now)) weekly")
                        .font(.system(size: 11))
                        .monospacedDigit()
                    if usage.isStale(now: now) {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .frame(height: 26)
                .boardGlass()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(usage.source.name) weekly usage, \(percent(now: now)), \(status(now: now))")
            .accessibilityHint("Show weekly reset and available reset details")
            .help("\(status(now: now)). Next weekly reset: \(reset(now: now)). Click for usage and available reset details.")
            .popover(isPresented: $showingDetails, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label(usage.source.name, systemImage: usage.source.symbol)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(usage.source.color)
                        Spacer()
                        Text(status(now: now)).font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    HStack(alignment: .top, spacing: 16) {
                        metric("Weekly used", value: percent(now: now))
                        Spacer(minLength: 0)
                        metric("Next weekly reset", value: reset(now: now))
                        Spacer(minLength: 0)
                        metric("Available resets", value: usage.availableResets.map(String.init) ?? "Unavailable")
                    }
                    Text(details(now: now))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .frame(width: 450)
            }
        }
    }

    private func metric(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 9)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 12, weight: .medium)).monospacedDigit()
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    private func percent(now: Date) -> String {
        guard !usage.weeklyExpired(now: now), let percent = usage.weeklyUsedPercent else { return "Unavailable" }
        return percent.formatted(.number.precision(.fractionLength(0...1))) + "%"
    }

    private func reset(now: Date) -> String {
        guard let date = usage.weeklyReset else { return "Unavailable" }
        guard date > now else { return "Awaiting update" }
        return date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    private func status(now: Date) -> String {
        guard let checked = usage.checkedAt else { return "Checking…" }
        if usage.isStale(now: now) { return "Stale · awaiting refresh" }
        if !usage.hasValues { return "Unavailable" }
        return "Checked \(ChatRecency.label(since: checked, now: now))"
    }

    private func details(now: Date) -> String {
        var lines = [
            "Uses the account signed in to the local \(usage.source.name) CLI. Weekly usage is the account allowance, not context-window usage.",
            "Read-only. Threadboard never consumes resets or purchases credits.",
        ]
        if let problem = usage.problem { lines.append(problem) }
        if let date = usage.weeklyReset {
            lines.append("Weekly reset: \(date.formatted(date: .complete, time: .shortened)).")
        }
        if usage.source == .claude { lines.append("Available reset inventory isn’t provided through this Claude usage adapter; check Claude Settings → Usage.") }
        if usage.isStale(now: now) { lines.append("These values may be out of date. An expired weekly percentage is hidden until refreshed.") }
        return lines.joined(separator: "\n")
    }
}
#endif
