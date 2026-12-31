import CodexBarCore
import Foundation
import Testing
@testable import CodexBarCLI

struct OrcaServeDashboardTests {
    private func jsonObject(_ snapshot: DashboardSnapshotPayload) throws -> [String: Any] {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(snapshot)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func localDayKey(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    @Test
    func `dashboard snapshot cost includes today tokens 30d tokens and sorted daily history`() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let todayKey = self.localDayKey(now)
        let yesterdayKey = self.localDayKey(now.addingTimeInterval(-86400))

        let usage = ProviderPayload(
            provider: .antigravity,
            account: nil,
            version: nil,
            source: "auto",
            status: nil,
            usage: UsageSnapshot(
                primary: RateWindow(usedPercent: 10, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
                secondary: nil,
                tertiary: nil,
                updatedAt: now),
            credits: nil,
            antigravityPlanInfo: nil,
            openaiDashboard: nil,
            error: nil)
        let cost = CostPayload(
            provider: "antigravity",
            source: "local",
            updatedAt: now,
            sessionTokens: 120_000,
            sessionCostUSD: 1.25,
            historyDays: 30,
            last30DaysTokens: 520_000,
            last30DaysCostUSD: 6.75,
            daily: [
                CostDailyEntryPayload(
                    date: todayKey,
                    inputTokens: nil,
                    outputTokens: nil,
                    cacheReadTokens: nil,
                    cacheCreationTokens: nil,
                    totalTokens: 120_000,
                    costUSD: 1.25,
                    modelsUsed: nil,
                    modelBreakdowns: nil),
                CostDailyEntryPayload(
                    date: yesterdayKey,
                    inputTokens: nil,
                    outputTokens: nil,
                    cacheReadTokens: nil,
                    cacheCreationTokens: nil,
                    totalTokens: 400_000,
                    costUSD: 5.5,
                    modelsUsed: nil,
                    modelBreakdowns: nil),
            ],
            totals: nil,
            error: nil)

        let snapshot = DashboardSnapshotBuilder.makeSnapshot(
            usagePayloads: [usage],
            costPayloads: [cost],
            config: CodexBarConfig(providers: [ProviderConfig(id: .antigravity, enabled: true)]),
            identityMode: .redacted,
            generatedAt: now,
            refreshInterval: 60,
            codexBarVersion: "0.88.4")
        let object = try self.jsonObject(snapshot)
        let provider = try #require((object["providers"] as? [[String: Any]])?.first)
        let costObject = try #require(provider["cost"] as? [String: Any])
        let daily = try #require(costObject["daily"] as? [[String: Any]])

        #expect(costObject["todayUSD"] as? Double == 1.25)
        #expect(costObject["last30DaysUSD"] as? Double == 6.75)
        #expect(costObject["todayTokens"] as? Int == 120_000)
        #expect(costObject["last30DaysTokens"] as? Int == 520_000)
        #expect(daily.count == 2)
        #expect(daily[0]["date"] as? String == yesterdayKey)
        #expect(daily[0]["totalTokens"] as? Int == 400_000)
        #expect(daily[0]["totalCost"] as? Double == 5.5)
        #expect(daily[1]["date"] as? String == todayKey)
        #expect(daily[1]["totalTokens"] as? Int == 120_000)
        #expect(daily[1]["totalCost"] as? Double == 1.25)
    }

    @Test
    func `dashboard snapshot preserves tokens-only cost payloads and narrows histories over 30 days`() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let todayKey = self.localDayKey(now)
        let oldKey = self.localDayKey(now.addingTimeInterval(-45 * 86400))

        let usage = ProviderPayload(
            provider: .antigravity,
            account: nil,
            version: nil,
            source: "auto",
            status: nil,
            usage: nil,
            credits: nil,
            antigravityPlanInfo: nil,
            openaiDashboard: nil,
            error: nil)
        let cost = CostPayload(
            provider: "antigravity",
            source: "local",
            updatedAt: now,
            sessionTokens: 50_000,
            sessionCostUSD: nil,
            historyDays: 90,
            last30DaysTokens: 999_000,
            last30DaysCostUSD: nil,
            daily: [
                CostDailyEntryPayload(
                    date: oldKey,
                    inputTokens: nil,
                    outputTokens: nil,
                    cacheReadTokens: nil,
                    cacheCreationTokens: nil,
                    totalTokens: 949_000,
                    costUSD: nil,
                    modelsUsed: nil,
                    modelBreakdowns: nil),
                CostDailyEntryPayload(
                    date: todayKey,
                    inputTokens: nil,
                    outputTokens: nil,
                    cacheReadTokens: nil,
                    cacheCreationTokens: nil,
                    totalTokens: 50_000,
                    costUSD: nil,
                    modelsUsed: nil,
                    modelBreakdowns: nil),
            ],
            totals: nil,
            error: nil)

        let snapshot = DashboardSnapshotBuilder.makeSnapshot(
            usagePayloads: [usage],
            costPayloads: [cost],
            config: CodexBarConfig(providers: [ProviderConfig(id: .antigravity, enabled: true)]),
            identityMode: .redacted,
            generatedAt: now,
            refreshInterval: 60,
            codexBarVersion: nil)
        let object = try self.jsonObject(snapshot)
        let provider = try #require((object["providers"] as? [[String: Any]])?.first)
        let costObject = try #require(provider["cost"] as? [String: Any])
        let daily = try #require(costObject["daily"] as? [[String: Any]])

        #expect(costObject["todayUSD"] is NSNull)
        #expect(costObject["last30DaysUSD"] is NSNull)
        #expect(costObject["todayTokens"] as? Int == 50_000)
        #expect(costObject["last30DaysTokens"] as? Int == 50_000)
        #expect(daily.count == 1)
        #expect(daily[0]["date"] as? String == todayKey)
    }

    @Test
    func `serve router parses cost days query and validates bounds`() throws {
        #expect(
            try CLIServeRouter.route(
                method: "GET",
                path: "/cost",
                queryItems: ["provider": "antigravity", "days": "30"]) ==
                .cost(provider: "antigravity", days: "30"))
        #expect(
            try CLIServeRouter.route(
                method: "GET",
                path: "/cost",
                queryItems: ["provider": "antigravity"]) ==
                .cost(provider: "antigravity", days: nil))

        #expect(try CodexBarCLI.serveCostPeriod(daysParam: "30") == .rolling(days: 30))
        #expect(try CodexBarCLI.serveCostPeriod(daysParam: "1") == .rolling(days: 1))
        #expect(throws: CLIArgumentError.self) {
            _ = try CodexBarCLI.serveCostPeriod(daysParam: "0")
        }
        #expect(throws: CLIArgumentError.self) {
            _ = try CodexBarCLI.serveCostPeriod(daysParam: "abc")
        }
        #expect(throws: CLIArgumentError.self) {
            _ = try CodexBarCLI.serveCostPeriod(daysParam: "9999")
        }
    }
}
