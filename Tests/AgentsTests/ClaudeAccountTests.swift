import Foundation
import Testing
@testable import AgentsFeature

/// MIS_0127: the live account reading (Claude Code's `get_usage`) on the Agents page and the closed island.
/// The fixture is the shape of a real answer of 2026-12-02 (CLI 2.1.319), with no account id in it.
struct ClaudeAccountTests {
    static let received = Date(timeIntervalSince1970: 1_796_238_870)   // 2026-12-02 19:14:30 UTC
    static let sessionEnd = Date(timeIntervalSince1970: 1_796_256_000) // 2026-12-03 00:00:00 UTC
    static let weekEnd = Date(timeIntervalSince1970: 1_796_526_000)    // 2026-12-06 03:00:00 UTC

    static func response(session: Double = 2, sessionPrecise: Double? = nil, week: Double = 53, modelScoped: Bool = true,
                         enabled: Bool = true, limit: Int = 5000, used: Int = 5015, utilization: Double = 100,
                         reached: Bool = false, reason: String? = nil, available: Bool = true) -> [String: Any] {
        let scoped = modelScoped
            ? ", \"model_scoped\": [{\"display_name\": \"Fable\", \"utilization\": 71, \"resets_at\": \"2026-12-06T03:00:00.119428+00:00\"}]"
            : ""
        let json = """
        {"rate_limits_available": \(available), "subscription_type": "team", "rate_limits": {
          "five_hour": {"utilization": \(session), "utilization_precise": \(sessionPrecise ?? session), "resets_at": "2026-12-03T00:00:00.119161+00:00",
                        "limit_dollars": null, "used_dollars": null, "remaining_dollars": null, "locked_reason": null},
          "seven_day": {"utilization": \(week), "resets_at": "2026-12-06T03:00:00.119191+00:00"},
          "extra_usage": {"is_enabled": \(enabled), "monthly_limit": \(limit), "used_credits": \(used), "utilization": \(utilization),
                          "currency": "EUR", "decimal_places": 2, "disabled_reason": \(reason.map { "\"\($0)\"" } ?? "null"), "user_disabled": false,
                          "spend_limit_reached": \(reached), "credits_ever_enabled": true}\(scoped)}}
        """
        return (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
    }

    static func reading(session: Double = 2, sessionPrecise: Double? = nil, week: Double = 53, modelScoped: Bool = true,
                        enabled: Bool = true, used: Int = 5015, utilization: Double = 100,
                        reason: String? = nil) -> ClaudeAccountReading? {
        ClaudeAccountReading.parse(response(session: session, sessionPrecise: sessionPrecise, week: week,
                                            modelScoped: modelScoped, enabled: enabled, used: used,
                                            utilization: utilization, reason: reason), receivedAt: received)
    }

    // MARK: parse

    @Test func theAnswerGivesBothWindowsAndTheCredit() throws {
        let reading = try #require(Self.reading())
        #expect(reading.fiveHour == .init(usedPercent: 2, resetsAt: Self.sessionEnd, precisePercent: 2))
        #expect(reading.sevenDay == .init(usedPercent: 53, resetsAt: Self.weekEnd))
        let extra = try #require(reading.extra)
        #expect(extra.isEnabled && extra.limitMinor == 5000 && extra.usedMinor == 5015)
        #expect(extra.utilization == 100 && extra.currency == "EUR" && extra.decimalPlaces == 2 && !extra.spendLimitReached)
        #expect(extra.disabledReason == nil)
        #expect(reading.receivedAt == Self.received)
        #expect(!reading.isCached)
    }

    @Test func anAnswerWithoutModelRowsIsMarkedCachedNotDropped() throws {
        let reading = try #require(Self.reading(modelScoped: false))
        #expect(reading.isCached)
        #expect(reading.fiveHour != nil)
    }

    @Test func noPlanLimitsGiveNoReading() {
        #expect(ClaudeAccountReading.parse(Self.response(available: false), receivedAt: Self.received) == nil)
        #expect(ClaudeAccountReading.parse(["rate_limits_available": true, "rate_limits": NSNull()], receivedAt: Self.received) == nil)
        #expect(ClaudeAccountReading.parse([:], receivedAt: Self.received) == nil)
    }

    // MARK: block

    @Test func aFullSessionWithTheCreditUsedUpBlocksUntilItsRenewal() throws {
        let reading = try #require(Self.reading(session: 100))
        #expect(ClaudeAccountBlock.until(reading, now: Self.received) == Self.sessionEnd)
        #expect(ClaudeAccountBlock.until(reading, now: Self.sessionEnd) == nil)   // over once the window renews
    }

    @Test func creditLeftMeansNoBlock() throws {
        let reading = try #require(Self.reading(session: 100, used: 1200, utilization: 24))
        #expect(ClaudeAccountBlock.until(reading, now: Self.received) == nil)
    }

    @Test func creditTurnedOffBlocksAsUsedUp() throws {
        let reading = try #require(Self.reading(session: 100, enabled: false, used: 0, utilization: 0))
        #expect(ClaudeAccountBlock.until(reading, now: Self.received) == Self.sessionEnd)
    }

    @Test func aFullWeekBlocksUntilTheWeekRenews() throws {
        let reading = try #require(Self.reading(session: 40, week: 100))
        #expect(ClaudeAccountBlock.until(reading, now: Self.received) == Self.weekEnd)
    }

    @Test func aCachedAnswerNeverBlocks() throws {
        let reading = try #require(Self.reading(session: 100, modelScoped: false))
        #expect(ClaudeAccountBlock.until(reading, now: Self.received) == nil)
        #expect(ClaudeAccountBlock.until(nil, now: Self.received) == nil)
    }

    // MARK: schedule

    @Test func theScheduleAsksOncePerMinuteOnThePageAndEveryFiveMinutesOtherwise() {
        var schedule = AccountSchedule()
        let t0 = Self.received
        #expect(schedule.isDue(now: t0, pageVisible: false, blockedUntil: nil))
        schedule.lastAttempt = t0
        #expect(!schedule.isDue(now: t0.addingTimeInterval(59), pageVisible: true, blockedUntil: nil))
        #expect(schedule.isDue(now: t0.addingTimeInterval(60), pageVisible: true, blockedUntil: nil))
        #expect(!schedule.isDue(now: t0.addingTimeInterval(299), pageVisible: false, blockedUntil: nil))
        #expect(schedule.isDue(now: t0.addingTimeInterval(300), pageVisible: false, blockedUntil: nil))
    }

    @Test func failuresDoubleTheWaitUpToHalfAnHourEvenOnThePage() {
        var schedule = AccountSchedule(lastAttempt: Self.received)
        for (failures, wait) in [(1, 300.0), (2, 600), (3, 1200), (4, 1800), (9, 1800)] {
            schedule.failures = failures
            #expect(!schedule.isDue(now: Self.received.addingTimeInterval(wait - 1), pageVisible: true, blockedUntil: nil))
            #expect(schedule.isDue(now: Self.received.addingTimeInterval(wait), pageVisible: true, blockedUntil: nil))
        }
    }

    @Test func aBlockIsCheckedEveryHalfHourOrEveryFiveMinutesOnThePage() {
        // Review MIS_0127: a cap raised during a block must lift it before the window renews.
        let schedule = AccountSchedule(lastAttempt: Self.received)
        let t = Self.received
        #expect(!schedule.isDue(now: t.addingTimeInterval(1799), pageVisible: false, blockedUntil: Self.sessionEnd))
        #expect(schedule.isDue(now: t.addingTimeInterval(1800), pageVisible: false, blockedUntil: Self.sessionEnd))
        #expect(!schedule.isDue(now: t.addingTimeInterval(299), pageVisible: true, blockedUntil: Self.sessionEnd))
        #expect(schedule.isDue(now: t.addingTimeInterval(300), pageVisible: true, blockedUntil: Self.sessionEnd))
    }

    @Test func theBlockReadsThePreciseShareNotTheRoundedUpOne() throws {
        // `utilization` is a ceiling (18.6 -> 19): 99.3 % shows as 100 but Claude can still work.
        let almost = try #require(Self.reading(session: 100, sessionPrecise: 99.3))
        #expect(ClaudeAccountBlock.until(almost, now: Self.received) == nil)
        #expect(almost.fiveHour?.usedPercent == 100)   // the page still shows what /usage shows
    }

    @Test func amountsDecideTheCreditBeforeTheRoundedShare() throws {
        let reading = try #require(Self.reading(used: 4990, utilization: 100))
        #expect(reading.extra?.isUsedUp == false)
        #expect(Self.reading()?.extra?.isUsedUp == true)   // 5015 of 5000
    }

    @Test func anAnswerFromTheSavedCopyIsDatedAndMarkedCached() throws {
        let asked = Self.received
        let live = try #require(ClaudeAccountReading.parse(Self.response(), askedAt: asked,
                                                           savedAt: asked.addingTimeInterval(1), now: asked.addingTimeInterval(2)))
        #expect(!live.isCached && live.receivedAt == asked.addingTimeInterval(1))
        let saved = asked.addingTimeInterval(-1800)
        let old = try #require(ClaudeAccountReading.parse(Self.response(), askedAt: asked, savedAt: saved,
                                                          now: asked.addingTimeInterval(2)))
        #expect(old.isCached && old.receivedAt == saved)
        let unknown = try #require(ClaudeAccountReading.parse(Self.response(), askedAt: asked, savedAt: nil,
                                                              now: asked.addingTimeInterval(2)))
        #expect(unknown.isCached)
    }

    // MARK: poller

    final class FakeReader: ClaudeAccountReader, @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [ClaudeAccountReading?]
        private(set) var calls = 0
        init(_ answers: [ClaudeAccountReading?]) { self.answers = answers }
        func read() async -> ClaudeAccountReading? {
            lock.withLock {
                calls += 1
                return answers.isEmpty ? nil : answers.removeFirst()
            }
        }
    }

    @Test @MainActor func thePollerAsksOnceAtATimeAndKeepsTheLatestReading() async throws {
        let reader = FakeReader([Self.reading()])
        let poller = AgentsAccountPoller(reader: { reader }, clock: { Self.received })
        let first = try #require(poller.refreshIfDue(pageVisible: true))
        #expect(poller.refreshIfDue(pageVisible: true) == nil)   // one in flight
        await first.value
        #expect(reader.calls == 1)
        #expect(poller.latest == Self.reading())
        #expect(poller.refreshIfDue(pageVisible: true) == nil)   // asked less than a minute ago
    }

    @Test @MainActor func aFailedReadKeepsThePreviousReadingAndBacksOff() async throws {
        var now = Self.received
        let reader = FakeReader([Self.reading(), nil])
        let poller = AgentsAccountPoller(reader: { reader }, clock: { now })
        await poller.refreshIfDue(pageVisible: true)?.value
        now = now.addingTimeInterval(60)
        await poller.refreshIfDue(pageVisible: true)?.value
        #expect(reader.calls == 2)
        #expect(poller.latest == Self.reading())
        now = now.addingTimeInterval(60)
        #expect(poller.refreshIfDue(pageVisible: true) == nil)   // 5 min after a failure
    }

    @Test @MainActor func aCachedAnswerIsKeptButCountsAsAFailureForTheSchedule() async throws {
        let reader = FakeReader([Self.reading(modelScoped: false)])
        let poller = AgentsAccountPoller(reader: { reader }, clock: { Self.received })
        await poller.refreshIfDue(pageVisible: true)?.value
        #expect(poller.latest?.isCached == true)
        #expect(poller.schedule.failures == 1)
    }

    @Test @MainActor func withoutAReaderNothingRuns() {
        let poller = AgentsAccountPoller(reader: { nil }, clock: { Self.received })
        #expect(poller.refreshIfDue(pageVisible: true) == nil)
        #expect(poller.latest == nil)
    }

    // MARK: limits

    static let planSample = PlanLimitSample(date: received.addingTimeInterval(-86_400), fiveHour: 40, sevenDay: 17, extraUsage: nil)

    @Test func aFreshAccountReadingReplacesTheDesktopFile() throws {
        let file = LimitsState.resolve(sample: Self.planSample, block: nil, weekTokens: 0, now: Self.received)
        #expect(file.source == .planFile)
        let merged = file.merged(account: Self.reading(), now: Self.received.addingTimeInterval(120))
        #expect(merged.source == .account)
        #expect(merged.updated == Self.received)
        #expect(!merged.isStale && !merged.isAccountCached)
        let session = try #require(merged.rows.first { $0.kind == .session })
        #expect(session.usedPercent == 2 && session.renewal == Self.sessionEnd)
        let elapsed = try #require(session.elapsed)
        #expect(abs(elapsed - (5 * 3600 - (Self.sessionEnd.timeIntervalSince(Self.received) - 120)) / (5 * 3600)) < 1e-9)
        #expect(merged.rows.first { $0.kind == .weekly }?.usedPercent == 53)
        #expect(merged.extraUsage == 100)
    }

    @Test func anAccountReadingOlderThanTenMinutesLeavesTheFileInCharge() {
        let file = LimitsState.resolve(sample: Self.planSample, block: nil, weekTokens: 0, now: Self.received)
        #expect(file.merged(account: Self.reading(), now: Self.received.addingTimeInterval(601)) == file)
        #expect(file.merged(account: nil, now: Self.received) == file)
    }

    @Test func aBlockingReadingStaysInChargeUntilTheRenewal() throws {
        let blocked = try #require(Self.reading(session: 100))
        let later = Self.received.addingTimeInterval(3 * 3600)
        let merged = LimitsState().merged(account: blocked, now: later)
        #expect(merged.source == .account)
        #expect(merged.rows.first { $0.kind == .session }?.usedPercent == 100)
        #expect(LimitsState().merged(account: blocked, now: Self.sessionEnd.addingTimeInterval(1)) == LimitsState())
    }

    @Test func aCachedReadingSaysSo() throws {
        let merged = LimitsState().merged(account: Self.reading(modelScoped: false), now: Self.received)
        #expect(merged.source == .account && merged.isAccountCached)
    }

    // MARK: extra credit

    @Test func theCreditComesFromTheAccountFirst() throws {
        let extra = try #require(ExtraUsage.resolve(account: Self.reading(), cache: nil))
        #expect(extra.limit == 50.0 && abs((extra.used ?? 0) - 50.15) < 1e-9)
        #expect(extra.limitReached)
        #expect(extra.statusText == "Plafond de dépense atteint")
        #expect(extra.fetchedAt == Self.received)
        #expect(extra.currency == "EUR")
        let room = try #require(ExtraUsage.resolve(account: Self.reading(used: 1200, utilization: 24), cache: nil))
        #expect(!room.limitReached && room.statusText == nil)
    }

    @Test func theAccountSaysWhyTheCreditIsOff() throws {
        let off = try #require(ExtraUsage.resolve(account: Self.reading(enabled: false, used: 0, utilization: 0,
                                                                          reason: "org_spend_cap_reached"), cache: nil))
        #expect(off.disabledReason == "org_spend_cap_reached")
        #expect(off.statusText == "Plafond de l’organisation atteint")
    }

    @Test func accountNumbersKeepThePageOutOfTheEmptyState() {
        #expect(LimitsState().merged(account: Self.reading(), now: Self.received).hasPlanNumbers)
        #expect(LimitsState.resolve(sample: Self.planSample, block: nil, weekTokens: 0, now: Self.received).hasPlanNumbers)
        #expect(!LimitsState().hasPlanNumbers)
    }

    @Test func theCacheIsOnlyAFallbackAndNeverSaysTheCreditIsUsedUp() throws {
        let cache = ExtraUsage(isEnabled: true, limit: 50, used: 50.15, percent: 100, currency: "EUR", limitReached: true,
                               disabledReason: nil, fetchedAt: Self.received.addingTimeInterval(-16 * 86_400))
        let fallback = try #require(ExtraUsage.resolve(account: nil, cache: cache))
        #expect(!fallback.limitReached)
        #expect(fallback.used == 50.15)
        #expect(ExtraUsage.resolve(account: nil, cache: nil) == nil)
    }

    // MARK: closed island and page

    @Test func theIslandSaysLimitAndTheRenewalTime() {
        let calendar = UsageFormat.calendar
        let sameDay = calendar.date(bySettingHour: 19, minute: 30, second: 0, of: Self.received)!
        let before = calendar.date(bySettingHour: 15, minute: 0, second: 0, of: Self.received)!
        #expect(AgentsRestingActivity.blockText(until: sameDay, now: before) == "Limite · 19:30")
        #expect(AgentsRestingActivity.blockLabel(until: sameDay, now: before) == "limite atteinte, renouvellement à 19:30")
        let otherDay = AgentsRestingActivity.blockText(until: Self.weekEnd, now: before)
        #expect(otherDay.hasPrefix("Limite · ") && otherDay.contains(UsageFormat.clock(Self.weekEnd)) && otherDay.contains("dim"))   // Sunday 6 Dec
    }

    @Test func theRestingReadingShowsTheBlockInsteadOfThePercentage() throws {
        let blocked = try #require(Self.reading(session: 100))
        let now = Self.received.addingTimeInterval(600)
        let limits = LimitsState().merged(account: blocked, now: now)
        let rest = AgentsRestingActivity.reading(limits: limits, sample: nil, display: .remaining, now: now,
                                                 blockedUntil: ClaudeAccountBlock.until(blocked, now: now))
        #expect(rest.sessionText == AgentsRestingActivity.blockText(until: Self.sessionEnd, now: now))
        #expect(rest.status == .danger)
        #expect(rest.label.contains("limite atteinte"))
        #expect(rest.weekFill != nil)   // the week ring stays, from the account reading's age
    }

    @Test func theTodayCardHidesWhenThePeriodIsAlreadyToday() {
        #expect(!AgentsCardLayout.showsTodayCard(cards: [.limits, .spend], period: .today))
        #expect(AgentsCardLayout.showsTodayCard(cards: [.limits, .spend], period: .week))
        #expect(AgentsCardLayout.showsTodayCard(cards: [.spend], period: .month))
        #expect(!AgentsCardLayout.showsTodayCard(cards: [.limits], period: .week))
    }
}
