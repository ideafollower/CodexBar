import Foundation
#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLite3)
import CSQLite3
#endif

extension AntigravityLocalReader {
    private static let maxTurnDurationMilliseconds = 3_600_000
    private static let maxSummaryDatabases = 64
    private static let maxSummaryDatabaseBytes = 4 * 1024 * 1024
    private static let summaryTitleQueryBatchSize = 100
    private static let performanceEffortSuffixes = ["-xhigh", "-high", "-medium", "-low"]

    struct OrcaResponseIdentity: Hashable {
        enum Kind: Hashable {
            case response
            case request
        }

        let session: String
        let kind: Kind
        let id: String
    }

    private struct SessionModelAccumulator {
        var newInput = 0
        var cacheRead = 0
        var cacheWrite = 0
        var output = 0
        var reasoning = 0
        var total = 0
        var requestCount = 0
        var costUSD: Double?
        var overflowed = false

        mutating func add(
            event: Event,
            usage: AntigravityProtoReader.ParsedUsage,
            costUSD: Double?)
        {
            if let nextInput = AntigravityLocalReader.checkedAdd(self.newInput, usage.newInput),
               let nextRead = AntigravityLocalReader.checkedAdd(self.cacheRead, usage.cacheRead),
               let nextWrite = AntigravityLocalReader.checkedAdd(self.cacheWrite, event.cacheWrite),
               let nextOutput = AntigravityLocalReader.checkedAdd(self.output, usage.output),
               let nextReasoning = AntigravityLocalReader.checkedAdd(self.reasoning, usage.reasoning),
               let nextTotal = AntigravityLocalReader.checkedAdd(self.total, event.total),
               let nextRequests = AntigravityLocalReader.checkedAdd(self.requestCount, 1)
            {
                self.newInput = nextInput
                self.cacheRead = nextRead
                self.cacheWrite = nextWrite
                self.output = nextOutput
                self.reasoning = nextReasoning
                self.total = nextTotal
                self.requestCount = nextRequests
            } else {
                self.overflowed = true
            }
            self.costUSD = AntigravityLocalReader.sumCosts(self.costUSD, costUSD)
        }

        func breakdown(modelName: String) -> CostUsageDailyReport.ModelBreakdown {
            let inputTokens = self.overflowed
                ? nil : CheckedSum.integers([self.newInput, self.cacheRead, self.cacheWrite])
            let outputTokens = self.overflowed ? nil : CheckedSum.integers([self.output, self.reasoning])
            return .init(
                modelName: modelName,
                costUSD: self.costUSD,
                totalTokens: self.overflowed ? nil : self.total,
                requestCount: self.overflowed ? nil : self.requestCount,
                inputTokens: inputTokens,
                outputTokens: outputTokens,
                cacheReadTokens: self.overflowed ? nil : self.cacheRead,
                cacheCreationTokens: self.overflowed ? nil : self.cacheWrite,
                reasoningTokens: self.overflowed ? nil : self.reasoning)
        }
    }

    struct SessionAccumulator {
        private var newInput = 0
        private var cacheRead = 0
        private var cacheWrite = 0
        private var output = 0
        private var reasoning = 0
        private var total = 0
        private var requestCount = 0
        private var hasWindowEvent = false
        private var costUSD: Double?
        private var lastActivityMs: Int64?
        private var overflowed = false
        private var models: [String: SessionModelAccumulator] = [:]
        private var performanceSamples: [CostUsageTurnPerformanceSample] = []

        mutating func addWindowEvent(
            event: Event,
            usage: AntigravityProtoReader.ParsedUsage,
            costUSD: Double?,
            modelName: String,
            unattributedZero: Bool)
        {
            guard let timestampMs = event.turn.timestampMs else { return }
            self.hasWindowEvent = true
            self.lastActivityMs = max(self.lastActivityMs ?? timestampMs, timestampMs)
            if let nextInput = AntigravityLocalReader.checkedAdd(self.newInput, usage.newInput),
               let nextRead = AntigravityLocalReader.checkedAdd(self.cacheRead, usage.cacheRead),
               let nextWrite = AntigravityLocalReader.checkedAdd(self.cacheWrite, event.cacheWrite),
               let nextOutput = AntigravityLocalReader.checkedAdd(self.output, usage.output),
               let nextReasoning = AntigravityLocalReader.checkedAdd(self.reasoning, usage.reasoning),
               let nextTotal = AntigravityLocalReader.checkedAdd(self.total, event.total),
               let nextRequests = AntigravityLocalReader.checkedAdd(self.requestCount, 1)
            {
                self.newInput = nextInput
                self.cacheRead = nextRead
                self.cacheWrite = nextWrite
                self.output = nextOutput
                self.reasoning = nextReasoning
                self.total = nextTotal
                self.requestCount = nextRequests
            } else {
                self.overflowed = true
            }
            self.costUSD = AntigravityLocalReader.sumCosts(self.costUSD, costUSD)
            if !unattributedZero {
                self.models[modelName, default: SessionModelAccumulator()].add(
                    event: event,
                    usage: usage,
                    costUSD: costUSD)
            }
        }

        mutating func addPerformanceSample(_ sample: CostUsageTurnPerformanceSample) {
            self.performanceSamples.append(sample)
            let sampleMs = Int64(sample.completedAt.timeIntervalSince1970 * 1000)
            if !self.hasWindowEvent {
                self.lastActivityMs = max(self.lastActivityMs ?? sampleMs, sampleMs)
            }
        }

        func breakdown(sessionID: String) -> CostUsageSessionBreakdown? {
            guard self.hasWindowEvent || !self.performanceSamples.isEmpty else { return nil }
            let lastActivity = Date(timeIntervalSince1970: Double(self.lastActivityMs ?? 0) / 1000)
            if !self.hasWindowEvent {
                return CostUsageSessionBreakdown(
                    sessionID: sessionID,
                    lastActivity: lastActivity,
                    inputTokens: nil,
                    cachedInputTokens: nil,
                    outputTokens: nil,
                    reasoningTokens: nil,
                    totalTokens: nil,
                    requestCount: nil,
                    costUSD: nil,
                    modelBreakdowns: [],
                    turnPerformanceSamples: self.performanceSamples)
            }
            let inputTokens = self.overflowed
                ? nil : CheckedSum.integers([self.newInput, self.cacheRead, self.cacheWrite])
            let outputTokens = self.overflowed ? nil : CheckedSum.integers([self.output, self.reasoning])
            let sortedModels = CostUsageDailyReport.sortedModelBreakdowns(
                self.models.map { $0.value.breakdown(modelName: $0.key) })
            return CostUsageSessionBreakdown(
                sessionID: sessionID,
                lastActivity: lastActivity,
                inputTokens: inputTokens,
                cachedInputTokens: self.overflowed ? nil : self.cacheRead,
                outputTokens: outputTokens,
                reasoningTokens: self.overflowed ? nil : self.reasoning,
                totalTokens: self.overflowed ? nil : self.total,
                requestCount: self.overflowed ? nil : self.requestCount,
                costUSD: self.costUSD,
                modelBreakdowns: sortedModels,
                turnPerformanceSamples: self.performanceSamples)
        }
    }

    static func orcaResponseIdentity(for event: Event) -> OrcaResponseIdentity? {
        if let responseID = event.turn.usage?.responseID {
            return OrcaResponseIdentity(session: event.session, kind: .response, id: responseID)
        }
        if let requestID = event.turn.requestID {
            return OrcaResponseIdentity(session: event.session, kind: .request, id: requestID)
        }
        return nil
    }

    static func orcaRecordSessionEvent(
        _ event: Event,
        entry: CostUsageDailyReport.Entry,
        resolvedModel: String,
        unattributedZero: Bool,
        sessionWindow: ClosedRange<String>?,
        calendar: Calendar,
        into accumulators: inout [String: SessionAccumulator])
    {
        guard let usage = event.turn.usage else { return }
        if sessionWindow?.contains(entry.date) ?? true {
            accumulators[event.session, default: SessionAccumulator()].addWindowEvent(
                event: event,
                usage: usage,
                costUSD: entry.costUSD,
                modelName: resolvedModel,
                unattributedZero: unattributedZero)
        }
        if let sample = self.orcaTurnPerformanceSample(for: event, resolvedModel: resolvedModel) {
            let completionDay = CostUsageLocalDay.key(from: sample.completedAt, calendar: calendar)
            if sessionWindow?.contains(completionDay) ?? true {
                accumulators[event.session, default: SessionAccumulator()].addPerformanceSample(sample)
            }
        }
    }

    static func orcaFinalizeSessions(
        from accumulators: [String: SessionAccumulator],
        databasePaths: [URL],
        parentBudget: Budget) throws -> [CostUsageSessionBreakdown]
    {
        var sessions = accumulators.compactMap { sessionID, accumulator in
            accumulator.breakdown(sessionID: sessionID)
        }
        .sorted { lhs, rhs in
            if lhs.lastActivity != rhs.lastActivity {
                return lhs.lastActivity > rhs.lastActivity
            }
            return lhs.sessionID > rhs.sessionID
        }
        guard !sessions.isEmpty, !databasePaths.isEmpty else { return sessions }
        let titles = try self.orcaLoadConversationSummaryTitles(
            sessionIDs: Set(sessions.map(\.sessionID)),
            databasePaths: databasePaths,
            parentBudget: parentBudget)
        guard !titles.isEmpty else { return sessions }
        sessions = sessions.map { session in
            guard let title = titles[session.sessionID] else { return session }
            return session.withTitle(title)
        }
        return sessions
    }

    private static func orcaPerformanceModelAndEffort(from resolvedModel: String) -> (model: String?, effort: String?) {
        guard resolvedModel != "unknown" else { return (nil, nil) }
        let lowered = resolvedModel.lowercased()
        for suffix in self.performanceEffortSuffixes where lowered.hasSuffix(suffix) {
            let base = String(resolvedModel.dropLast(suffix.count))
            guard !base.isEmpty else { continue }
            return (base, String(suffix.dropFirst()))
        }
        return (resolvedModel, nil)
    }

    private static func orcaTurnPerformanceSample(
        for event: Event,
        resolvedModel: String) -> CostUsageTurnPerformanceSample?
    {
        guard !event.turn.stepFailedOrCanceled,
              let usage = event.turn.usage,
              let timestampMs = event.turn.timestampMs,
              let outputTokens = CheckedSum.integers([usage.output, usage.reasoning])
        else { return nil }

        let durationMs: Int
        let firstTokenMs: Int?
        if let ttft = event.turn.ttftMs,
           let stream = event.turn.streamMs,
           let total = self.checkedAdd(ttft, stream),
           total > 0, total <= self.maxTurnDurationMilliseconds
        {
            durationMs = total
            firstTokenMs = ttft
        } else if let completedAtMs = event.turn.stepCompletedAtMs,
                  completedAtMs > timestampMs,
                  let delta = Int(exactly: completedAtMs - timestampMs),
                  delta > 0, delta <= self.maxTurnDurationMilliseconds
        {
            durationMs = delta
            if let firstTokenAtMs = event.turn.stepFirstTokenAtMs,
               firstTokenAtMs >= timestampMs, firstTokenAtMs <= completedAtMs,
               let ttftDelta = Int(exactly: firstTokenAtMs - timestampMs)
            {
                firstTokenMs = ttftDelta
            } else if let ttft = event.turn.ttftMs, (0...delta).contains(ttft) {
                firstTokenMs = ttft
            } else {
                firstTokenMs = nil
            }
        } else {
            return nil
        }

        let completedAt = Date(timeIntervalSince1970: Double(timestampMs + Int64(durationMs)) / 1000)
        let totalInput = CheckedSum.integers([usage.newInput, usage.cacheRead, event.cacheWrite])
        let cachedInput = totalInput != nil ? usage.cacheRead : nil
        let (sampleModel, effort) = self.orcaPerformanceModelAndEffort(from: resolvedModel)
        return CostUsageTurnPerformanceSample(
            completedAt: completedAt,
            outputTokens: outputTokens,
            durationMilliseconds: durationMs,
            firstTokenMilliseconds: firstTokenMs,
            model: sampleModel,
            reasoningEffort: effort,
            inputTokens: totalInput,
            cachedInputTokens: cachedInput)
    }

    /// Reads optional session titles from sibling `conversation_summaries.db` files using an isolated
    /// bounded budget so main scan handle counts, statistics, and coverage remain untouched.
    private static func orcaLoadConversationSummaryTitles(
        sessionIDs: Set<String>,
        databasePaths: [URL],
        parentBudget: Budget) throws -> [String: String]
    {
        #if canImport(SQLite3) || canImport(CSQLite3)
        guard !sessionIDs.isEmpty else { return [:] }
        var sessionIDsBySummaryURL: [URL: Set<String>] = [:]
        for dbURL in databasePaths {
            let sessionID = dbURL.deletingPathExtension().lastPathComponent
            guard sessionIDs.contains(sessionID) else { continue }
            let dbDir = dbURL.deletingLastPathComponent()
            let slotDir = dbDir.lastPathComponent == "conversations"
                ? dbDir.deletingLastPathComponent()
                : dbDir
            guard (try? slotDir.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { continue }
            let summaryURL = slotDir
                .appendingPathComponent("conversation_summaries.db", isDirectory: false)
                .standardizedFileURL
            guard let values = try? summaryURL.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                values.isRegularFile == true,
                values.isSymbolicLink != true,
                let size = values.fileSize,
                size > 0, size <= self.maxSummaryDatabaseBytes
            else { continue }
            sessionIDsBySummaryURL[summaryURL, default: []].insert(sessionID)
        }
        guard !sessionIDsBySummaryURL.isEmpty else { return [:] }

        let elapsed = max(0, parentBudget.clock() - parentBudget.started)
        let remaining = parentBudget.limits.duration - elapsed
        guard remaining > 0 else { return [:] }
        var summaryLimits = Limits()
        summaryLimits.databases = self.maxSummaryDatabases
        summaryLimits.databaseBytes = self.maxSummaryDatabaseBytes
        summaryLimits.bytes = self.maxSummaryDatabaseBytes
        summaryLimits.duration = remaining
        let summaryBudget = Budget(
            limits: summaryLimits,
            clock: parentBudget.clock,
            cancellation: parentBudget.cancellation)

        var titles: [String: String] = [:]
        var openedCount = 0
        for summaryURL in sessionIDsBySummaryURL.keys.sorted(by: { $0.path < $1.path }) {
            guard openedCount < self.maxSummaryDatabases else { break }
            try parentBudget.cancellation()
            let remainingIDs = (sessionIDsBySummaryURL[summaryURL] ?? []).filter { titles[$0] == nil }.sorted()
            guard !remainingIDs.isEmpty else { continue }
            openedCount += 1
            do {
                let found = try self.orcaReadConversationSummaryTitles(
                    from: summaryURL,
                    sessionIDs: remainingIDs,
                    budget: summaryBudget)
                for (id, title) in found where titles[id] == nil {
                    titles[id] = title
                }
            } catch ScanFailure.exhausted, ScanFailure.schemaExhausted {
                break
            } catch ScanFailure.invalid {
                continue
            }
        }
        return titles
        #else
        return [:]
        #endif
    }

    #if canImport(SQLite3) || canImport(CSQLite3)
    private static func orcaReadConversationSummaryTitles(
        from url: URL,
        sessionIDs: [String],
        budget: Budget) throws -> [String: String]
    {
        let attempt = try self.orcaReadConversationSummaryTitles(
            from: url, sessionIDs: sessionIDs, mode: .readOnly, budget: budget)
        guard attempt.cannotOpen, let before = SQLiteIdleDatabaseState.read(at: url) else {
            return attempt.titles
        }
        let immutable = try self.orcaReadConversationSummaryTitles(
            from: url, sessionIDs: sessionIDs, mode: .immutable, budget: budget)
        guard SQLiteIdleDatabaseState.read(at: url) == before else { return [:] }
        return immutable.titles
    }

    private static func orcaReadConversationSummaryTitles(
        from url: URL,
        sessionIDs: [String],
        mode: OpenMode,
        budget: Budget) throws -> (titles: [String: String], cannotOpen: Bool)
    {
        budget.beginDatabase()
        let opened = self.openDatabase(url, mode: mode, budget: budget)
        guard let database = opened.database else {
            return ([:], opened.status == SQLITE_CANTOPEN)
        }
        defer {
            if sqlite3_close(database) == SQLITE_OK {
                budget.statistics.sqliteHandlesClosed += 1
            }
        }
        sqlite3_busy_timeout(database, 50)
        sqlite3_limit(database, SQLITE_LIMIT_LENGTH, Int32(64 * 1024))
        guard sqlite3_exec(database, "BEGIN DEFERRED", nil, nil, nil) == SQLITE_OK else {
            return ([:], sqlite3_errcode(database) == SQLITE_CANTOPEN)
        }
        defer { sqlite3_exec(database, "ROLLBACK", nil, nil, nil) }

        let inspection = try self.inspectSQLiteTable(
            database,
            table: "conversation_summaries",
            payloadColumn: "title",
            requiredColumns: ["conversation_id", "title"],
            budget: budget)
        guard inspection.support == .supported else {
            return ([:], sqlite3_errcode(database) == SQLITE_CANTOPEN)
        }

        var titles: [String: String] = [:]
        var index = 0
        while index < sessionIDs.count {
            try budget.check()
            let end = min(index + self.summaryTitleQueryBatchSize, sessionIDs.count)
            let batch = Array(sessionIDs[index..<end])
            index = end
            let placeholders = Array(repeating: "?", count: batch.count).joined(separator: ", ")
            let sql = """
            SELECT conversation_id, substr(title, 1, 256)
            FROM main.conversation_summaries
            WHERE conversation_id IN (\(placeholders))
            """
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
                  let statement
            else { continue }
            for (offset, sessionID) in batch.enumerated() {
                CostUsageStore.bind(sessionID, to: statement, at: Int32(offset + 1))
            }
            while true {
                try budget.check()
                let step = sqlite3_step(statement)
                if step == SQLITE_DONE { break }
                guard step == SQLITE_ROW else { break }
                try budget.chargeRow()
                guard sqlite3_column_type(statement, 0) == SQLITE_TEXT,
                      sqlite3_column_type(statement, 1) == SQLITE_TEXT,
                      let idPtr = sqlite3_column_text(statement, 0),
                      let titlePtr = sqlite3_column_text(statement, 1)
                else { continue }
                let idBytes = Int(sqlite3_column_bytes(statement, 0))
                let titleBytes = Int(sqlite3_column_bytes(statement, 1))
                try budget.chargeBytes(idBytes + titleBytes)
                guard let id = String(bytes: UnsafeBufferPointer(start: idPtr, count: idBytes), encoding: .utf8),
                      let rawTitle = String(
                          bytes: UnsafeBufferPointer(start: titlePtr, count: titleBytes), encoding: .utf8)
                else { continue }
                let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    titles[id] = trimmed
                }
            }
        }
        return (titles, false)
    }
    #endif
}
