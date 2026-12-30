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
}
