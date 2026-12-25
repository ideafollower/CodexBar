import Foundation
#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLite3)
import CSQLite3
#endif

extension AntigravityLocalReader {
    private static let llmGenerationStepType = 15

    static func readDatabases(_ paths: [URL], budget: Budget) throws -> SourceResult {
        var result = SourceResult()
        for url in paths {
            do {
                try budget.check()
                budget.statistics.files += 1
                guard budget.statistics.files <= budget.limits.databases else { throw ScanFailure.exhausted }
                budget.beginDatabase()
                let source = try self.readDatabase(url, budget: budget)
                result.events.append(contentsOf: source.events)
                result.isComplete = result.isComplete && source.isComplete
                result.containsHistorySource = result.containsHistorySource || source.containsHistorySource
                result.evidenceIsUnstable = result.evidenceIsUnstable || source.evidenceIsUnstable
            } catch ScanFailure.schemaExhausted {
                // Schema limits apply to each database, so an oversized schema costs only its own database.
                // Rows from the other databases stay valid partial history. The incremental caller handles
                // hard row, byte, and duration limits between conversations.
                result.isComplete = false
            }
        }
        return result
    }

    #if canImport(SQLite3) || canImport(CSQLite3)
    private final class SQLProgress {
        let budget: Budget
        var failure: Error?
        var databaseBytes = 0
        // The per-database row cap applies to generations only. Both passes share all byte and job limits.
        var generationRows = 0
        var readingSteps = false

        var payloadLimit: Int {
            guard self.budget.statistics.rows < self.budget.limits.rows,
                  self.readingSteps || self.generationRows < self.budget.limits.rowsPerDatabase else { return 0 }
            return min(
                self.budget.limits.blobBytes,
                self.budget.limits.databaseBytes - self.databaseBytes,
                self.budget.limits.bytes - self.budget.statistics.attemptedBytes)
        }

        init(budget: Budget) {
            self.budget = budget
        }

        func readPayload(_ statement: OpaquePointer) throws -> (row: Int64, bytes: [UInt8])? {
            let payload = SQLitePayload(statement: statement)
            self.budget.statistics.materializedPayloadBytes += payload.byteCount
            if !self.readingSteps { self.generationRows += 1 }
            try self.budget.chargeRow()
            // Count every row, even NULL/empty records, and charge rejected bytes before another attempt.
            let count = Int(sqlite3_column_int64(statement, 1))
            let attemptedBytes = max(count, payload.byteCount)
            try self.budget.chargeBytes(attemptedBytes)
            guard self.generationRows <= self.budget.limits.rowsPerDatabase,
                  attemptedBytes <= self.budget.limits.databaseBytes - self.databaseBytes
            else { throw ScanFailure.exhausted }
            self.databaseBytes += attemptedBytes
            guard sqlite3_column_type(statement, 0) == SQLITE_INTEGER else { return nil }
            let row = sqlite3_column_int64(statement, 0)
            guard row >= 0, let bytes = payload.copy(declaredCount: count, limit: self.budget.limits.blobBytes)
            else { return nil }
            return (row, bytes)
        }

        func advance() -> Int32 {
            do {
                try self.budget.check()
                return 0
            } catch {
                self.failure = error
                return 1
            }
        }
    }
    #endif

    enum OpenMode {
        /// Ordinary read-only access with WAL read-mark coordination through the sidecars.
        case readOnly
        /// Lock-free access to the main database file alone. Never creates or touches sidecars.
        case immutable
    }

    private struct DatabaseAttempt {
        let source: SourceResult
        /// SQLite declined the database itself (SQLITE_CANTOPEN) before any row was read.
        let cannotOpen: Bool

        init(_ source: SourceResult, cannotOpen: Bool = false) {
            self.source = source
            self.cannotOpen = cannotOpen
        }
    }

    private static func readDatabase(_ url: URL, budget: Budget) throws -> SourceResult {
        let attempt = try self.readDatabase(url, budget: budget, mode: .readOnly)
        // Some SQLite builds (Apple's system library among them) decline read-only access to a WAL database
        // whose -wal and -shm sidecars are absent, because a read-only connection may not create them.
        // A cleanly closed conversation is exactly that file. An absent -wal also means no WAL connection
        // holds the database, so the main file alone carries the checkpointed state.
        guard attempt.cannotOpen, let before = SQLiteIdleDatabaseState.read(at: url) else { return attempt.source }
        budget.statistics.immutableFallbacks += 1
        var source = try self.readDatabase(url, budget: budget, mode: .immutable).source
        // An immutable connection neither locks nor detects changes. A writer that appeared during the read
        // could have checkpointed pages into the main file, so the result is trusted only when the file and
        // its sidecar state are unchanged afterwards. Anything else stays incomplete, as before.
        guard SQLiteIdleDatabaseState.read(at: url) == before else {
            source.isComplete = false
            source.evidenceIsUnstable = true
            return source
        }
        return source
    }

    #if canImport(SQLite3) || canImport(CSQLite3)
    /// Opens the database for the given mode. A failed open leaves no handle behind.
    static func openDatabase(
        _ url: URL,
        mode: OpenMode,
        budget: Budget) -> (status: Int32, database: OpaquePointer?)
    {
        var database: OpaquePointer?
        let status: Int32 = switch mode {
        case .readOnly:
            sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil)
        case .immutable:
            if let uri = SQLiteIdleDatabaseState.immutableURI(for: url) {
                sqlite3_open_v2(uri, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil)
            } else {
                SQLITE_CANTOPEN
            }
        }
        if database != nil {
            budget.statistics.sqliteHandlesOpened += 1
        }
        guard status == SQLITE_OK, let database else {
            if let database, sqlite3_close(database) == SQLITE_OK {
                budget.statistics.sqliteHandlesClosed += 1
            }
            return (status, nil)
        }
        return (status, database)
    }
    #endif

    private static func readDatabase(_ url: URL, budget: Budget, mode: OpenMode) throws -> DatabaseAttempt {
        #if canImport(SQLite3) || canImport(CSQLite3)
        let opened = self.openDatabase(url, mode: mode, budget: budget)
        guard let database = opened.database else {
            return DatabaseAttempt(SourceResult(isComplete: false), cannotOpen: opened.status == SQLITE_CANTOPEN)
        }
        defer {
            if sqlite3_close(database) == SQLITE_OK {
                budget.statistics.sqliteHandlesClosed += 1
            }
        }
        let progress = SQLProgress(budget: budget)
        // Also bound SQLite's own intermediate values, before step can materialize a hostile record/view.
        let maximumValueBytes = min(budget.limits.blobBytes, 16 * 1024 * 1024) + 1024
        sqlite3_limit(database, SQLITE_LIMIT_LENGTH, Int32(min(maximumValueBytes, 64 * 1024)))
        let registered = sqlite3_create_function_v2(
            database,
            "antigravity_payload_limit",
            0,
            SQLITE_UTF8,
            Unmanaged.passUnretained(progress).toOpaque(),
            { context, _, _ in
                guard let context, let pointer = sqlite3_user_data(context) else { return }
                let progress = Unmanaged<SQLProgress>.fromOpaque(pointer).takeUnretainedValue()
                sqlite3_result_int64(context, Int64(progress.payloadLimit))
            },
            nil,
            nil,
            nil)
        guard registered == SQLITE_OK else { return DatabaseAttempt(SourceResult(isComplete: false)) }
        sqlite3_progress_handler(
            database,
            1000,
            { pointer in
                guard let pointer else { return 1 }
                return Unmanaged<SQLProgress>.fromOpaque(pointer).takeUnretainedValue().advance()
            },
            Unmanaged.passUnretained(progress).toOpaque())
        defer {
            withExtendedLifetime(progress) {
                sqlite3_progress_handler(database, 0, nil, nil)
                sqlite3_exec(database, "ROLLBACK", nil, nil, nil)
            }
        }
        // Ordinary read-only SQLite permits WAL read-mark coordination; it does not promise unchanged SHM bytes.
        let began = sqlite3_exec(database, "BEGIN DEFERRED", nil, nil, nil)
        guard began == SQLITE_OK else {
            if let failure = progress.failure {
                throw failure
            }
            return DatabaseAttempt(SourceResult(isComplete: false), cannotOpen: began == SQLITE_CANTOPEN)
        }
        let support = try self.inspectSQLiteTableSupport(database, budget: budget)
        if let failure = progress.failure {
            throw failure
        }
        switch support {
        case .supported:
            break
        case .foreign:
            // A database in a declared root that describes its own tables and no gen_metadata table is not
            // Antigravity history. Skipping it costs no coverage. A gen_metadata table with unknown columns
            // is schema drift, not a foreign file, and stays incomplete on purpose.
            budget.statistics.foreignDatabases += 1
            return DatabaseAttempt(SourceResult())
        case .unsupported:
            // The deferred transaction first touches the file at the schema read, so a declined WAL open
            // surfaces here as a failed prepare and leaves SQLITE_CANTOPEN as the connection's last error.
            return DatabaseAttempt(
                SourceResult(isComplete: false),
                cannotOpen: sqlite3_errcode(database) == SQLITE_CANTOPEN)
        }
        sqlite3_limit(database, SQLITE_LIMIT_LENGTH, Int32(maximumValueBytes))
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        // length(BLOB) reads its size without loading the payload. The non-deterministic limit is
        // evaluated for each row against the remaining job budget, before selecting any payload.
        // No ORDER BY: a sorter could otherwise materialize multiple payloads ahead of accounting.
        let query = """
        SELECT idx, CASE WHEN typeof(data) = 'blob' THEN length(data) END,
            CASE WHEN typeof(data) = 'blob' AND length(data) <= antigravity_payload_limit() THEN data END
        FROM main.gen_metadata NOT INDEXED LIMIT ?
        """
        let prepared = sqlite3_prepare_v2(database, query, -1, &statement, nil)
        if let failure = progress.failure {
            throw failure
        }
        guard prepared == SQLITE_OK, let activeStatement = statement else {
            return DatabaseAttempt(SourceResult(isComplete: false), cannotOpen: prepared == SQLITE_CANTOPEN)
        }
        sqlite3_bind_int64(activeStatement, 1, Int64(min(budget.limits.rowsPerDatabase, 10000) + 1))
        let session = url.deletingPathExtension().lastPathComponent
        var rows = try self.readRows(activeStatement, session: session, progress: progress)
        if !rows.pendingTimestampRows.isEmpty {
            // Release the gen_metadata cursor before the optional steps pass reuses the same snapshot.
            sqlite3_finalize(activeStatement)
            statement = nil
            try self.resolvePendingStepTimestamps(
                database,
                session: session,
                rows: &rows,
                budget: budget,
                progress: progress)
        }
        return DatabaseAttempt(rows.source)
        #else
        return DatabaseAttempt(SourceResult(isComplete: false))
        #endif
    }

    #if canImport(SQLite3) || canImport(CSQLite3)
    private static func resolvePendingStepTimestamps(
        _ database: OpaquePointer,
        session: String,
        rows: inout ParsedRows,
        budget: Budget,
        progress: SQLProgress) throws
    {
        // Positional recovery is safe only when every generation row participated in the occurrence list.
        // A malformed row can still carry a reused step UUID, so partial primary scans must not realign later rows.
        guard rows.source.isComplete else { return }
        let stepsInspection = try self.inspectSQLiteTable(
            database, table: "steps", payloadColumn: "metadata", budget: budget)
        if let failure = progress.failure {
            throw failure
        }
        guard stepsInspection.support == .supported else {
            rows.source.isComplete = false
            return
        }
        var neededStepOccurrences: [String: [StepOccurrence]] = [:]
        var neededStepIndices: Set<Int64> = []
        for pending in rows.pendingTimestampRows {
            if let stepUUID = pending.stepUUID {
                neededStepOccurrences[stepUUID] = rows.stepOccurrences[stepUUID] ?? []
            } else {
                neededStepIndices.formUnion(pending.turn.stepIndices)
            }
        }
        let stepScan = try self.readStepTimestamps(
            database,
            stepsColumns: stepsInspection.columns,
            neededStepOccurrences: neededStepOccurrences,
            neededStepIndices: neededStepIndices,
            progress: progress)
        guard stepScan.isComplete,
              self.embeddedTimestampsAgree(neededStepOccurrences, with: stepScan, botIDUses: rows.botIDUses)
        else {
            rows.source.isComplete = false
            return
        }
        let recoveredCount = self.appendRecoveredEvents(
            to: &rows,
            session: session,
            stepScan: stepScan)
        if recoveredCount < rows.pendingTimestampRows.count {
            rows.source.isComplete = false
        }
    }

    private struct PendingTimestampRow {
        let row: Int64
        let stepUUID: String?
        let turn: AntigravityProtoReader.ParsedTurn
    }

    private struct ParsedRows {
        var source: SourceResult
        var pendingTimestampRows: [PendingTimestampRow]
        var stepOccurrences: [String: [StepOccurrence]]
        var botIDUses: [String: Int]
    }

    private struct StepDetails {
        let timestampMs: Int64?
        let firstTokenAtMs: Int64?
        let completedAtMs: Int64?
        let stepType: Int?
        let status: Int?

        var isFailedOrCanceled: Bool {
            self.status == 6 || self.status == 7
        }
    }

    private struct StepOccurrence {
        let row: Int64
        let timestampMs: Int64?
        let botID: String?
        let details: StepDetails
    }

    private struct ExactStepTimestamp {
        let stepUUID: String
        let timestampMs: Int64
        let details: StepDetails
    }

    private struct StepTimestampScan {
        let resolvedByUUID: [String: [Int64: StepDetails]]
        let byBotID: [String: ExactStepTimestamp]
        let ambiguousBotIDs: Set<String>
        let byStepIndex: [Int64: StepDetails]
        let duplicateStepIndices: Set<Int64>
        let hasStepTypeColumn: Bool
        let isComplete: Bool
    }

    private static func readStepTimestamps(
        _ database: OpaquePointer,
        stepsColumns: Set<String>,
        neededStepOccurrences: [String: [StepOccurrence]],
        neededStepIndices: Set<Int64>,
        progress: SQLProgress) throws -> StepTimestampScan
    {
        progress.readingSteps = true
        let hasStepType = stepsColumns.contains("step_type")
        let hasStatus = stepsColumns.contains("status")
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let extraColumns = if hasStepType || hasStatus {
            ", \(hasStepType ? "step_type" : "NULL"), \(hasStatus ? "status" : "NULL")"
        } else {
            ""
        }
        let query = """
        SELECT idx, CASE WHEN typeof(metadata) = 'blob' THEN length(metadata) END,
            CASE WHEN typeof(metadata) = 'blob'
                AND length(metadata) <= antigravity_payload_limit() THEN metadata END\(extraColumns)
        FROM main.steps NOT INDEXED
        """
        let prepared = sqlite3_prepare_v2(database, query, -1, &statement, nil)
        if let failure = progress.failure {
            throw failure
        }
        guard prepared == SQLITE_OK, let statement else {
            return StepTimestampScan(
                resolvedByUUID: [:],
                byBotID: [:],
                ambiguousBotIDs: [],
                byStepIndex: [:],
                duplicateStepIndices: [],
                hasStepTypeColumn: hasStepType,
                isComplete: false)
        }
        var stepTimestamps: [String: [StepOccurrence]] = [:]
        var exactByBotID: [String: ExactStepTimestamp] = [:]
        var ambiguousBotIDs = Set<String>()
        var byStepIndex: [Int64: StepDetails] = [:]
        var duplicateStepIndices = Set<Int64>()
        var isComplete = false
        var rowsAreValid = true
        var sawUnidentifiedRows = false
        let readExtraColumns = hasStepType || hasStatus
        while true {
            try progress.budget.check()
            let step = sqlite3_step(statement)
            if let failure = progress.failure {
                throw failure
            }
            if step == SQLITE_DONE {
                isComplete = true
                break
            }
            guard step == SQLITE_ROW else { break }
            guard let (row, bytes) = try progress.readPayload(statement),
                  let parsed = try AntigravityProtoReader.parseStepMetadata(
                      bytes, checkCancellation: progress.budget.check)
            else {
                rowsAreValid = false
                continue
            }
            let stepType: Int? = if readExtraColumns, sqlite3_column_type(statement, 3) == SQLITE_INTEGER {
                Int(sqlite3_column_int64(statement, 3))
            } else {
                nil
            }
            let status: Int? = if readExtraColumns, sqlite3_column_type(statement, 4) == SQLITE_INTEGER {
                Int(sqlite3_column_int64(statement, 4))
            } else {
                nil
            }
            let details = StepDetails(
                timestampMs: parsed.timestampMs,
                firstTokenAtMs: parsed.firstTokenAtMs,
                completedAtMs: parsed.completedAtMs,
                stepType: stepType,
                status: status)
            if neededStepIndices.contains(row) {
                if duplicateStepIndices.contains(row) {
                    // Already known duplicate.
                } else if byStepIndex[row] != nil {
                    byStepIndex.removeValue(forKey: row)
                    duplicateStepIndices.insert(row)
                } else {
                    byStepIndex[row] = details
                }
            }
            if let botID = parsed.botID {
                self.recordExactBotID(
                    botID,
                    stepUUID: parsed.stepUUID,
                    details: details,
                    exact: &exactByBotID,
                    ambiguous: &ambiguousBotIDs)
            }
            // Unidentified rows cannot supply UUID positions, but their bot IDs still count as evidence.
            guard let stepUUID = parsed.stepUUID else {
                sawUnidentifiedRows = true
                continue
            }
            if neededStepOccurrences[stepUUID] != nil {
                stepTimestamps[stepUUID, default: []].append(StepOccurrence(
                    row: row,
                    timestampMs: parsed.timestampMs,
                    botID: parsed.botID,
                    details: details))
            }
        }
        let resolved = self.resolveStepTimestamps(
            stepTimestamps,
            neededStepOccurrences: neededStepOccurrences,
            ambiguousBotIDs: ambiguousBotIDs,
            unidentifiedRowsPresent: sawUnidentifiedRows)
        return StepTimestampScan(
            resolvedByUUID: resolved,
            byBotID: exactByBotID,
            ambiguousBotIDs: ambiguousBotIDs,
            byStepIndex: byStepIndex,
            duplicateStepIndices: duplicateStepIndices,
            hasStepTypeColumn: hasStepType,
            isComplete: isComplete && rowsAreValid)
    }

    private static func recordExactBotID(
        _ botID: String,
        stepUUID: String?,
        details: StepDetails,
        exact: inout [String: ExactStepTimestamp],
        ambiguous: inout Set<String>)
    {
        guard !ambiguous.contains(botID) else { return }
        guard let stepUUID, let timestampMs = details.timestampMs else {
            exact.removeValue(forKey: botID)
            ambiguous.insert(botID)
            return
        }
        if let existing = exact[botID] {
            if existing.timestampMs != timestampMs || existing.stepUUID != stepUUID {
                exact.removeValue(forKey: botID)
                ambiguous.insert(botID)
            }
        } else {
            exact[botID] = ExactStepTimestamp(stepUUID: stepUUID, timestampMs: timestampMs, details: details)
        }
    }

    private static func embeddedTimestampsAgree(
        _ occurrences: [String: [StepOccurrence]],
        with stepScan: StepTimestampScan,
        botIDUses: [String: Int]) -> Bool
    {
        for (stepUUID, rows) in occurrences {
            for row in rows {
                guard let timestampMs = row.timestampMs, let botID = row.botID else { continue }
                guard !stepScan.ambiguousBotIDs.contains(botID) else { return false }
                if let exact = stepScan.byBotID[botID],
                   exact.stepUUID != stepUUID || (botIDUses[botID] == 1 && exact.timestampMs != timestampMs)
                {
                    return false
                }
            }
        }
        return true
    }

    private static func resolveStepTimestamps(
        _ stepTimestamps: [String: [StepOccurrence]],
        neededStepOccurrences: [String: [StepOccurrence]],
        ambiguousBotIDs: Set<String>,
        unidentifiedRowsPresent: Bool) -> [String: [Int64: StepDetails]]
    {
        var resolved: [String: [Int64: StepDetails]] = [:]
        for (stepUUID, timestamps) in stepTimestamps {
            guard let occurrences = neededStepOccurrences[stepUUID] else { continue }
            let sortedOccurrences = occurrences.sorted { $0.row < $1.row }
            let rows = sortedOccurrences.map(\.row)
            guard Set(rows).count == rows.count else { continue }
            let neededCount = sortedOccurrences.count
            let sorted = timestamps.sorted { $0.row < $1.row }
            // The defensive schema does not require idx to be a key. Conflicting duplicate indices
            // cannot be ordered safely, so withhold that UUID instead of publishing a false date.
            guard !zip(sorted, sorted.dropFirst()).contains(where: { pair in pair.0.row == pair.1.row }) else {
                continue
            }
            // Keep ambiguous slots so later timestamps cannot slide into their positions.
            let orderedDetails: [StepDetails?] = sorted.map { step in
                guard step.botID.map({ ambiguousBotIDs.contains($0) }) != true,
                      step.timestampMs != nil
                else { return nil }
                return step.details
            }
            let selected: [StepDetails]
            // Sharing one timestamp across reused UUIDs requires a complete identity census.
            if orderedDetails.count == 1, neededCount == 1 || !unidentifiedRowsPresent,
               let sharedDetails = orderedDetails[0]
            {
                selected = Array(repeating: sharedDetails, count: neededCount)
            } else {
                guard orderedDetails.count >= neededCount else { continue }
                let candidates = orderedDetails.prefix(neededCount)
                guard candidates.allSatisfy({ $0 != nil }) else { continue }
                selected = candidates.compactMap(\.self)
            }
            guard zip(sortedOccurrences, selected).allSatisfy({ pair in
                pair.0.timestampMs == nil || pair.0.timestampMs == pair.1.timestampMs
            }) else { continue }
            resolved[stepUUID] = Dictionary(uniqueKeysWithValues: zip(rows, selected))
        }
        return resolved
    }

    private static func readRows(
        _ statement: OpaquePointer,
        session: String,
        progress: SQLProgress) throws -> ParsedRows
    {
        let budget = progress.budget
        var result = SourceResult(containsHistorySource: true)
        var pendingTimestampRows: [PendingTimestampRow] = []
        var stepOccurrences: [String: [StepOccurrence]] = [:]
        var botIDUses: [String: Int] = [:]
        let emptyDetails = StepDetails(
            timestampMs: nil, firstTokenAtMs: nil, completedAtMs: nil, stepType: nil, status: nil)
        while true {
            try budget.check()
            let step = sqlite3_step(statement)
            if let failure = progress.failure {
                throw failure
            }
            if step == SQLITE_DONE {
                break
            }
            guard step == SQLITE_ROW else {
                result.isComplete = false
                break
            }
            guard let (row, bytes) = try progress.readPayload(statement) else {
                result.isComplete = false
                continue
            }
            // Validate exactly once while the single SQL snapshot is held; buffer only typed events.
            guard let turn = try AntigravityProtoReader.parseTurn(bytes, checkCancellation: budget.check) else {
                result.isComplete = false
                continue
            }
            if let botID = turn.usage?.botID {
                botIDUses[botID, default: 0] += 1
            }
            if let stepUUID = turn.stepUUID {
                stepOccurrences[stepUUID, default: []].append(StepOccurrence(
                    row: row,
                    timestampMs: turn.timestampMs,
                    botID: turn.usage?.botID,
                    details: emptyDetails))
            }
            if turn.timestampMs == nil, turn.stepUUID != nil || !turn.stepIndices.isEmpty {
                pendingTimestampRows.append(PendingTimestampRow(
                    row: row, stepUUID: turn.stepUUID, turn: turn))
                continue
            }
            let cacheWrite = turn.usage?.cacheWrite ?? 0
            guard let event = Event(session: session, row: row, turn: turn, cacheWrite: cacheWrite) else {
                result.isComplete = false
                continue
            }
            result.events.append(event)
        }
        return ParsedRows(
            source: result,
            pendingTimestampRows: pendingTimestampRows,
            stepOccurrences: stepOccurrences,
            botIDUses: botIDUses)
    }

    private static func resolveStepIndexDetails(
        for stepIndices: [Int64],
        stepScan: StepTimestampScan) -> StepDetails?
    {
        guard !stepIndices.isEmpty else { return nil }
        let uniqueIndices = Set(stepIndices)
        // Any duplicate idx among referenced steps makes attribution ambiguous; fail closed.
        guard uniqueIndices.isDisjoint(with: stepScan.duplicateStepIndices) else { return nil }
        let candidates = uniqueIndices.sorted().compactMap { idx -> (idx: Int64, details: StepDetails)? in
            stepScan.byStepIndex[idx].map { (idx, $0) }
        }
        guard !candidates.isEmpty else { return nil }
        if stepScan.hasStepTypeColumn {
            let generationCandidates = candidates.filter { $0.details.stepType == Self.llmGenerationStepType }
            if generationCandidates.count == 1 {
                let chosen = generationCandidates[0].details
                return chosen.timestampMs != nil ? chosen : nil
            }
            if generationCandidates.count > 1 {
                return nil
            }
            // If step_type values are populated (for example tool steps only), never attribute to a tool step.
            if candidates.contains(where: { $0.details.stepType != nil }) {
                return nil
            }
        }
        // Without step_type metadata, require the lowest referenced step idx to carry a valid timestamp.
        guard let lowest = candidates.first?.details, lowest.timestampMs != nil else { return nil }
        return lowest
    }

    private static func appendRecoveredEvents(
        to rows: inout ParsedRows,
        session: String,
        stepScan: StepTimestampScan) -> Int
    {
        // Enrich already-emitted sibling rows when their matching step was resolved in this pass.
        if !rows.source.events.isEmpty {
            rows.source.events = rows.source.events.map { event in
                guard let stepUUID = event.turn.stepUUID else { return event }
                var matched = stepScan.resolvedByUUID[stepUUID]?[event.row]
                if let botID = event.turn.usage?.botID,
                   !stepScan.ambiguousBotIDs.contains(botID),
                   let exact = stepScan.byBotID[botID],
                   exact.stepUUID == stepUUID,
                   rows.botIDUses[botID] == 1
                {
                    matched = exact.details
                }
                guard let matched else { return event }
                var turn = event.turn
                turn.stepFirstTokenAtMs = matched.firstTokenAtMs
                turn.stepCompletedAtMs = matched.completedAtMs
                turn.stepFailedOrCanceled = matched.isFailedOrCanceled
                return Event(session: event.session, row: event.row, turn: turn, cacheWrite: event.cacheWrite) ?? event
            }
        }

        var recoveredCount = 0
        for pending in rows.pendingTimestampRows {
            var turn = pending.turn
            var matched: StepDetails?
            if let stepUUID = pending.stepUUID {
                matched = stepScan.resolvedByUUID[stepUUID]?[pending.row]
                if let botID = turn.usage?.botID {
                    guard !stepScan.ambiguousBotIDs.contains(botID) else { continue }
                    if let exact = stepScan.byBotID[botID] {
                        guard exact.stepUUID == stepUUID else { continue }
                        // All generations participate, including rows with an embedded timestamp.
                        if rows.botIDUses[botID] == 1 { matched = exact.details }
                    }
                }
            } else {
                matched = self.resolveStepIndexDetails(for: turn.stepIndices, stepScan: stepScan)
            }
            guard let matched, let timestampMs = matched.timestampMs else { continue }
            turn.timestampMs = timestampMs
            turn.stepFirstTokenAtMs = matched.firstTokenAtMs
            turn.stepCompletedAtMs = matched.completedAtMs
            turn.stepFailedOrCanceled = matched.isFailedOrCanceled
            let cacheWrite = turn.usage?.cacheWrite ?? 0
            if let event = Event(session: session, row: pending.row, turn: turn, cacheWrite: cacheWrite) {
                rows.source.events.append(event)
                recoveredCount += 1
            }
        }
        rows.source.events.sort { $0.row < $1.row }
        return recoveredCount
    }
    #endif
}
