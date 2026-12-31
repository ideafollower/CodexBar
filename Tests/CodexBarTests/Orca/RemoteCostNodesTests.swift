import CodexBarCore
import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCLI

struct RemoteCostNodesTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("remote-cost-nodes-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test
    func `remote node URL normalization strips known endpoint suffixes and forces localOnly`() throws {
        let node = RemoteCostNodeConfig(
            id: "node-1",
            name: "gpu-1",
            baseURL: "  http://10.0.0.5:8080/cost/  ",
            bearerToken: " secret-token ",
            enabled: true)
        #expect(node.normalizedBaseURL()?.absoluteString == "http://10.0.0.5:8080")
        let costURL = try #require(node.costURL(historyDays: 365, forceRefresh: true))
        let components = try #require(URLComponents(url: costURL, resolvingAgainstBaseURL: false))
        let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(components.path == "/cost")
        #expect(query["days"] == "365")
        #expect(query["localOnly"] == "1")
        #expect(query["refresh"] == "1")
        #expect(node.healthURL()?.absoluteString == "http://10.0.0.5:8080/health")

        let badScheme = RemoteCostNodeConfig(name: "bad", baseURL: "ftp://10.0.0.5:8080")
        #expect(badScheme.normalizedBaseURL() == nil)
    }

    @Test
    func `remote node store isolates host home during tests and persists in synthetic home`() throws {
        #expect(RemoteCostNodeStore.defaultFileURL(environment: [:]) == nil)
        #expect(RemoteCostNodeStore.load(environment: [:]).isEmpty)

        let home = try self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: home) }
        let env = ["HOME": home.path]

        let node = RemoteCostNodeConfig(
            id: "linux-1",
            name: "linux-box",
            baseURL: "http://10.0.0.12:8080",
            bearerToken: "tok-123",
            enabled: true)
        try RemoteCostNodeStore.save([node], environment: env)
        let loaded = RemoteCostNodeStore.load(environment: env)
        #expect(loaded == [node])

        let fpEnabled = RemoteCostNodeStore.fingerprint(nodes: [node])
        var disabled = node
        disabled.enabled = false
        let fpDisabled = RemoteCostNodeStore.fingerprint(nodes: [disabled])
        #expect(fpEnabled != fpDisabled)
        #expect(fpDisabled == "none")
        #expect(!fpEnabled.contains("tok-123"))
    }

    @Test
    func `remote fetcher decodes cost payload caches response and falls back when offline`() async throws {
        let cacheDir = try self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let node = RemoteCostNodeConfig(
            id: "linux-gpu",
            name: "gpu-1",
            baseURL: "http://10.0.0.5:8080",
            bearerToken: "my-secret",
            enabled: true)

        let json = """
        [
          {
            "provider": "antigravity",
            "source": "local",
            "updatedAt": "2026-12-31T04:00:00Z",
            "currencyCode": "USD",
            "sessionTokens": 50000,
            "sessionCostUSD": 0.5,
            "historyDays": 30,
            "historyCoverageIsEstablished": true,
            "last30DaysTokens": 250000,
            "last30DaysCostUSD": 2.5,
            "provenance": "list_price_estimate",
            "daily": [
              {
                "date": "2026-12-31",
                "inputTokens": 40000,
                "outputTokens": 10000,
                "totalTokens": 50000,
                "requestCount": 7,
                "totalCost": 0.5,
                "modelsUsed": ["gemini-3.1-pro-preview"],
                "modelBreakdowns": [
                  {
                    "modelName": "gemini-3.1-pro-preview",
                    "cost": 0.5,
                    "totalTokens": 50000
                  }
                ]
              }
            ]
          }
        ]
        """

        let liveResult = await RemoteCostNodeFetcher.fetch(
            node: node,
            historyDays: 30,
            cacheDirectory: cacheDir)
        { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer my-secret")
            #expect(request.value(forHTTPHeaderField: "X-CodexBar-Local-Only") == "1")
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (Data(json.utf8), response)
        }

        #expect(liveResult.error == nil)
        #expect(!liveResult.fromCache)
        #expect(liveResult.snapshots.count == 1)
        let snap = try #require(liveResult.snapshots.first)
        #expect(snap.provider == .antigravity)
        #expect(snap.snapshot.sessionTokens == 50_000)
        #expect(snap.snapshot.daily.first?.requestCount == 7)

        // When the remote host is temporarily offline, cached snapshots are returned gracefully.
        let offlineResult = await RemoteCostNodeFetcher.fetch(
            node: node,
            historyDays: 30,
            useCacheFallback: true,
            cacheDirectory: cacheDir)
        { _ in
            throw URLError(.cannotConnectToHost)
        }
        #expect(offlineResult.fromCache)
        #expect(offlineResult.snapshots.count == 1)
        #expect(offlineResult.snapshots.first?.snapshot.sessionTokens == 50_000)

        // Test connection detects 401 unauthorized cleanly.
        let authFail = await RemoteCostNodeFetcher.testConnection(node: node) { request in
            let url = try #require(request.url)
            let status = url.path.hasSuffix("/health") ? 200 : 401
            let body = url.path.hasSuffix("/health")
                ? #"{"status":"ok","version":"0.88.4"}"#
                : #"{"error":"unauthorized"}"#
            let response = try #require(HTTPURLResponse(
                url: url, statusCode: status, httpVersion: nil, headerFields: nil))
            return (Data(body.utf8), response)
        }
        #expect(authFail.reachable)
        #expect(!authFail.authorized)
        #expect(authFail.serverVersion == "0.88.4")
    }

    @Test
    func `remote snapshot merger combines daily totals requests and model breakdowns across hosts`() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 10)))

        let local = CostUsageTokenSnapshot(
            sessionTokens: 100,
            sessionCostUSD: 1.0,
            last30DaysTokens: 100,
            last30DaysCostUSD: 1.0,
            historyDays: 30,
            daily: [
                CostUsageDailyReport.Entry(
                    date: "2026-12-31",
                    inputTokens: 80,
                    outputTokens: 20,
                    totalTokens: 100,
                    requestCount: 2,
                    costUSD: 1.0,
                    modelsUsed: ["model-a"],
                    modelBreakdowns: [.init(modelName: "model-a", costUSD: 1.0, totalTokens: 100)]),
            ],
            updatedAt: now.addingTimeInterval(-60))

        let remote = CostUsageTokenSnapshot(
            sessionTokens: 300,
            sessionCostUSD: 3.0,
            last30DaysTokens: 500,
            last30DaysCostUSD: 5.0,
            historyDays: 30,
            daily: [
                CostUsageDailyReport.Entry(
                    date: "2026-12-30",
                    inputTokens: 150,
                    outputTokens: 50,
                    totalTokens: 200,
                    requestCount: 4,
                    costUSD: 2.0,
                    modelsUsed: ["model-b"],
                    modelBreakdowns: [.init(modelName: "model-b", costUSD: 2.0, totalTokens: 200)]),
                CostUsageDailyReport.Entry(
                    date: "2026-12-31",
                    inputTokens: 200,
                    outputTokens: 100,
                    totalTokens: 300,
                    requestCount: 5,
                    costUSD: 3.0,
                    modelsUsed: ["model-a"],
                    modelBreakdowns: [.init(modelName: "model-a", costUSD: 3.0, totalTokens: 300)]),
            ],
            updatedAt: now)

        let merged = try #require(RemoteCostSnapshotMerger.merge(
            local: local, remote: [remote], now: now, calendar: calendar))
        #expect(merged.daily.count == 2)
        #expect(merged.sessionTokens == 400)
        #expect(merged.sessionCostUSD == 4.0)
        #expect(merged.sessionRequests == 7)
        #expect(merged.last30DaysTokens == 600)
        #expect(merged.last30DaysCostUSD == 6.0)
        #expect(merged.last30DaysRequests == 11)
        let today = try #require(merged.daily.last)
        #expect(today.date == "2026-12-31")
        #expect(today.modelBreakdowns?.first?.modelName == "model-a")
        #expect(today.modelBreakdowns?.first?.totalTokens == 400)
        #expect(today.modelBreakdowns?.first?.costUSD == 4.0)
    }

    @Test
    @MainActor
    func `remote node inputs aggregate into SpendDashboardModel alongside local inputs`() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 10)))
        let cacheDir = try self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let node = RemoteCostNodeConfig(id: "gpu1", name: "gpu-1", baseURL: "http://10.0.0.5:8080")
        let json = """
        [
          {
            "provider": "antigravity",
            "source": "local",
            "updatedAt": "2026-12-31T10:00:00Z",
            "currencyCode": "USD",
            "sessionTokens": 300,
            "sessionCostUSD": 3.0,
            "historyDays": 30,
            "last30DaysTokens": 300,
            "last30DaysCostUSD": 3.0,
            "daily": [
              {
                "date": "2026-12-31",
                "totalTokens": 300,
                "requestCount": 5,
                "totalCost": 3.0,
                "modelBreakdowns": [{ "modelName": "test-model", "cost": 3.0, "totalTokens": 300 }]
              }
            ]
          }
        ]
        """
        let remoteLoad = await SpendDashboardSource.loadRemoteCostInputs(
            nodes: [node],
            historyDays: 30,
            force: false,
            cacheDirectory: cacheDir)
        { request in
            let response = try #require(HTTPURLResponse(
                url: try #require(request.url), statusCode: 200, httpVersion: nil, headerFields: nil))
            return (Data(json.utf8), response)
        }
        #expect(remoteLoad.failedSourceIDs.isEmpty)
        #expect(remoteLoad.inputs.count == 1)
        #expect(remoteLoad.inputs[0].displayName.contains("gpu-1"))

        let localInput = SpendDashboardModel.ProviderInput(
            provider: .antigravity,
            displayName: "Antigravity",
            snapshot: CostUsageTokenSnapshot(
                sessionTokens: 100,
                sessionCostUSD: 1.0,
                last30DaysTokens: 100,
                last30DaysCostUSD: 1.0,
                last30DaysRequests: 2,
                historyDays: 30,
                daily: [
                    CostUsageDailyReport.Entry(
                        date: "2026-12-31",
                        inputTokens: nil,
                        outputTokens: nil,
                        totalTokens: 100,
                        requestCount: 2,
                        costUSD: 1.0,
                        modelsUsed: ["test-model"],
                        modelBreakdowns: [.init(modelName: "test-model", costUSD: 1.0, totalTokens: 100)]),
                ],
                updatedAt: now))

        let model = SpendDashboardModel.build(
            inputs: [localInput] + remoteLoad.inputs,
            requestedDays: 30,
            now: now,
            calendar: calendar)
        let group = try #require(model.groups.first)
        #expect(group.totalTokens == 400)
        #expect(group.totalCost == 4.0)
        #expect(group.providers.count == 2)
        #expect(group.dailySummaries.last?.totalTokens == 400)
        #expect(group.dailySummaries.last?.requestCount == 7)
        #expect(model.tokenActivity.last?.totalTokens == 400)
    }
}
