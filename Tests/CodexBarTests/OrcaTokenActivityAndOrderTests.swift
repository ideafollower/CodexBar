import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@Suite(.serialized)
@MainActor
struct OrcaTokenActivityAndOrderTests {
    private func makeSettings(
        defaults: UserDefaults = InMemoryUserDefaults(),
        config: CodexBarConfig? = nil) -> SettingsStore
    {
        testSettingsStore(suiteName: "OrcaTokenActivityAndOrderTests", userDefaults: defaults, config: config)
    }

    @Test
    func `token activity bar chart model maps daily weekly and cumulative series`() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        calendar.firstWeekday = 2 // Monday-first locale to verify Sunday-aligned week calendar.
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 12)))
        let day0 = calendar.startOfDay(for: now)
        let dayMinus1 = try #require(calendar.date(byAdding: .day, value: -1, to: day0))
        let dayMinus8 = try #require(calendar.date(byAdding: .day, value: -8, to: day0))

        let points = [
            SpendDashboardModel.TokenActivityPoint(day: dayMinus8, totalTokens: 500),
            SpendDashboardModel.TokenActivityPoint(day: dayMinus1, totalTokens: nil),
            SpendDashboardModel.TokenActivityPoint(day: day0, totalTokens: 1200),
        ]
        let series = SpendActivitySeries.make(from: points, now: now, calendar: calendar)

        let dailyModel = SpendActivityBarChartModel.make(series: series, mode: .daily)
        #expect(dailyModel.entries.count == series.visibleDayCount)
        #expect(dailyModel.needsHorizontalScroll)
        #expect(dailyModel.peakEntry?.tokens == 1200)
        #expect(dailyModel.yDomain.upperBound > 1200)

        let todayEntry = try #require(dailyModel.entry(at: day0.addingTimeInterval(3600)))
        #expect(todayEntry.tokens == 1200)
        #expect(todayEntry.isCovered)

        let unknownEntry = try #require(dailyModel.entry(at: dayMinus1.addingTimeInterval(3600)))
        #expect(unknownEntry.tokens == 0)
        #expect(!unknownEntry.isCovered)

        let weeklyModel = SpendActivityBarChartModel.make(series: series, mode: .weekly)
        #expect(!weeklyModel.needsHorizontalScroll)
        #expect(weeklyModel.barCalendar.firstWeekday == 1)
        #expect(!weeklyModel.entries.isEmpty)

        let cumulativeModel = SpendActivityBarChartModel.make(series: series, mode: .cumulative)
        #expect(!cumulativeModel.needsHorizontalScroll)
        #expect(cumulativeModel.entries.count == weeklyModel.entries.count)
    }

    @Test
    func `moving enabled providers reorders active slots while preserving hidden slots and undo`() {
        let settings = self.makeSettings(config: CodexBarConfig(providers: [
            ProviderConfig(id: .codex, enabled: true),
            ProviderConfig(id: .gemini, enabled: false),
            ProviderConfig(id: .claude, enabled: true),
            ProviderConfig(id: .cursor, enabled: false),
            ProviderConfig(id: .antigravity, enabled: true),
        ]))
        settings.providersEnabledOnly = true

        let initialEnabled: [ProviderInstanceID] = [.codex, .claude, .antigravity]
        #expect(!settings.moveEnabledProvider(.codex, direction: .up, in: initialEnabled))
        #expect(!settings.moveEnabledProvider(.codex, direction: .top, in: initialEnabled))
        #expect(!settings.moveEnabledProvider(.antigravity, direction: .down, in: initialEnabled))

        #expect(settings.moveEnabledProvider(.antigravity, direction: .top, in: initialEnabled))
        let afterTop = settings.orderedProviders()
        let activeAfterTop = afterTop.filter { [.codex, .claude, .antigravity].contains($0) }
        #expect(activeAfterTop == [.antigravity, .codex, .claude])
        // Disabled providers retain their exact positions in the full list.
        #expect(afterTop.firstIndex(of: .gemini) == 1)
        #expect(afterTop.firstIndex(of: .cursor) == 3)

        #expect(settings.moveEnabledProvider(.antigravity, direction: .down, in: activeAfterTop))
        let activeAfterDown = settings.orderedProviders().filter { [.codex, .claude, .antigravity].contains($0) }
        #expect(activeAfterDown == [.codex, .antigravity, .claude])

        #expect(settings.undoProviderOrderChange())
        let activeAfterUndo = settings.orderedProviders().filter { [.codex, .claude, .antigravity].contains($0) }
        #expect(activeAfterUndo == [.antigravity, .codex, .claude])
    }

    @Test
    func `moving enabled providers disables automatic weekly reset sort and undo restores it`() {
        let settings = self.makeSettings(config: CodexBarConfig(providers: [
            ProviderConfig(id: .codex, enabled: true),
            ProviderConfig(id: .claude, enabled: true),
            ProviderConfig(id: .antigravity, enabled: true),
        ]))
        settings.providersSortedByWeeklyReset = true

        // Simulate a weekly-reset display order different from config order.
        let displayed: [ProviderInstanceID] = [.claude, .antigravity, .codex]
        #expect(settings.moveEnabledProvider(.antigravity, direction: .up, in: displayed))
        #expect(!settings.providersSortedByWeeklyReset)
        let active = settings.orderedProviders().filter { [.codex, .claude, .antigravity].contains($0) }
        #expect(active == [.antigravity, .claude, .codex])

        #expect(settings.undoProviderOrderChange())
        #expect(settings.providersSortedByWeeklyReset)
        let restored = settings.orderedProviders().filter { [.codex, .claude, .antigravity].contains($0) }
        #expect(restored == [.codex, .claude, .antigravity])
    }

    @Test
    func `token activity bar chart dynamically rescales Y axis to the visible scroll window`() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 12)))
        let today = calendar.startOfDay(for: now)
        let spikeDay = try #require(calendar.date(byAdding: .day, value: -123, to: today))
        let recentDay = try #require(calendar.date(byAdding: .day, value: -1, to: today))

        let points = [
            SpendDashboardModel.TokenActivityPoint(day: spikeDay, totalTokens: 1_200_000_000),
            SpendDashboardModel.TokenActivityPoint(day: recentDay, totalTokens: 192_000_000),
        ]
        let series = SpendActivitySeries.make(from: points, now: now, calendar: calendar)
        let model = SpendActivityBarChartModel.make(series: series, mode: .daily)

        // Default trailing 45-day window excludes the 1.2B spike, so the Y axis fits 192M closely.
        let recentScale = model.yScale(forVisibleStart: model.initialScrollPosition)
        #expect(recentScale.domain.upperBound == 250_000_000)
        #expect(recentScale.ticks == [0, 50_000_000, 100_000_000, 150_000_000, 200_000_000, 250_000_000])

        // Scrolling back onto the 1.2B spike expands the Y axis cleanly to 1.5B.
        let spikeWindowStart = try #require(calendar.date(byAdding: .day, value: -10, to: spikeDay))
        let spikeScale = model.yScale(forVisibleStart: spikeWindowStart)
        #expect(spikeScale.domain.upperBound == 1_500_000_000)
        #expect(spikeScale.ticks == [0, 500_000_000, 1_000_000_000, 1_500_000_000])

        // An empty window with zero usage stays compact at 0...1 with a single baseline tick.
        let emptyWindowStart = try #require(calendar.date(byAdding: .day, value: -250, to: today))
        let emptyScale = model.yScale(forVisibleStart: emptyWindowStart)
        #expect(emptyScale.domain == 0...1)
        #expect(emptyScale.ticks == [0])
    }

    @Test
    func `daily ledger ordering sorts by metrics places nils last and paginates deterministically`() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let baseDay = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 1)))

        let day1 = baseDay
        let day2 = try #require(calendar.date(byAdding: .day, value: 1, to: baseDay))
        let day3 = try #require(calendar.date(byAdding: .day, value: 2, to: baseDay))
        let day4 = try #require(calendar.date(byAdding: .day, value: 3, to: baseDay))

        let summaries = [
            SpendDashboardModel.DailySummary(
                day: day1, providers: [], totalTokens: 300, requestCount: 5, totalCost: 1.5),
            SpendDashboardModel.DailySummary(
                day: day2, providers: [], totalTokens: 100, requestCount: 20, totalCost: 4.0),
            SpendDashboardModel.DailySummary(
                day: day3, providers: [], totalTokens: nil, requestCount: nil, totalCost: nil),
            SpendDashboardModel.DailySummary(
                day: day4, providers: [], totalTokens: 300, requestCount: 10, totalCost: 2.0),
        ]

        // Default date descending: newest first.
        let byDayDesc = SpendDailyLedgerOrdering.sorted(summaries, by: .day, order: .descending)
        #expect(byDayDesc.map(\.day) == [day4, day3, day2, day1])

        // Tokens descending: tie-break by newest day first, nil always last.
        let byTokensDesc = SpendDailyLedgerOrdering.sorted(summaries, by: .tokens, order: .descending)
        #expect(byTokensDesc.map(\.day) == [day4, day1, day2, day3])

        // Tokens ascending: lowest non-nil first, nil still last.
        let byTokensAsc = SpendDailyLedgerOrdering.sorted(summaries, by: .tokens, order: .ascending)
        #expect(byTokensAsc.map(\.day) == [day2, day4, day1, day3])

        // Requests descending & spend descending.
        let byRequestsDesc = SpendDailyLedgerOrdering.sorted(summaries, by: .requests, order: .descending)
        #expect(byRequestsDesc.map(\.day) == [day2, day4, day1, day3])
        let bySpendDesc = SpendDailyLedgerOrdering.sorted(summaries, by: .spend, order: .descending)
        #expect(bySpendDesc.map(\.day) == [day2, day4, day1, day3])

        // 30-day pagination with pageSize 10 produces 3 pages and clamps out-of-range page numbers.
        let thirtyDays = (0..<30).map { offset in
            SpendDashboardModel.DailySummary(
                day: baseDay.addingTimeInterval(Double(offset) * 86400),
                providers: [],
                totalTokens: offset * 10,
                requestCount: offset,
                totalCost: Double(offset))
        }
        let page1 = SpendDailyLedgerOrdering.page(
            from: thirtyDays, sortKey: .day, sortOrder: .descending, page: 1, pageSize: 10)
        #expect(page1.page == 1)
        #expect(page1.pageCount == 3)
        #expect(page1.rangeStart == 1)
        #expect(page1.rangeEnd == 10)
        #expect(!page1.canGoPrevious)
        #expect(page1.canGoNext)
        #expect(page1.rows.count == 10)

        let clamped = SpendDailyLedgerOrdering.page(
            from: thirtyDays, sortKey: .spend, sortOrder: .descending, page: 99, pageSize: 10)
        #expect(clamped.page == 3)
        #expect(clamped.rangeStart == 21)
        #expect(clamped.rangeEnd == 30)
        #expect(clamped.canGoPrevious)
        #expect(!clamped.canGoNext)
        #expect(clamped.rows.first?.totalCost == 9)
        #expect(clamped.rows.last?.totalCost == 0)
    }
}
