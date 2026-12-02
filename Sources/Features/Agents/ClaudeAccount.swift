import Foundation
import Observation

/// MIS_0127: the account's plan limits and extra-usage credit as Claude Code's `get_usage` answers them, the same
/// figures as its `/usage` screen. This target never asks for them itself: the host gives it a reader (PortKit's
/// bridge, which starts the local `claude` CLI). Every field is optional: the request is internal to the CLI and
/// its shape can change, and a missing figure is shown as missing, never guessed.
public struct ClaudeAccountReading: Equatable, Sendable {
    public struct Window: Equatable, Sendable {
        /// 0...100 of the window used, as `/usage` shows it. The account rounds it up (18.6 -> 19).
        public var usedPercent: Double
        public var resetsAt: Date?
        /// The unrounded share (`utilization_precise`) when the account gives it: a block is decided on it.
        public var precisePercent: Double?

        public init(usedPercent: Double, resetsAt: Date?, precisePercent: Double? = nil) {
            self.usedPercent = usedPercent
            self.resetsAt = resetsAt
            self.precisePercent = precisePercent
        }

        /// Nothing left in this window.
        public var isFull: Bool { (precisePercent ?? usedPercent) >= 100 }
    }

    /// The monthly extra-usage credit. Amounts are in minor units (`decimalPlaces` 2: cents).
    public struct Extra: Equatable, Sendable {
        public var isEnabled: Bool
        public var limitMinor: Double?
        public var usedMinor: Double?
        /// 0...100.
        public var utilization: Double?
        public var currency: String?
        public var decimalPlaces: Int?
        /// As the account says it. Seen false at 100 % (2026-12-02): `isUsedUp` does not rely on it alone.
        public var spendLimitReached: Bool
        /// Why the credit is off, as the account words it ("org_spend_cap_reached").
        public var disabledReason: String?

        public init(isEnabled: Bool, limitMinor: Double?, usedMinor: Double?, utilization: Double?, currency: String?,
                    decimalPlaces: Int?, spendLimitReached: Bool, disabledReason: String? = nil) {
            self.isEnabled = isEnabled
            self.limitMinor = limitMinor
            self.usedMinor = usedMinor
            self.utilization = utilization
            self.currency = currency
            self.decimalPlaces = decimalPlaces
            self.spendLimitReached = spendLimitReached
            self.disabledReason = disabledReason
        }

        /// Nothing left to spend: the flag, else the amounts, else the share (which may be rounded up, so it
        /// decides only without amounts).
        public var isUsedUp: Bool {
            if spendLimitReached { return true }
            if let limitMinor, limitMinor > 0, let usedMinor { return usedMinor >= limitMinor }
            return (utilization ?? 0) >= 100
        }

        /// The credit can still carry work past a full window.
        public var isUsable: Bool { isEnabled && !isUsedUp }
    }

    public var fiveHour: Window?
    public var sevenDay: Window?
    public var extra: Extra?
    /// When the figures were taken: the account's answer, or the saved copy Claude Code answered from.
    public var receivedAt: Date
    /// Claude Code answered from the copy it saved (it did not reach the account, or reused a copy under a
    /// minute old) instead of asking: its saved-copy time predates the request, or the answer has no per-model
    /// rows. Shown with that caveat, never dropped, and it never decides a block.
    public var isCached: Bool

    public init(fiveHour: Window?, sevenDay: Window?, extra: Extra?, receivedAt: Date, isCached: Bool) {
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
        self.extra = extra
        self.receivedAt = receivedAt
        self.isCached = isCached
    }

    /// Reads a `get_usage` answer (the `response` object of its control response). nil when the account has no
    /// plan limits (API key, signed out) or the answer holds no window at all.
    public static func parse(_ response: [String: Any], receivedAt: Date) -> ClaudeAccountReading? {
        guard response["rate_limits_available"] as? Bool == true,
              let limits = response["rate_limits"] as? [String: Any] else { return nil }
        func window(_ key: String) -> Window? {
            guard let raw = limits[key] as? [String: Any], let percent = number(raw["utilization"]) else { return nil }
            return Window(usedPercent: min(100, max(0, percent)), resetsAt: (raw["resets_at"] as? String).flatMap(date),
                          precisePercent: number(raw["utilization_precise"]).map { min(100, max(0, $0)) })
        }
        let fiveHour = window("five_hour"), sevenDay = window("seven_day")
        guard fiveHour != nil || sevenDay != nil else { return nil }
        var extra: Extra?
        if let raw = limits["extra_usage"] as? [String: Any] {
            extra = Extra(isEnabled: raw["is_enabled"] as? Bool ?? false,
                          limitMinor: number(raw["monthly_limit"]), usedMinor: number(raw["used_credits"]),
                          utilization: number(raw["utilization"]), currency: raw["currency"] as? String,
                          decimalPlaces: number(raw["decimal_places"]).map { Int(min(max($0, 0), 6)) },
                          spendLimitReached: raw["spend_limit_reached"] as? Bool ?? false,
                          disabledReason: raw["disabled_reason"] as? String)
        }
        return ClaudeAccountReading(fiveHour: fiveHour, sevenDay: sevenDay, extra: extra, receivedAt: receivedAt,
                                    isCached: limits["model_scoped"] == nil)
    }

    /// The bridge's reading: `askedAt` is when the request started, `savedAt` when Claude Code last saved the
    /// account's answer (`cachedUsageUtilization.fetchedAtMs`), read once it has exited. A copy saved more than
    /// `reuse` before the request was answered in place of the account: dated by it and marked cached. Without a
    /// saved time the answer cannot be told fresh, so it is marked cached too.
    public static func parse(_ response: [String: Any], askedAt: Date, savedAt: Date?, now: Date,
                             reuse: TimeInterval = 60) -> ClaudeAccountReading? {
        guard var reading = parse(response, receivedAt: min(now, savedAt ?? now)) else { return nil }
        let fromCopy = savedAt.map { askedAt.timeIntervalSince($0) > reuse } ?? true
        reading.isCached = reading.isCached || fromCopy
        return reading
    }

    private static func number(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
        return n.doubleValue
    }

    /// "2026-12-03T00:00:00.119161+00:00". The fraction is dropped: the formatter reads at most milliseconds,
    /// and a renewal time needs no more than the second.
    static func date(_ text: String) -> Date? {
        let trimmed = text.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: trimmed)
    }
}

/// Reads the account once. The host provides it (`AgentsFeature.accountReader`); nil means no reading.
public protocol ClaudeAccountReader: Sendable {
    func read() async -> ClaudeAccountReading?
}

/// Until when Claude cannot work: a full window (session or week) while the extra credit is off or used up.
/// Pure. A cached answer never blocks: a wrong "Limite" on the island costs more than a missing one.
enum ClaudeAccountBlock {
    static func until(_ reading: ClaudeAccountReading?, now: Date) -> Date? {
        guard let reading, !reading.isCached, reading.extra?.isUsable != true else { return nil }
        return [reading.fiveHour, reading.sevenDay]
            .compactMap { window -> Date? in
                guard let window, window.isFull, let end = window.resetsAt, end > now else { return nil }
                return end
            }
            .max()
    }
}

/// When the account is asked again. Pure.
struct AccountSchedule: Equatable, Sendable {
    /// While the page shows.
    static let pageInterval: TimeInterval = 60
    /// While only the closed island shows Claude, and the first wait after a failure.
    static let backgroundInterval: TimeInterval = 5 * 60
    static let longestWait: TimeInterval = 30 * 60

    var lastAttempt: Date?
    /// Failed reads in a row.
    var failures = 0

    /// During a block: every 30 min, every 5 min while the page shows (a cap raised meanwhile lifts the block
    /// before the window renews). After a failure the wait doubles, page or not.
    func isDue(now: Date, pageVisible: Bool, blockedUntil: Date?) -> Bool {
        guard let lastAttempt else { return true }
        let blocked = blockedUntil.map { $0 > now } ?? false
        let wait: TimeInterval
        if failures > 0 {
            wait = min(Self.longestWait, Self.backgroundInterval * pow(2, Double(min(failures, 8) - 1)))
        } else if blocked {
            wait = pageVisible ? Self.backgroundInterval : Self.longestWait
        } else {
            wait = pageVisible ? Self.pageInterval : Self.backgroundInterval
        }
        return now.timeIntervalSince(lastAttempt) >= wait
    }
}

/// One account read at a time for the page and the closed island, on `AccountSchedule`. Keeps the newest
/// reading: a failed read changes nothing on screen, and an answer from Claude Code's saved copy is kept (it is
/// labelled) but backs off like a failure, so an unreachable account is not asked every minute.
@MainActor @Observable
final class AgentsAccountPoller {
    static let shared = AgentsAccountPoller(reader: { AgentsFeature.accountReader })

    private(set) var latest: ClaudeAccountReading?

    @ObservationIgnored private(set) var schedule = AccountSchedule()
    @ObservationIgnored private var inFlight: Task<Void, Never>?
    @ObservationIgnored private let reader: @MainActor () -> (any ClaudeAccountReader)?
    @ObservationIgnored private let clock: @Sendable () -> Date

    init(reader: @escaping @MainActor () -> (any ClaudeAccountReader)?, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.reader = reader
        self.clock = clock
    }

    func blockedUntil(now: Date) -> Date? { ClaudeAccountBlock.until(latest, now: now) }

    /// Starts a read when one is due and none runs. The task is returned so a caller can wait for the answer.
    @discardableResult
    func refreshIfDue(pageVisible: Bool) -> Task<Void, Never>? {
        guard inFlight == nil, let reader = reader() else { return nil }
        let now = clock()
        guard schedule.isDue(now: now, pageVisible: pageVisible, blockedUntil: blockedUntil(now: now)) else { return nil }
        schedule.lastAttempt = now
        let task = Task { [weak self] in
            let reading = await reader.read()
            guard let self else { return }
            if let reading, reading.receivedAt >= (self.latest?.receivedAt ?? .distantPast) {
                self.latest = reading
            }
            if let reading, !reading.isCached {
                self.schedule.failures = 0
            } else {
                self.schedule.failures += 1
            }
            self.inFlight = nil
        }
        inFlight = task
        return task
    }
}
