import CoreFoundation
import Foundation

public struct ProviderUsage: Equatable, Sendable {
    public let source: ChatSource
    public let weeklyUsedPercent: Double?
    public let weeklyReset: Date?
    public let availableResets: Int?
    public let checkedAt: Date?
    public let problem: String?

    public init(
        source: ChatSource, weeklyUsedPercent: Double? = nil, weeklyReset: Date? = nil,
        availableResets: Int? = nil, checkedAt: Date? = nil, problem: String? = nil
    ) {
        self.source = source
        self.weeklyUsedPercent = weeklyUsedPercent
        self.weeklyReset = weeklyReset
        self.availableResets = availableResets
        self.checkedAt = checkedAt
        self.problem = problem
    }

    public var hasValues: Bool {
        weeklyUsedPercent != nil || weeklyReset != nil || availableResets != nil
    }

    public func weeklyExpired(now: Date) -> Bool {
        weeklyReset.map { $0 <= now } ?? false
    }

    public func isStale(now: Date) -> Bool {
        weeklyExpired(now: now) || checkedAt.map { now.timeIntervalSince($0) > 15 * 60 } == true
    }

    static func unavailable(_ source: ChatSource) -> Self {
        Self(source: source, checkedAt: Date(), problem: "Usage wasn’t returned. Check the local CLI’s installation, sign-in, or connectivity.")
    }

    static func codex(_ result: Record, now: Date = Date()) -> Self {
        let buckets = result["rateLimitsByLimitId"] as? [String: Record]
        let legacy = result["rateLimits"] as? Record
        let bucket = buckets?["codex"] ?? legacy.flatMap { row in
            row["limitId"] as? String == nil || row["limitId"] as? String == "codex" ? row : nil
        }
        let windows = [bucket?["primary"], bucket?["secondary"]].compactMap { $0 as? Record }
        let weekly = windows.first { number($0["windowDurationMins"]) == 7 * 24 * 60 }
        let resetCredits = result["rateLimitResetCredits"] as? Record
        let count = number(resetCredits?["availableCount"]).flatMap { value -> Int? in
            guard value >= 0, value < Double(Int.max), value.rounded(.towardZero) == value else { return nil }
            return Int(value)
        }
        let percent = percentage(weekly?["usedPercent"])
        return Self(
            source: .codex, weeklyUsedPercent: percent, weeklyReset: timestamp(weekly?["resetsAt"]),
            availableResets: count, checkedAt: now,
            problem: percent == nil && count == nil ? "This Codex account didn’t expose a weekly window or reset inventory." : nil
        )
    }

    static func claude(_ result: Record, now: Date = Date()) -> Self {
        let limits = result["rate_limits"] as? Record
        let rows = limits?["limits"] as? [Record] ?? []
        let weekly = rows.first { $0["kind"] as? String == "weekly_all" }
        let sevenDay = limits?["seven_day"] as? Record
        let percent = percentage(weekly?["percent"])
            ?? percentage(sevenDay?["used_percentage"])
            ?? percentage(sevenDay?["percent"])
        let reset = timestamp(weekly?["resets_at"]) ?? timestamp(sevenDay?["resets_at"])
        return Self(
            source: .claude, weeklyUsedPercent: percent, weeklyReset: reset, checkedAt: now,
            problem: percent == nil ? "Claude Code didn’t expose weekly usage for this login. Check Claude’s Usage settings." : nil
        )
    }

    private static func number(_ value: Any?) -> Double? {
        guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              value.doubleValue.isFinite else { return nil }
        return value.doubleValue
    }

    private static func percentage(_ value: Any?) -> Double? {
        number(value).map { min(100, max(0, $0)) }
    }
}
