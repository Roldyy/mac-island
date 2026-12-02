import Foundation
import IslandKit
import IslandUI

/// What the closed island shows for the plan limits. Pure.
enum AgentsRestingActivity {
    static let id = "agents.resting"
    static let source = "agents"

    /// nil when the focused limit has no percentage: nothing is shown rather than a guess.
    static func activity(limits: LimitsState, focus: AgentsLimitFocus, display: AgentsLimitDisplay) -> IslandActivity? {
        guard let row = limits.focused(focus), let used = row.usedPercent, let fill = row.fill(display) else { return nil }
        let status: IslandStatus = used >= 90 ? .danger : used >= 75 ? .warning : .neutral
        return IslandActivity(
            id: id, source: source, priority: .ambient,
            leading: CompactItem(symbol: "gauge", text: UsageFormat.percent(fill), status: status, progress: fill))
    }
}

extension AgentsRestingActivity {
    /// What the closed island shows for Claude at rest, whatever the "show the limit" setting says (the
    /// Limites channel switch decides). The week comes from the plan reading; the session only when its row
    /// holds a percentage (a reading older than the 5 h window leaves it nil, so it is never shown as live).
    /// A pending or missing reading gives a reading without numbers: the island then draws nothing for it.
    /// MIS_0127: an account reading dates the numbers by when it was received; `blockedUntil` (a full window and
    /// no credit left) replaces the session percentage with "Limite · 19:30".
    static func reading(limits: LimitsState, sample: PlanLimitSample?, display: AgentsLimitDisplay,
                        now: Date, blockedUntil: Date? = nil) -> ClaudeRestReading {
        func used(_ kind: LimitRow.Kind) -> Double? {
            limits.rows.first { $0.kind == kind }?.usedPercent.map { Double($0) / 100 }
        }
        let age = limits.source == .account
            ? limits.updated.map { now.timeIntervalSince($0) }
            : sample.map { now.timeIntervalSince($0.date) }
        let block = blockedUntil.map { ClaudeRestBlock(text: blockText(until: $0, now: now), label: blockLabel(until: $0, now: now)) }
        return ClaudeRestReading.make(
            weekUsed: used(.weekly), sessionUsed: used(.session), showLeft: display == .remaining,
            age: age, block: block)
    }

    /// "Limite · 19:30" today, "Limite · dim. 04:00" on another day.
    static func blockText(until end: Date, now: Date) -> String {
        "Limite · " + ([weekday(end, now: now, wide: false), UsageFormat.clock(end)].compactMap { $0 }.joined(separator: " "))
    }

    /// Spoken by VoiceOver: "limite atteinte, renouvellement à 19:30" (or "dimanche à 04:00").
    static func blockLabel(until end: Date, now: Date) -> String {
        "limite atteinte, renouvellement " + ([weekday(end, now: now, wide: true), "à " + UsageFormat.clock(end)]
            .compactMap { $0 }.joined(separator: " "))
    }

    /// The renewal's weekday, nil when it is today.
    private static func weekday(_ end: Date, now: Date, wide: Bool) -> String? {
        let calendar = UsageFormat.calendar
        guard !calendar.isDate(end, inSameDayAs: now) else { return nil }
        return Date.FormatStyle(locale: UsageFormat.locale, calendar: calendar, timeZone: calendar.timeZone)
            .weekday(wide ? .wide : .abbreviated).format(end)
    }
}

@MainActor
protocol AgentsAmbientPosting {
    func setClaudeRest(_ reading: ClaudeRestReading?)
    /// The closed island shows Claude's limits: only then is the account asked in the background.
    func showsClaudeLimits() -> Bool
}

extension AgentsAmbientPosting {
    func showsClaudeLimits() -> Bool { true }
}

extension AmbientCenter: AgentsAmbientPosting {
    func showsClaudeLimits() -> Bool { demand.wants(AmbientChannel.limits) }
}

@MainActor
protocol AgentsActivityPosting {
    func post(_ activity: IslandActivity)
    func withdraw(id: String)
}

extension ActivityCenter: AgentsActivityPosting {
    func post(_ activity: IslandActivity) { post(activity, expiresAfter: nil) }
}

/// Keeps the ambient limit activity current while the app runs: reads only the small limits file, never
/// the logs, so a minute-by-minute refresh stays cheap.
@MainActor
final class AgentsRestingController {
    private let settings: AgentsSettings
    private let limitSource: PlanLimitSource
    private let poster: any AgentsActivityPosting
    private let ambient: (any AgentsAmbientPosting)?
    private let interval: Duration
    private let clock: @Sendable () -> Date
    private let account: AgentsAccountPoller?
    private var loop: Task<Void, Never>?

    /// `ambient` is the closed island's center (the shared one when nil), which draws Claude at rest; a test may
    /// pass a recorder. `account` (MIS_0127) is asked every 5 min while the island shows Claude's limits.
    init(settings: AgentsSettings, limitSource: PlanLimitSource = PlanLimitSource(),
         poster: any AgentsActivityPosting, ambient: (any AgentsAmbientPosting)? = nil,
         interval: Duration = .seconds(60), clock: @escaping @Sendable () -> Date = { Date() },
         account: AgentsAccountPoller? = nil) {
        self.settings = settings
        self.limitSource = limitSource
        self.poster = poster
        self.ambient = ambient ?? AmbientCenter.shared
        self.interval = interval
        self.clock = clock
        self.account = account
    }

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refresh()
                try? await Task.sleep(for: self.interval)
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        poster.withdraw(id: AgentsRestingActivity.id)
        ambient?.setClaudeRest(nil)
    }

    func refresh() async {
        let source = limitSource
        let sample = await Task.detached(priority: .utility) { source.load() }.value
        guard !Task.isCancelled else { return }
        if ambient?.showsClaudeLimits() == true, let read = account?.refreshIfDue(pageVisible: false) {
            await read.value
            guard !Task.isCancelled else { return }
        }
        let now = clock()
        let limits = LimitsState.resolve(sample: sample, block: nil, blockKnown: false, weekTokens: 0, now: now)
            .merged(account: account?.latest, now: now)
        // The closed island's Claude indicator does not depend on the legacy "show the limit" setting.
        ambient?.setClaudeRest(AgentsRestingActivity.reading(limits: limits, sample: sample, display: settings.limitDisplay,
                                                             now: now, blockedUntil: account?.blockedUntil(now: now)))
        guard settings.showsLimitWhenClosed else {
            poster.withdraw(id: AgentsRestingActivity.id)
            return
        }
        if let activity = AgentsRestingActivity.activity(limits: limits, focus: settings.limitFocus, display: settings.limitDisplay) {
            poster.post(activity)
        } else {
            poster.withdraw(id: AgentsRestingActivity.id)
        }
    }
}
