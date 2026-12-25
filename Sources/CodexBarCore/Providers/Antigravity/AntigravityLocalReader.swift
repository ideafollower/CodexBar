import Foundation
#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLite3)
import CSQLite3
#endif

// swiftlint:disable:next type_body_length
enum AntigravityLocalReader {
    private static let maxTurnDurationMilliseconds = 3_600_000
    private static let maxSummaryDatabases = 64
    private static let maxSummaryDatabaseBytes = 4 * 1024 * 1024
    private static let summaryTitleQueryBatchSize = 100
    private static let performanceEffortSuffixes = ["-xhigh", "-high", "-medium", "-low"]

    enum Coverage: Sendable {
        case complete
        case partial
        case unavailable
    }

    struct DailyReportResult: Sendable {
        let report: CostUsageDailyReport
        let sessions: [CostUsageSessionBreakdown]
        let coverage: Coverage
        let statistics: Statistics
        /// Two sources disagreed about the same request's payload, so the rows that survived may
        /// be wrong rather than merely incomplete. Unlike a truncated scan, this evidence cannot
        /// be published as a lower bound.
        let evidenceIsContradicted: Bool
        /// An immutable SQLite read observed the database change beneath it, so its rows cannot
        /// be established as one valid snapshot and must not be published.
        let evidenceIsUnstable: Bool

        init(
            report: CostUsageDailyReport,
            sessions: [CostUsageSessionBreakdown] = [],
            coverage: Coverage,
            statistics: Statistics,
            evidenceIsContradicted: Bool = false,
            evidenceIsUnstable: Bool = false)
        {
            self.report = report
            self.sessions = sessions
            self.coverage = coverage
            self.statistics = statistics
            self.evidenceIsContradicted = evidenceIsContradicted
            self.evidenceIsUnstable = evidenceIsUnstable
        }

        var isComplete: Bool {
            self.coverage == .complete
        }

        var isAvailable: Bool {
            self.coverage == .complete
        }
    }

    struct Event: Equatable, Codable {
        let session: String
        let row: Int64
        let turn: AntigravityProtoReader.ParsedTurn
        let cacheWrite: Int
        let input: Int
        let total: Int

        init?(session: String, row: Int64, turn: AntigravityProtoReader.ParsedTurn, cacheWrite: Int) {
            guard let usage = turn.usage, turn.timestampMs != nil,
                  let total = CheckedSum.integers(
                      [usage.newInput, usage.output, usage.cacheRead, cacheWrite, usage.reasoning])
            else { return nil }
            self.session = session
            self.row = row
            self.turn = turn
            self.cacheWrite = cacheWrite
            self.input = usage.newInput
            self.total = total
        }
    }

    struct SourceResult: Codable, Equatable {
        var events: [Event] = []
        var isComplete = true
        var containsHistorySource = false
        var evidenceIsUnstable = false
    }

    private struct RowIdentity: Hashable {
        let session: String
        let row: Int64
    }

    private struct ResponseIdentity: Hashable {
        enum Kind: Hashable {
            case response
            case request
        }

        let session: String
        let kind: Kind
        let id: String
    }

    private struct LabelIdentity: Hashable {
        let session: String
        let label: String
    }

    private struct Pricing {
        let resolver: CostUsagePricing.ClaudeResolver
        let custom: CostUsageCustomPricing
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

    private struct SessionAccumulator {
        var newInput = 0
        var cacheRead = 0
        var cacheWrite = 0
        var output = 0
        var reasoning = 0
        var total = 0
        var requestCount = 0
        var hasWindowEvent = false
        var costUSD: Double?
        var lastActivityMs: Int64?
        var overflowed = false
        var models: [String: SessionModelAccumulator] = [:]
        var performanceSamples: [CostUsageTurnPerformanceSample] = []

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

    static func normalizeModelID(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "unknown" : trimmed
    }

    /// Antigravity records routing variants of a vendor model (`-tiered`, `-low`, `-thinking`)
    /// that bill at the base model's public price, and product aliases that name no catalogued
    /// model at all. The alias stays provider-local so shared Claude pricing keeps reporting
    /// unknown Claude variants as unpriced.
    static func pricingBaseModelID(for model: String) -> String? {
        let lowered = model.lowercased()
        if let alias = self.pricingModelAliases[lowered] { return alias }
        // Claude effort levels change how many tokens a request uses, not what each one costs.
        let isClaude = lowered.hasPrefix("claude-")
        let suffixes = self.routingVariantSuffixes + (isClaude ? ["-medium", "-high"] : [])
        guard let suffix = suffixes.first(where: lowered.hasSuffix) else { return nil }
        let base = String((isClaude ? lowered : model).dropLast(suffix.count))
        return base.isEmpty ? nil : self.pricingModelAliases[base.lowercased()] ?? base
    }

    private static let routingVariantSuffixes = ["-tiered", "-low", "-thinking"]

    /// Gemini 3.1 Pro is catalogued only as `gemini-3.1-pro-preview`. Antigravity records it under
    /// its product aliases and effort tiers; ccusage's Antigravity adapter maps the same IDs.
    /// Antigravity also records safety-routed Gemini 3.7 Flash turns under `gemini-3.7-flash-safety-le`
    /// while the usage record's model enum ID matches ordinary `gemini-3.7-flash` turns.
    private static let pricingModelAliases = [
        "gemini-pro-default": "gemini-3.1-pro-preview",
        "gemini-pro-agent": "gemini-3.1-pro-preview",
        "gemini-3.1-pro": "gemini-3.1-pro-preview",
        "gemini-3.1-pro-high": "gemini-3.1-pro-preview",
        "gemini-3.1-pro-low": "gemini-3.1-pro-preview",
        "gemini-3.7-flash-safety-le": "gemini-3.7-flash",
    ]

    /// `gemini-4-helium` is the ID Antigravity records for standard Gemini Helium turns, while
    /// Google's Models API and models.dev catalog list it as `gemini-helium`
    /// (see `anomalyco/models.dev#17160`). Only the exact recorded name is mapped so suffixed
    /// variants remain unpriced.
    ///
    /// `gpt-oss-120b` is an open-weight model, so no first-party vendor lists a price for it.
    /// Google serves it inside Antigravity, so the Google Vertex list price applies. Antigravity
    /// records it as `gpt-oss-120b-medium`, which the shared Claude pricing never routes to Vertex.
    /// Only the exact recorded name is mapped, so other effort tiers stay unpriced.
    private static let explicitCatalogEntries = [
        "gemini-4-helium": (providerID: "google", modelID: "gemini-helium"),
        "gpt-oss-120b-medium": (providerID: "google-vertex", modelID: "openai/gpt-oss-120b-maas"),
    ]

    /// Every catalog entry `costUSD` may price `model` with, so an unknown-price refresh fetches them all.
    /// Antigravity prices through the Claude resolver, and its routing variants resolve against the
    /// base vendor model, so both IDs are worth fetching, plus any explicit catalog entry.
    static func pricingRefreshTargets(for model: String) -> [(providerID: String, modelID: String)] {
        let names = [model] + [self.pricingBaseModelID(for: model)].compactMap(\.self)
        var targets = names.flatMap { CostUsagePricing.claudeModelsDevPricingTargets(for: $0) }
        if let entry = self.explicitCatalogEntries[model.lowercased()] {
            targets.append(entry)
        }
        return targets
    }

    static func checkedAdd(_ lhs: Int, _ rhs: Int) -> Int? {
        let (result, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? nil : result
    }

    static func makeDailyReportWithStatus(
        context: Context,
        calendar: Calendar = .current,
        estimateCost: Bool = false,
        pricingCacheRoot: URL? = nil,
        customPricing: CostUsageCustomPricing? = nil,
        sessionWindow: ClosedRange<String>? = nil,
        limits: Limits = Limits(),
        clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        checkCancellation: @escaping () throws -> Void = {}) throws -> DailyReportResult
    {
        let budget = Budget(limits: limits, clock: clock, cancellation: checkCancellation)
        let pricing = estimateCost ? Pricing(
            resolver: .init(now: Date(), cacheRoot: pricingCacheRoot),
            custom: customPricing ?? .load()) : nil
        do {
            let databases = try self.discover(roots: context.databaseRoots, extension: "db", budget: budget)
            // A discovery error is not absence and never authorizes a cache replacement.
            if !databases.paths.isEmpty || !databases.isComplete {
                var source = try self.readDatabasesIncrementally(databases.paths, context: context, budget: budget)
                source.isComplete = source.isComplete && databases.isComplete
                return try self.aggregate(
                    source,
                    options: AggregateOptions(
                        databasePaths: databases.paths,
                        calendar: calendar,
                        budget: budget,
                        pricing: pricing,
                        sessionWindow: sessionWindow),
                    checkCancellation: budget.cancellation)
            }
            let cache = try self.discover(roots: [context.cacheRoot], extension: "jsonl", budget: budget)
            guard !cache.paths.isEmpty || !cache.isComplete else {
                return DailyReportResult(
                    report: .init(data: [], summary: nil), coverage: .unavailable, statistics: budget.statistics)
            }
            var source = try self.readJSONL(cache.paths, budget: budget)
            source.isComplete = source.isComplete && cache.isComplete
            return try self.aggregate(
                source,
                options: AggregateOptions(
                    databasePaths: [],
                    calendar: calendar,
                    budget: budget,
                    pricing: pricing,
                    sessionWindow: sessionWindow),
                checkCancellation: budget.check)
        } catch ScanFailure.exhausted, ScanFailure.schemaExhausted {
            return DailyReportResult(
                report: .init(data: [], summary: nil), coverage: .partial, statistics: budget.statistics)
        }
    }

    private struct AggregateOptions {
        let databasePaths: [URL]
        let calendar: Calendar
        let budget: Budget
        let pricing: Pricing?
        let sessionWindow: ClosedRange<String>?
    }

    // swiftlint:disable:next cyclomatic_complexity
    private static func aggregate(
        _ source: SourceResult,
        options: AggregateOptions,
        checkCancellation: () throws -> Void) throws -> DailyReportResult
    {
        let databasePaths = options.databasePaths
        let calendar = options.calendar
        let budget = options.budget
        let pricing = options.pricing
        let sessionWindow = options.sessionWindow
        var isComplete = source.isComplete
            && budget.statistics.sqliteHandlesOpened == budget.statistics.sqliteHandlesClosed
        var contradicted = false
        if isComplete, !source.containsHistorySource {
            return DailyReportResult(
                report: .init(data: [], summary: nil), coverage: .unavailable, statistics: budget.statistics)
        }
        var models: [LabelIdentity: String] = [:]
        var conflicts = Set<LabelIdentity>()
        for event in source.events {
            // Rebuilding validated cached rows must survive an exhausted source-read allowance.
            try checkCancellation()
            if let label = event.turn.label, let model = event.turn.model {
                let key = LabelIdentity(session: event.session, label: label)
                if let prior = models[key], prior != model {
                    conflicts.insert(key)
                } else {
                    models[key] = model
                }
            }
        }

        var rows: [RowIdentity: Event] = [:]
        var responses: [ResponseIdentity: Event] = [:]
        var entries: [String: CostUsageDailyReport.Entry] = [:]
        var hourlyBuckets: [Date: CostUsageTemporalTotals] = [:]
        var quotaSliceBuckets: [Date: CostUsageTemporalTotals] = [:]
        var sessionAccumulators: [String: SessionAccumulator] = [:]
        for event in source.events {
            try checkCancellation()
            let row = RowIdentity(session: event.session, row: event.row)
            guard let built = self.entry(
                event, models: models, conflicts: conflicts, calendar: calendar, pricing: pricing)
            else {
                isComplete = false
                continue
            }
            let entry = built.entry
            if let prior = rows[row] {
                // Same filename/session and idx identifies a copied SQLite row, not its token payload.
                if prior != event {
                    isComplete = false
                    contradicted = true
                }
                continue
            }
            let response = self.responseIdentity(for: event)
            if let response, let prior = responses[response] {
                if prior.turn != event.turn || prior.cacheWrite != event.cacheWrite {
                    isComplete = false
                    contradicted = true
                } else {
                    rows[row] = event
                }
                continue
            }
            let next: CostUsageDailyReport.Entry
            if let prior = entries[entry.date] {
                guard let merged = self.checkedMergeEntry(prior, entry) else {
                    isComplete = false
                    continue
                }
                next = merged
            } else {
                next = entry
            }
            entries[entry.date] = next
            if let timestampMs = event.turn.timestampMs {
                let timestamp = Date(timeIntervalSince1970: Double(timestampMs) / 1000)
                let hour = calendar.dateInterval(of: .hour, for: timestamp)?.start ?? timestamp
                hourlyBuckets[hour, default: CostUsageTemporalTotals()].add(
                    totalTokens: entry.totalTokens,
                    costUSD: entry.costUSD)
                quotaSliceBuckets[timestamp, default: CostUsageTemporalTotals()].add(
                    totalTokens: entry.totalTokens,
                    costUSD: entry.costUSD)
            }
            // Windowed session accumulation: requests join by request day, performance samples by completion day.
            if let usage = event.turn.usage {
                if sessionWindow?.contains(entry.date) ?? true {
                    sessionAccumulators[event.session, default: SessionAccumulator()].addWindowEvent(
                        event: event,
                        usage: usage,
                        costUSD: entry.costUSD,
                        modelName: built.model,
                        unattributedZero: built.unattributedZero)
                }
                if let sample = self.turnPerformanceSample(for: event, resolvedModel: built.model) {
                    let completionDay = CostUsageLocalDay.key(from: sample.completedAt, calendar: calendar)
                    if sessionWindow?.contains(completionDay) ?? true {
                        sessionAccumulators[event.session, default: SessionAccumulator()].addPerformanceSample(sample)
                    }
                }
            }
            // Failed validation or aggregation must never reserve identity.
            rows[row] = event
            if let response { responses[response] = event }
        }
        let daily = entries.values
            .sorted { $0.date < $1.date }
            .map(Self.finalizedEntry)
        let hourly = hourlyBuckets
            .sorted { $0.key < $1.key }
            .map { $0.value.hourlyEntry(hour: $0.key) }
        let quotaSlices = quotaSliceBuckets
            .sorted { $0.key < $1.key }
            .map { $0.value.timedEntry(timestamp: $0.key) }
        var sessions = sessionAccumulators.compactMap { sessionID, accumulator in
            accumulator.breakdown(sessionID: sessionID)
        }
        .sorted { lhs, rhs in
            if lhs.lastActivity != rhs.lastActivity {
                return lhs.lastActivity > rhs.lastActivity
            }
            return lhs.sessionID > rhs.sessionID
        }
        if !sessions.isEmpty, !databasePaths.isEmpty {
            let titles = try self.loadConversationSummaryTitles(
                sessionIDs: Set(sessions.map(\.sessionID)),
                databasePaths: databasePaths,
                parentBudget: budget)
            if !titles.isEmpty {
                sessions = sessions.map { session in
                    guard let title = titles[session.sessionID] else { return session }
                    return session.withTitle(title)
                }
            }
        }
        let summary = daily.isEmpty ? nil : CostUsageDailyReport.summary(for: daily)
        return DailyReportResult(
            report: .init(
                data: daily,
                summary: summary,
                hourly: hourly,
                quotaSlices: quotaSlices),
            sessions: sessions,
            coverage: isComplete ? .complete : .partial,
            statistics: budget.statistics,
            evidenceIsContradicted: contradicted,
            evidenceIsUnstable: source.evidenceIsUnstable)
    }

    private static func responseIdentity(for event: Event) -> ResponseIdentity? {
        if let responseID = event.turn.usage?.responseID {
            return ResponseIdentity(session: event.session, kind: .response, id: responseID)
        }
        if let requestID = event.turn.requestID {
            return ResponseIdentity(session: event.session, kind: .request, id: requestID)
        }
        return nil
    }

    private static func performanceModelAndEffort(from resolvedModel: String) -> (model: String?, effort: String?) {
        guard resolvedModel != "unknown" else { return (nil, nil) }
        let lowered = resolvedModel.lowercased()
        for suffix in self.performanceEffortSuffixes where lowered.hasSuffix(suffix) {
            let base = String(resolvedModel.dropLast(suffix.count))
            guard !base.isEmpty else { continue }
            return (base, String(suffix.dropFirst()))
        }
        return (resolvedModel, nil)
    }

    private static func turnPerformanceSample(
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
        let (sampleModel, effort) = self.performanceModelAndEffort(from: resolvedModel)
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
    private static func loadConversationSummaryTitles(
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
                let found = try self.readConversationSummaryTitles(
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
    private static func readConversationSummaryTitles(
        from url: URL,
        sessionIDs: [String],
        budget: Budget) throws -> [String: String]
    {
        let attempt = try self.readConversationSummaryTitles(
            from: url, sessionIDs: sessionIDs, mode: .readOnly, budget: budget)
        guard attempt.cannotOpen, let before = SQLiteIdleDatabaseState.read(at: url) else {
            return attempt.titles
        }
        let immutable = try self.readConversationSummaryTitles(
            from: url, sessionIDs: sessionIDs, mode: .immutable, budget: budget)
        guard SQLiteIdleDatabaseState.read(at: url) == before else { return [:] }
        return immutable.titles
    }

    private static func readConversationSummaryTitles(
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

    private static func finalizedEntry(_ entry: CostUsageDailyReport.Entry) -> CostUsageDailyReport.Entry {
        let sortedBreakdowns = entry.modelBreakdowns.map(CostUsageDailyReport.sortedModelBreakdowns)
        let modelsUsed: [String]? = sortedBreakdowns.flatMap { breakdowns in
            let names = breakdowns.map(\.modelName)
            return names.isEmpty ? nil : names
        }
        return CostUsageDailyReport.Entry(
            date: entry.date,
            inputTokens: entry.inputTokens,
            outputTokens: entry.outputTokens,
            cacheReadTokens: entry.cacheReadTokens,
            cacheCreationTokens: entry.cacheCreationTokens,
            reasoningTokens: entry.reasoningTokens,
            totalTokens: entry.totalTokens,
            requestCount: entry.requestCount,
            costUSD: entry.costUSD,
            modelsUsed: modelsUsed,
            modelBreakdowns: sortedBreakdowns,
            unpricedRequestCount: entry.unpricedRequestCount,
            unmeteredRequestCount: entry.unmeteredRequestCount,
            estimatedRequestCount: entry.estimatedRequestCount,
            pricedRequestCount: entry.pricedRequestCount)
    }

    private static func entry(
        _ event: Event,
        models: [LabelIdentity: String],
        conflicts: Set<LabelIdentity>,
        calendar: Calendar,
        pricing: Pricing?) -> (entry: CostUsageDailyReport.Entry, model: String, unattributedZero: Bool)?
    {
        guard let usage = event.turn.usage, let timestamp = event.turn.timestampMs
        else { return nil }
        let input = event.input
        let total = event.total
        let label = event.turn.label.map { LabelIdentity(session: event.session, label: $0) }
        let inherited = label.flatMap { conflicts.contains($0) ? nil : models[$0] }
        let model = self.normalizeModelID(event.turn.model ?? inherited ?? "unknown")
        let date = Date(timeIntervalSince1970: Double(timestamp) / 1000)
        let day = CostUsageLocalDay.key(from: date, calendar: calendar)
        let unattributedZero = total == 0 && model == "unknown"
        let cost = pricing.flatMap {
            unattributedZero ? 0 : self.costUSD(
                pricing: $0,
                model: model,
                date: date,
                usage: usage,
                cacheWrite: event.cacheWrite)
        }
        let entry = CostUsageDailyReport.Entry(
            date: day,
            inputTokens: input,
            outputTokens: usage.output,
            cacheReadTokens: usage.cacheRead,
            cacheCreationTokens: event.cacheWrite,
            reasoningTokens: usage.reasoning,
            totalTokens: total,
            requestCount: 1,
            costUSD: cost,
            modelsUsed: nil,
            modelBreakdowns: unattributedZero ? [] : [.init(
                modelName: model,
                costUSD: cost,
                totalTokens: total,
                requestCount: 1,
                inputTokens: input,
                outputTokens: usage.output,
                cacheReadTokens: usage.cacheRead,
                cacheCreationTokens: event.cacheWrite,
                reasoningTokens: usage.reasoning)],
            unpricedRequestCount: cost == nil ? 1 : 0,
            estimatedRequestCount: cost == nil ? 0 : 1)
        return (entry, model, unattributedZero)
    }

    /// Applies exact user overrides first, then the recorded model's catalog or built-in price,
    /// then a known routing variant's base model, then an explicit catalog entry for a model
    /// that no first-party vendor prices.
    private static func costUSD(
        pricing: Pricing,
        model: String,
        date: Date,
        usage: AntigravityProtoReader.ParsedUsage,
        cacheWrite: Int) -> Double?
    {
        // A matching partial override must not borrow missing rates from the catalog or an alias.
        if pricing.custom.rates(providerID: "antigravity", model: model) != nil {
            return pricing.custom.costUSD(
                providerID: "antigravity",
                model: model,
                inputTokens: usage.newInput,
                outputTokens: usage.output + usage.reasoning,
                cacheReadTokens: usage.cacheRead,
                cacheWriteTokens: cacheWrite)
        }
        func resolve(_ candidate: String, providerID: String? = nil) -> Double? {
            pricing.resolver.costUSD(
                model: candidate,
                providerID: providerID,
                inputTokens: usage.newInput,
                cacheReadInputTokens: usage.cacheRead,
                cacheCreationInputTokens: cacheWrite,
                outputTokens: usage.output + usage.reasoning,
                pricingDate: date)
        }
        if let cost = resolve(model) { return cost }
        if let base = self.pricingBaseModelID(for: model), let cost = resolve(base) { return cost }
        guard let entry = self.explicitCatalogEntries[model.lowercased()] else { return nil }
        return resolve(entry.modelID, providerID: entry.providerID)
    }

    private static func checkedMergeEntry(
        _ existing: CostUsageDailyReport.Entry,
        _ new: CostUsageDailyReport.Entry) -> CostUsageDailyReport.Entry?
    {
        guard let input = self.checkedAdd(existing.inputTokens ?? 0, new.inputTokens ?? 0),
              let output = self.checkedAdd(existing.outputTokens ?? 0, new.outputTokens ?? 0),
              let read = self.checkedAdd(existing.cacheReadTokens ?? 0, new.cacheReadTokens ?? 0),
              let creation = self.checkedAdd(existing.cacheCreationTokens ?? 0, new.cacheCreationTokens ?? 0),
              let reason = self.checkedAdd(existing.reasoningTokens ?? 0, new.reasoningTokens ?? 0),
              let total = self.checkedAdd(existing.totalTokens ?? 0, new.totalTokens ?? 0),
              let requests = self.checkedAdd(existing.requestCount ?? 0, new.requestCount ?? 0) else { return nil }
        var breakdowns = existing.modelBreakdowns ?? []
        for addition in new.modelBreakdowns ?? [] {
            if let index = breakdowns.firstIndex(where: { $0.modelName == addition.modelName }) {
                guard let merged = self.checkedMergeBreakdown(breakdowns[index], addition) else { return nil }
                breakdowns[index] = merged
            } else {
                breakdowns.append(addition)
            }
        }
        return CostUsageDailyReport.Entry(
            date: existing.date,
            inputTokens: input,
            outputTokens: output,
            cacheReadTokens: read,
            cacheCreationTokens: creation,
            reasoningTokens: reason,
            totalTokens: total,
            requestCount: requests,
            costUSD: self.sumCosts(existing.costUSD, new.costUSD),
            modelsUsed: nil,
            modelBreakdowns: breakdowns,
            unpricedRequestCount: existing.unpricedRequestCount.flatMap { old in
                self.checkedAdd(old, new.unpricedRequestCount ?? 0)
            },
            estimatedRequestCount: existing.estimatedRequestCount.flatMap { old in
                self.checkedAdd(old, new.estimatedRequestCount ?? 0)
            })
    }

    private static func checkedMergeBreakdown(
        _ existing: CostUsageDailyReport.ModelBreakdown,
        _ new: CostUsageDailyReport.ModelBreakdown) -> CostUsageDailyReport.ModelBreakdown?
    {
        guard let input = self.checkedAdd(existing.inputTokens ?? 0, new.inputTokens ?? 0),
              let output = self.checkedAdd(existing.outputTokens ?? 0, new.outputTokens ?? 0),
              let read = self.checkedAdd(existing.cacheReadTokens ?? 0, new.cacheReadTokens ?? 0),
              let creation = self.checkedAdd(existing.cacheCreationTokens ?? 0, new.cacheCreationTokens ?? 0),
              let reason = self.checkedAdd(existing.reasoningTokens ?? 0, new.reasoningTokens ?? 0),
              let total = self.checkedAdd(existing.totalTokens ?? 0, new.totalTokens ?? 0),
              let requests = self.checkedAdd(existing.requestCount ?? 0, new.requestCount ?? 0) else { return nil }
        return .init(
            modelName: existing.modelName,
            costUSD: self.sumCosts(existing.costUSD, new.costUSD),
            totalTokens: total,
            requestCount: requests,
            inputTokens: input,
            outputTokens: output,
            cacheReadTokens: read,
            cacheCreationTokens: creation,
            reasoningTokens: reason)
    }

    private static func sumCosts(_ lhs: Double?, _ rhs: Double?) -> Double? {
        if let lhs, let rhs { return lhs + rhs }
        return lhs ?? rhs
    }
}
