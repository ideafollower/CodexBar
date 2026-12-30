import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore
#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLite3)
import CSQLite3
#endif

struct AntigravityOrcaExtendedTests {
    private typealias Fixture = AntigravityLocalFixture

    private func addDatabase(
        _ fixture: Fixture,
        root: URL,
        session: String,
        name: String) throws
    {
        let source = try fixture.database(name, blobs: [Fixture.blob()])
        let directory = root.appendingPathComponent("\(session)/conversations", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent("\(name).db")
        try FileManager.default.moveItem(at: source, to: destination)
    }

    private func report(
        _ fixture: Fixture,
        homes: [String] = [],
        includeOrcaSessions: Bool = false,
        includeT3Sessions: Bool = false,
        estimateCost: Bool = false,
        sessionWindow: ClosedRange<String>? = nil) throws -> AntigravityLocalReader.DailyReportResult
    {
        try AntigravityLocalReader.makeDailyReportWithStatus(
            context: .init(
                environment: fixture.environment,
                additionalProfileHomes: homes,
                includeOrcaSessions: includeOrcaSessions,
                includeT3Sessions: includeT3Sessions),
            calendar: Fixture.calendar,
            estimateCost: estimateCost,
            sessionWindow: sessionWindow,
            clock: { 0 })
    }

    private static func duration(_ seconds: UInt64, nanos: UInt64 = 0) -> [UInt8] {
        Fixture.varint(1, seconds) + Fixture.varint(2, nanos)
    }

    private static func timestamp(_ seconds: UInt64, nanos: UInt64 = 0) -> [UInt8] {
        Fixture.varint(1, seconds) + Fixture.varint(2, nanos)
    }

    private static func mapEntry(key: String, value: String) -> [UInt8] {
        Fixture.message(1, Array(key.utf8)) + Fixture.message(2, Array(value.utf8))
    }

    private static func stepMeta(
        stepUUID: String? = nil,
        createdSeconds: UInt64,
        firstTokenSeconds: UInt64? = nil,
        completedSeconds: UInt64? = nil) -> [UInt8]
    {
        var meta = Fixture.message(1, Self.timestamp(createdSeconds))
        if let firstTokenSeconds {
            meta += Fixture.message(6, Self.timestamp(firstTokenSeconds))
        }
        if let completedSeconds {
            meta += Fixture.message(7, Self.timestamp(completedSeconds))
        }
        if let stepUUID {
            meta += Fixture.message(12, Array(stepUUID.utf8))
        }
        return meta
    }

    private static func createOrcaDB(
        at url: URL,
        generations: [(idx: Int64, blob: [UInt8])],
        steps: [(idx: Int64, stepType: Int, status: Int, metadata: [UInt8])] = []) throws
    {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        let db = try Fixture.open(url)
        defer { sqlite3_close(db) }
        try Fixture.execute(db, "CREATE TABLE gen_metadata (idx INTEGER PRIMARY KEY, data BLOB)")
        for gen in generations {
            try Fixture.insert(db, row: gen.idx, blob: gen.blob)
        }
        if !steps.isEmpty {
            try Fixture.execute(
                db,
                "CREATE TABLE steps (idx INTEGER PRIMARY KEY, step_type INTEGER, status INTEGER, metadata BLOB)")
            for step in steps {
                var statement: OpaquePointer?
                defer { sqlite3_finalize(statement) }
                try #require(sqlite3_prepare_v2(
                    db,
                    "INSERT INTO steps (idx, step_type, status, metadata) VALUES (?, ?, ?, ?)",
                    -1,
                    &statement,
                    nil) == SQLITE_OK)
                sqlite3_bind_int64(statement, 1, step.idx)
                sqlite3_bind_int64(statement, 2, Int64(step.stepType))
                sqlite3_bind_int64(statement, 3, Int64(step.status))
                let rc = step.metadata.withUnsafeBytes { bytes in
                    sqlite3_bind_blob(statement, 4, bytes.baseAddress, Int32(step.metadata.count), nil)
                    return sqlite3_step(statement)
                }
                try #require(rc == SQLITE_DONE)
            }
        }
    }

    private static func createSummaryDB(at url: URL, rows: [(id: String, title: String)]) throws {
        let db = try Fixture.open(url)
        defer { sqlite3_close(db) }
        try Fixture.execute(
            db,
            "CREATE TABLE conversation_summaries (conversation_id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '')")
        for row in rows {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            try #require(sqlite3_prepare_v2(
                db,
                "INSERT INTO conversation_summaries (conversation_id, title) VALUES (?, ?)",
                -1,
                &statement,
                nil) == SQLITE_OK)
            let prepared = try #require(statement)
            CostUsageStore.bind(row.id, to: prepared, at: 1)
            CostUsageStore.bind(row.title, to: prepared, at: 2)
            try #require(sqlite3_step(prepared) == SQLITE_DONE)
        }
    }

    @Test
    func `includeOrcaSessions discovers default Orca root and deduplicates with manual profile homes`() throws {
        let fixture = try Fixture()
        let root = fixture.root.appendingPathComponent("Library/Application Support/orca/agy-sessions")
        try fixture.database("primary", blobs: [Fixture.blob()])
        try self.addDatabase(fixture, root: root, session: "slot-1", name: "orca-conv")

        let off = try self.report(fixture, includeOrcaSessions: false)
        #expect(off.report.summary?.totalTokens == 187)

        let autoOn = try self.report(fixture, includeOrcaSessions: true)
        #expect(autoOn.coverage == .complete)
        #expect(autoOn.report.summary?.totalTokens == 374)

        // Listing the same Orca root in additionalProfileHomes must not double-count.
        let both = try self.report(fixture, homes: [root.path], includeOrcaSessions: true)
        #expect(both.coverage == .complete)
        #expect(both.report.summary?.totalTokens == 374)
    }

    @Test
    func `includeT3Sessions discovers t3 antigravity slots reads titles and deduplicates manual homes`() throws {
        let fixture = try Fixture()
        try fixture.database("primary", blobs: [Fixture.blob()])

        let slot = fixture.root.appendingPathComponent(
            ".t3/userdata/providers/antigravity/hash-slot-1",
            isDirectory: true)
        let acpDir = slot.appendingPathComponent("antigravity-acp", isDirectory: true)
        let conversations = acpDir.appendingPathComponent("conversations", isDirectory: true)
        try FileManager.default.createDirectory(at: conversations, withIntermediateDirectories: true)
        let sourceDB = try fixture.database("t3-conv-1", blobs: [Fixture.blob()])
        try FileManager.default.moveItem(at: sourceDB, to: conversations.appendingPathComponent("t3-conv-1.db"))
        try Self.createSummaryDB(
            at: acpDir.appendingPathComponent("conversation_summaries.db"),
            rows: [(id: "t3-conv-1", title: "T3 Code Session Title")])

        let off = try self.report(fixture, includeT3Sessions: false)
        #expect(off.report.summary?.totalTokens == 187)

        let autoOn = try self.report(fixture, includeT3Sessions: true)
        #expect(autoOn.coverage == .complete)
        #expect(autoOn.report.summary?.totalTokens == 374)
        #expect(autoOn.sessions.first(where: { $0.sessionID == "t3-conv-1" })?.title == "T3 Code Session Title")

        // Listing the same T3 slot in additionalProfileHomes must not double-count.
        let both = try self.report(fixture, homes: [slot.path], includeT3Sessions: true)
        #expect(both.coverage == .complete)
        #expect(both.report.summary?.totalTokens == 374)

        let scopeOff = CostUsageFetcher.antigravityHistoryScope(
            environment: fixture.environment,
            additionalProfileHomes: [],
            includeOrcaSessions: false,
            includeT3Sessions: false)
        let scopeOn = CostUsageFetcher.antigravityHistoryScope(
            environment: fixture.environment,
            additionalProfileHomes: [],
            includeOrcaSessions: false,
            includeT3Sessions: true)
        #expect(scopeOff != scopeOn)
        #expect(scopeOn.contains("hash-slot-1/antigravity-acp/conversations"))
    }

    @Test
    @MainActor
    func `t3AntigravityLocalHistoryEnabled defaults true and updates dashboard configuration`() {
        let settings = testSettingsStore(suiteName: "AntigravityT3SettingsTests")
        let store = UsageStore(fetcher: UsageFetcher(), browserDetection: BrowserDetection(), settings: settings)
        #expect(settings.t3AntigravityLocalHistoryEnabled == true)
        let revisionBefore = settings.costUsageSettingsRevision
        let configOn = SpendDashboardSource.configuration(settings: settings, store: store)
        #expect(configOn.t3AntigravityLocalHistoryEnabled == true)

        settings.t3AntigravityLocalHistoryEnabled = false
        #expect(settings.costUsageSettingsRevision == revisionBefore &+ 1)
        let configOff = SpendDashboardSource.configuration(settings: settings, store: store)
        #expect(configOff.t3AntigravityLocalHistoryEnabled == false)
        #expect(!configOn.hasSameSourceInputs(as: configOff))
        #expect(configOn.menuOwnershipFingerprint != configOff.menuOwnershipFingerprint)
    }

    @Test
    func `protobuf decodes cacheWrite isolates fallback and degrades malformed timing softly`() throws {
        // 1) Reasoning-only turn with field 3 == field 9 (100), field 10 omitted: must NOT double-count.
        let reasoningOnlyUsage = Fixture.varint(2, 50)
            + Fixture.varint(3, 100)
            + Fixture.varint(4, 25)
            + Fixture.varint(5, 10)
            + Fixture.varint(9, 100)
        let reasoningOnlyTurn = try #require(try AntigravityProtoReader.parseTurn(
            Fixture.message(1, Fixture.message(4, reasoningOnlyUsage))))
        #expect(reasoningOnlyTurn.usage?.newInput == 50)
        #expect(reasoningOnlyTurn.usage?.cacheWrite == 25)
        #expect(reasoningOnlyTurn.usage?.cacheRead == 10)
        #expect(reasoningOnlyTurn.usage?.reasoning == 100)
        #expect(reasoningOnlyTurn.usage?.output == 0)

        // 2) Legacy turn with only field 3 (42), no field 9/10: falls back to output = 42.
        let legacyUsage = Fixture.varint(2, 20) + Fixture.varint(3, 42)
        let legacyTurn = try #require(try AntigravityProtoReader.parseTurn(
            Fixture.message(1, Fixture.message(4, legacyUsage))))
        #expect(legacyTurn.usage?.output == 42)
        #expect(legacyTurn.usage?.reasoning == 0)

        // 3) Zero-token primary #4 preserves botID/modelID/responseID when merging token counts from #17.#2.
        let zeroPrimary = Fixture.varint(1, 1298)
            + Fixture.message(7, Array("primary-bot".utf8))
            + Fixture.message(11, Array("primary-resp".utf8))
        let fallbackPayload = Fixture.varint(1, 9999)
            + Fixture.varint(2, 120)
            + Fixture.varint(4, 30)
            + Fixture.varint(10, 45)
            + Fixture.message(7, Array("fallback-bot".utf8))
            + Fixture.message(11, Array("fallback-resp".utf8))
        let mergedChat = Fixture.message(4, zeroPrimary)
            + Fixture.message(17, Fixture.message(2, fallbackPayload))
        let mergedTurn = try #require(try AntigravityProtoReader.parseTurn(Fixture.message(1, mergedChat)))
        #expect(mergedTurn.usage?.newInput == 120)
        #expect(mergedTurn.usage?.cacheWrite == 30)
        #expect(mergedTurn.usage?.output == 45)
        #expect(mergedTurn.usage?.modelID == 1298)
        #expect(mergedTurn.usage?.botID == "primary-bot")
        #expect(mergedTurn.usage?.responseID == "primary-resp")

        // 4) Corrupted duration (#11/#12) and malformed #20 degrade softly without dropping billing.
        let badDurationChat = Fixture.message(4, Fixture.varint(2, 100) + Fixture.varint(10, 20))
            + Fixture.message(9, Fixture.message(4, Self.timestamp(1_787_832_000)))
            + Fixture.message(11, Fixture.varint(1, UInt64(bitPattern: -5)))
            + Fixture.message(12, Fixture.varint(1, 99999))
            + Fixture.message(20, [0xFF, 0xFF])
            + Fixture.message(19, Array("gemini-3.1-pro-high".utf8))
        let softTurn = try #require(try AntigravityProtoReader.parseTurn(Fixture.message(1, badDurationChat)))
        #expect(softTurn.usage?.newInput == 100)
        #expect(softTurn.usage?.output == 20)
        #expect(softTurn.ttftMs == nil)
        #expect(softTurn.streamMs == nil)
        #expect(softTurn.requestID == nil)
    }

    @Test
    func `stepIndices recovers generation step ignores sibling tool step and reads titles`() throws {
        let fixture = try Fixture()
        let slotDir = fixture.root
            .appendingPathComponent("Library/Application Support/orca/agy-sessions/slot-real", isDirectory: true)
        let dbURL = slotDir.appendingPathComponent("conversations/conv-perf.db")

        // Row 0: no stepUUID, packed stepIndices [1, 2], where idx=1 is LLM step (type 15, status 3 OK)
        // and idx=2 is a failed sibling tool step (type 132, status 6). Must keep perf sample!
        let usage0 = Fixture.varint(2, 100) + Fixture.varint(4, 40) + Fixture.varint(5, 60)
            + Fixture.varint(9, 20) + Fixture.varint(10, 80)
        let chat0 = Fixture.message(4, usage0)
            + Fixture.message(11, Self.duration(0, nanos: 500_000_000)) // 500ms ttft
            + Fixture.message(12, Self.duration(2, nanos: 0)) // 2000ms stream -> 2500ms total
            + Fixture.message(19, Array("gemini-3.1-pro-high".utf8))
            + Fixture.message(20, Self.mapEntry(key: "request_id", value: "req-unique-1"))
        let root0 = Fixture.message(2, [0x01, 0x02]) + Fixture.message(1, chat0)

        // Row 1: duplicate request_id with identical payload -> deduplicated cleanly.
        let root1 = root0

        // Row 2: unpacked repeated varint stepIndices [3], missing #11/#12 -> falls back to steps #6/#7,
        // and LLM step is OK (type 15, status 3).
        let usage2 = Fixture.varint(2, 50) + Fixture.varint(10, 50)
        let chat2 = Fixture.message(4, usage2) + Fixture.message(19, Array("gemini-3.1-pro".utf8))
        let root2 = Fixture.varint(2, 3) + Fixture.message(1, chat2)

        // Row 3: LLM generation step itself failed (type 15, status 6) -> tokens counted, perf sample excluded.
        let usage3 = Fixture.varint(2, 30) + Fixture.varint(10, 10)
        let chat3 = Fixture.message(4, usage3)
            + Fixture.message(11, Self.duration(1))
            + Fixture.message(12, Self.duration(1))
            + Fixture.message(19, Array("gemini-3.1-pro".utf8))
        let root3 = Fixture.varint(2, 4) + Fixture.message(1, chat3)

        try Self.createOrcaDB(
            at: dbURL,
            generations: [(0, root0), (1, root1), (2, root2), (3, root3)],
            steps: [
                (1, 15, 3, Self.stepMeta(createdSeconds: 1_787_832_000)),
                (2, 132, 6, Self.stepMeta(createdSeconds: 1_787_832_005)),
                (3, 15, 3, Self.stepMeta(
                    createdSeconds: 1_787_832_100,
                    firstTokenSeconds: 1_787_832_101,
                    completedSeconds: 1_787_832_105)),
                (4, 15, 6, Self.stepMeta(createdSeconds: 1_787_832_200)),
            ])
        try Self.createSummaryDB(
            at: slotDir.appendingPathComponent("conversation_summaries.db"),
            rows: [("conv-perf", "  Refactor Orca SQLite Reader  ")])

        let result = try self.report(fixture, includeOrcaSessions: true)
        #expect(result.coverage == .complete)
        // Only the 1 conversation DB handle counts in main scan statistics; summary DB uses an isolated budget.
        #expect(result.statistics.sqliteHandlesOpened == 1)
        #expect(result.statistics.sqliteHandlesClosed == 1)
        // Row 0 (300) + Row 2 (100) + Row 3 (40) = 440 tokens; Row 1 deduped by request_id.
        #expect(result.report.summary?.totalTokens == 440)
        #expect(result.report.data.first?.cacheCreationTokens == 40)

        let session = try #require(result.sessions.first { $0.sessionID == "conv-perf" })
        #expect(session.title == "Refactor Orca SQLite Reader")
        // Session inputTokens includes newInput (180) + cacheRead (60) + cacheWrite (40) = 280.
        #expect(session.inputTokens == 280)
        #expect(session.cachedInputTokens == 60)
        // Session outputTokens includes output (140) + reasoning (20) = 160.
        #expect(session.outputTokens == 160)
        #expect(session.reasoningTokens == 20)
        #expect(session.totalTokens == 440)
        #expect(session.requestCount == 3)
        // Only rows 0 and 2 produce performance samples (row 3's LLM step failed; row 0's tool step failure ignored).
        #expect(session.turnPerformanceSamples.count == 2)
        let firstSample = session.turnPerformanceSamples[0]
        #expect(firstSample.durationMilliseconds == 2500)
        #expect(firstSample.firstTokenMilliseconds == 500)
        #expect(firstSample.outputTokens == 100)
        #expect(firstSample.model == "gemini-3.1-pro")
        #expect(firstSample.reasoningEffort == "high")
        #expect(firstSample.inputTokens == 200)
        #expect(firstSample.cachedInputTokens == 60)

        let fallbackSample = session.turnPerformanceSamples[1]
        #expect(fallbackSample.durationMilliseconds == 5000)
        #expect(fallbackSample.firstTokenMilliseconds == 1000)
        #expect(fallbackSample.outputTokens == 50)
        #expect(fallbackSample.reasoningEffort == nil)
    }

    @Test
    func `windowed sessions match windowed daily summary and CLI supports antigravity session grouping`() async throws {
        let fixture = try Fixture()
        // One conversation spanning 2026-08-01 (outside 7d window) and 2026-08-27 (inside 7d window).
        let oldSeconds: UInt64 = 1_785_585_600 // 2026-08-01 12:00 UTC
        let recentSeconds: UInt64 = 1_787_832_000 // 2026-08-27 12:00 UTC
        try fixture.database("long-conv", blobs: [
            Fixture.blob(input: 500, output: 100, cacheRead: 0, reasoning: 0, seconds: oldSeconds),
            Fixture.blob(input: 100, output: 30, cacheRead: 50, reasoning: 7, seconds: recentSeconds),
        ])

        var options = CostUsageScanner.Options()
        options.calendar = Fixture.calendar
        options.cacheRoot = fixture.root.appendingPathComponent("cache")
        let snapshot7d = try await CostUsageFetcher.loadTokenSnapshot(
            provider: .antigravity,
            environment: fixture.environment,
            now: Fixture.now,
            forceRefresh: true,
            historyDays: 7,
            allowPricingRefresh: false,
            refreshPricingInBackground: false,
            includePiSessions: false,
            scannerOptions: options)
        #expect(snapshot7d.last30DaysTokens == 187)
        #expect(snapshot7d.sessions.count == 1)
        #expect(snapshot7d.sessions[0].totalTokens == 187)
        #expect(snapshot7d.sessions[0].requestCount == 1)

        // CLI session grouping works for Antigravity (even when unpriced), while project grouping skips it.
        #expect(CodexBarCLI.costProviders([.antigravity], groupBy: .session, format: .text) == [.antigravity])
        #expect(CodexBarCLI.costProviders([.antigravity], groupBy: .project, format: .text).isEmpty)
        let rendered = CodexBarCLI.renderCostText(
            provider: .antigravity,
            snapshot: snapshot7d,
            groupBy: .session,
            useColor: false,
            calendar: Fixture.calendar)
        #expect(rendered.contains("Conversations (Last 7 days):"))
        #expect(rendered.contains("Session long-conv:"))
        #expect(rendered.contains("187 tokens"))
    }

    @MainActor
    @Test
    func `antigravity native performance works in dashboard and menu without tool source`() throws {
        let now = try #require(CostUsageScanner.dateFromTimestamp("2026-05-10T12:00:00Z"))
        let sample = try #require(CostUsageTurnPerformanceSample(
            completedAt: now,
            outputTokens: 250,
            durationMilliseconds: 2500,
            firstTokenMilliseconds: 300,
            model: "gemini-3.1-pro",
            reasoningEffort: "high",
            inputTokens: 1000,
            cachedInputTokens: 600))
        let session = CostUsageSessionBreakdown(
            sessionID: "agy-1",
            lastActivity: now,
            inputTokens: 1000,
            cachedInputTokens: 600,
            outputTokens: 250,
            totalTokens: 1250,
            requestCount: 1,
            costUSD: 0.01,
            modelBreakdowns: [],
            turnPerformanceSamples: [sample])
        let snapshot = CostUsageTokenSnapshot(
            sessionTokens: 1250,
            sessionCostUSD: 0.01,
            last30DaysTokens: 1250,
            last30DaysCostUSD: 0.01,
            daily: [.init(
                date: "2026-05-10",
                inputTokens: 1000,
                outputTokens: 250,
                totalTokens: 1250,
                costUSD: 0.01,
                modelsUsed: nil,
                modelBreakdowns: nil)],
            sessions: [session],
            updatedAt: now)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let model = SpendDashboardModel.build(
            inputs: [.init(
                provider: .antigravity,
                displayName: "Antigravity",
                snapshot: snapshot,
                sourceKind: .native)],
            requestedDays: 30,
            now: now,
            calendar: calendar)
        let row = try #require(model.groups.first?.sessions.first)
        #expect(row.turnPerformance?.sampleCount == 1)
        #expect(row.turnPerformance?.outputTokensPerSecond == 100)
        #expect(row.usage.toolActivitySource == nil)
        #expect(CostHistoryChartMenuView.showsLocalBreakdowns(provider: .antigravity))

        let emptySnapshot = CostUsageTokenSnapshot(
            sessionTokens: 100,
            sessionCostUSD: 0.01,
            last30DaysTokens: 100,
            last30DaysCostUSD: 0.01,
            daily: [],
            sessions: [CostUsageSessionBreakdown(
                sessionID: "agy-1",
                lastActivity: now,
                inputTokens: 50,
                cachedInputTokens: 0,
                outputTokens: 50,
                totalTokens: 100,
                requestCount: 1,
                costUSD: 0.01,
                modelBreakdowns: [],
                turnPerformanceSamples: [])],
            updatedAt: now)
        let timedSnapshot = CostUsageTokenSnapshot(
            sessionTokens: 100,
            sessionCostUSD: 0.01,
            last30DaysTokens: 100,
            last30DaysCostUSD: 0.01,
            daily: [],
            sessions: [CostUsageSessionBreakdown(
                sessionID: "agy-1",
                lastActivity: now,
                inputTokens: 50,
                cachedInputTokens: 0,
                outputTokens: 50,
                totalTokens: 100,
                requestCount: 1,
                costUSD: 0.01,
                modelBreakdowns: [],
                turnPerformanceSamples: [sample])],
            updatedAt: now)
        #expect(SpendDashboardSource.snapshotRevision(emptySnapshot)
            != SpendDashboardSource.snapshotRevision(timedSnapshot))
    }

    @Test
    func `orca standalone strings resolve English and Simplified Chinese`() {
        #expect(OrcaStrings.includeOrcaLocalUsageTitle == "Include Orca local usage")
        #expect(OrcaStrings.additionalClaudeConfigHomesTitle == "Additional Claude config homes")
        CodexBarLocalizationOverride.$appLanguage.withValue("zh-Hans") {
            #expect(OrcaStrings.includeOrcaLocalUsageTitle == "包含 Orca 本地用量")
            #expect(OrcaStrings.additionalClaudeConfigHomesTitle == "额外的 Claude 配置目录")
        }
    }
}
