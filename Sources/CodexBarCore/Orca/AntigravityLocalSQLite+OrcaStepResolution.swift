import Foundation
#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLite3)
import CSQLite3
#endif

extension AntigravityLocalReader {
    private static let orcaLLMGenerationStepType = 15

    #if canImport(SQLite3) || canImport(CSQLite3)
    static func orcaResolvePendingStepTimestamps(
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

    static func orcaResolveStepIndexDetails(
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
            let generationCandidates = candidates.filter { $0.details.stepType == Self.orcaLLMGenerationStepType }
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

    static func orcaEnrichSiblingStepTiming(
        in rows: inout ParsedRows,
        stepScan: StepTimestampScan)
    {
        // Enrich already-emitted sibling rows when their matching step was resolved in this pass.
        guard !rows.source.events.isEmpty else { return }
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
    #endif
}
