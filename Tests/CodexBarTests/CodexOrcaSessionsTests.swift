import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore
#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLite3)
import CSQLite3
#endif

struct CodexOrcaSessionsTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("codex-orca-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeRollout(
        at url: URL,
        sessionID: String,
        timestamp: String,
        inputTokens: Int,
        outputTokens: Int) throws
    {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        let total = inputTokens + outputTokens
        let usagePayload = #"{"input_tokens":\#(inputTokens),"cached_input_tokens":0,"output_tokens":\#(outputTokens),"#
            + #""reasoning_output_tokens":0,"total_tokens":\#(total)}"#
        let lines = [
            #"{"timestamp":"\#(timestamp)","type":"session_meta","#
                + #""payload":{"id":"\#(sessionID)","cwd":"/tmp/orca-workspace"}}"#,
            #"{"timestamp":"\#(timestamp)","type":"turn_context","#
                + #""payload":{"model":"gpt-5.4","cwd":"/tmp/orca-workspace"}}"#,
            #"{"timestamp":"\#(timestamp)","type":"event_msg","payload":{"type":"token_count","#
                + #""info":{"total_token_usage":\#(usagePayload),"last_token_usage":\#(usagePayload)}}}"#,
        ]
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    @Test
    func `merges default and Orca codex runtime roots and deduplicates shared session files`() async throws {
        let root = try self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let env = ["HOME": root.path]
        let calendar = CostUsageBucketTimeZone.calendar(identifier: "UTC")
        let now = try #require(CostUsageScanner.dateFromTimestamp("2026-08-27T12:00:00Z"))

        let primaryHome = root.appendingPathComponent(".codex", isDirectory: true)
        let primarySessions = primaryHome.appendingPathComponent("sessions/2026/08/27", isDirectory: true)
        let orcaRoot = try #require(OrcaLocalPaths.dataDirectory(environment: env))
        let orcaHome = orcaRoot.appendingPathComponent("codex-runtime-home/home", isDirectory: true)
        let orcaSessions = orcaHome.appendingPathComponent("sessions/2026/08/27", isDirectory: true)

        try self.writeRollout(
            at: primarySessions.appendingPathComponent("rollout-2026-08-27T10-00-00-primary-1.jsonl"),
            sessionID: "primary-session-1",
            timestamp: "2026-08-27T10:00:00Z",
            inputTokens: 1000,
            outputTokens: 200)
        try self.writeRollout(
            at: orcaSessions.appendingPathComponent("rollout-2026-08-27T11-00-00-orca-1.jsonl"),
            sessionID: "orca-session-1",
            timestamp: "2026-08-27T11:00:00Z",
            inputTokens: 500,
            outputTokens: 100)
        // Session index in the Orca runtime home supplies the thread title for Orca sessions.
        let indexLine = #"{"id":"orca-session-1","thread_name":"Orca Codex Thread Title"}"# + "\n"
        try indexLine.write(
            to: orcaHome.appendingPathComponent("session_index.jsonl"),
            atomically: true,
            encoding: .utf8)

        let cacheRoot = root.appendingPathComponent("cache", isDirectory: true)
        let orcaRoots = OrcaLocalPaths.codexSessionsRoots(environment: env)
        #expect(orcaRoots.count == 1)

        // Menu bar path and SpendDashboard .liveSystem path share the exact same CostUsageStore and rootsFingerprint.
        let fetcher = CostUsageFetcher(cacheRoot: cacheRoot, calendar: calendar)
        let menuSnapshot = try await fetcher.loadTokenResult(
            provider: .codex,
            environment: env,
            additionalCodexSessionsRoots: orcaRoots,
            now: now,
            forceRefresh: true,
            codexHomePath: primaryHome.path,
            historyDays: 30,
            allowPricingRefresh: false,
            refreshPricingInBackground: false,
            includePiSessions: false,
            bypassScannerDebounce: true,
            calendar: calendar).snapshot

        #expect(menuSnapshot.last30DaysTokens == 1800)
        let orcaSession = try #require(menuSnapshot.sessions.first { $0.sessionID == "orca-session-1" })
        #expect(orcaSession.title == "Orca Codex Thread Title")

        // SpendDashboard .liveSystem explicitly passes codexHomePath + additionalCodexSessionsRoots:
        // verify catch-up finishes cleanly without scope-mismatch and cached activity hits.
        var status = await fetcher.codexScanCatchUpStatus(
            codexHomePath: primaryHome.path,
            calendar: calendar,
            historyDays: 30,
            now: now,
            environment: env,
            additionalCodexSessionsRoots: orcaRoots)
        #expect(status.progressKey != "scope-mismatch")
        if status.pending {
            status = try await fetcher.advanceCodexScanCatchUp(
                now: now,
                codexHomePath: primaryHome.path,
                historyDays: 30,
                calendar: calendar,
                environment: env,
                additionalCodexSessionsRoots: orcaRoots).value
        }
        #expect(!status.pending)
        #expect(status.completionIsConfirmed)
        #expect(status.progressKey != "scope-mismatch")

        let activity = await fetcher.loadCachedCodexTokenActivity(
            now: now,
            codexHomePath: primaryHome.path,
            maximumDays: 30,
            calendar: calendar,
            additionalCodexSessionsRoots: orcaRoots)
        #expect(activity?.daily.first?.totalTokens == 1800)

        let cachedScoped = await fetcher.loadCachedCodexTokenSnapshotForScopedHome(
            now: now,
            codexHomePath: primaryHome.path,
            historyDays: 30,
            calendar: calendar,
            additionalCodexSessionsRoots: orcaRoots)
        #expect(cachedScoped?.last30DaysTokens == 1800)

        // Turning off additional roots scans only the primary home (1200 tokens).
        let primaryOnly = try await fetcher.loadTokenResult(
            provider: .codex,
            environment: env,
            additionalCodexSessionsRoots: [],
            now: now,
            forceRefresh: true,
            codexHomePath: primaryHome.path,
            historyDays: 30,
            allowPricingRefresh: false,
            refreshPricingInBackground: false,
            includePiSessions: false,
            bypassScannerDebounce: true,
            calendar: calendar).snapshot
        #expect(primaryOnly.last30DaysTokens == 1200)
    }

    @MainActor
    @Test
    func `orcaLocalHistoryEnabled defaults true and drives scope invalidation and dashboard liveSystem roots`() throws {
        let root = try self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let env = ["HOME": root.path]
        let orcaRoot = try #require(OrcaLocalPaths.dataDirectory(environment: env))
        let orcaSessions = orcaRoot.appendingPathComponent("codex-runtime-home/home/sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: orcaSessions, withIntermediateDirectories: true)

        let defaults = InMemoryUserDefaults()
        let settings = testSettingsStore(
            suiteName: "CodexOrcaDefaults-\(UUID().uuidString)",
            userDefaults: defaults,
            config: CodexBarConfig(providers: [
                ProviderConfig(id: .codex, enabled: true),
                ProviderConfig(id: .claude, enabled: true),
                ProviderConfig(id: .antigravity, enabled: true),
            ]))
        #expect(settings.orcaLocalHistoryEnabled == true)

        let store = UsageStore(
            fetcher: UsageFetcher(environment: env),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: env)

        let codexScopeOn = store.tokenSnapshotScopeSignature(for: .codex)
        let claudeDashScopeOn = store.spendDashboardTokenSnapshotScopeSignature(for: .claude)
        let agyDashScopeOn = store.spendDashboardTokenSnapshotScopeSignature(for: .antigravity)
        let configOn = SpendDashboardSource.configuration(settings: settings, store: store)
        #expect(configOn.orcaLocalHistoryEnabled == true)
        #expect(store.orcaCodexSessionsRoots(codexHomePath: nil).map(\.path) == [orcaSessions.standardizedFileURL.path])
        // Scoped managed/profile homes never include Orca roots.
        #expect(store.orcaCodexSessionsRoots(codexHomePath: "/tmp/managed-codex").isEmpty)

        settings.orcaLocalHistoryEnabled = false
        #expect(store.tokenSnapshotScopeSignature(for: .codex) != codexScopeOn)
        #expect(store.spendDashboardTokenSnapshotScopeSignature(for: .claude) != claudeDashScopeOn)
        #expect(store.spendDashboardTokenSnapshotScopeSignature(for: .antigravity) != agyDashScopeOn)
        let configOff = SpendDashboardSource.configuration(settings: settings, store: store)
        #expect(configOff.orcaLocalHistoryEnabled == false)
        #expect(configOff != configOn)
        #expect(store.orcaCodexSessionsRoots(codexHomePath: nil).isEmpty)

        // Explicit CODEX_HOME disables Orca Codex roots even when the global toggle is on.
        settings.orcaLocalHistoryEnabled = true
        let customStore = UsageStore(
            fetcher: UsageFetcher(environment: ["HOME": root.path, "CODEX_HOME": "/tmp/custom-codex"]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: ["HOME": root.path, "CODEX_HOME": "/tmp/custom-codex"])
        #expect(!customStore.shouldIncludeOrcaCodexSessions)
        #expect(customStore.orcaCodexSessionsRoots(codexHomePath: nil).isEmpty)
    }
}
