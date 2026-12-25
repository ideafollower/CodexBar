import Foundation

/// Decodes only the independently recorded generation layout; no inferred opaque timestamps.
struct AntigravityProtoReader {
    private static let maxStepIndicesCount = 4096
    private static let maxDurationMilliseconds = 3_600_000

    private let bytes: ArraySlice<UInt8>
    private var offset: Int

    private init(slice: ArraySlice<UInt8>) {
        self.bytes = slice
        self.offset = slice.startIndex
    }

    struct ParsedUsage: Equatable, Sendable, Codable {
        var newInput = 0
        var cacheWrite = 0
        var cacheRead = 0
        var output = 0
        var reasoning = 0
        var responseID: String?
        /// Field 1: the model enum ID (e.g. 1298 for `gemini-3.7-flash`). Validated and kept for
        /// copied-row identity; never counted as tokens. Absent for JSONL-sourced usage.
        var modelID: Int?
        fileprivate var botIdentifier = AuxiliaryIdentifier()

        var botID: String? {
            self.botIdentifier.value
        }

        var hasPositiveTokens: Bool {
            self.newInput > 0 || self.cacheWrite > 0 || self.cacheRead > 0
                || self.output > 0 || self.reasoning > 0
        }
    }

    struct ParsedTurn: Equatable, Sendable, Codable {
        var usage: ParsedUsage?
        var timestampMs: Int64?
        var model: String?
        var label: String?
        var stepUUID: String?
        var stepIndices: [Int64] = []
        var requestID: String?
        var ttftMs: Int?
        var streamMs: Int?
        var stepFirstTokenAtMs: Int64?
        var stepCompletedAtMs: Int64?
        var stepFailedOrCanceled: Bool = false
    }

    private struct Timestamp {
        var seconds: UInt64?
        var nanos: UInt64 = 0

        var milliseconds: Int64? {
            self.seconds.map { Int64($0) * 1000 + Int64(self.nanos) / 1_000_000 }
        }
    }

    private struct UsageAccumulator {
        var usage = ParsedUsage()
        var hasField = false
        var totalOutputFallback: Int?
        var fallbackResponseID: String?

        func finalized() -> ParsedUsage? {
            guard self.hasField else { return nil }
            var result = self.usage
            if result.output == 0, result.reasoning == 0, let fallback = self.totalOutputFallback {
                result.output = fallback
            }
            if result.responseID == nil, let fallbackID = self.fallbackResponseID {
                result.responseID = fallbackID
            }
            return result
        }
    }

    struct Field {
        let number: Int
        let data: ArraySlice<UInt8>?
        let value: UInt64?

        func message() throws -> ArraySlice<UInt8> {
            guard let data else { throw AntigravityLocalReader.ScanFailure.invalid }
            return data
        }

        func integer() throws -> UInt64 {
            guard let value else { throw AntigravityLocalReader.ScanFailure.invalid }
            return value
        }

        func counter() throws -> Int {
            guard let value = try Int(exactly: self.integer()) else {
                throw AntigravityLocalReader.ScanFailure.invalid
            }
            return value
        }

        func string() throws -> String? {
            guard let text = try String(bytes: self.message(), encoding: .utf8) else {
                throw AntigravityLocalReader.ScanFailure.invalid
            }
            // Preserve raw identities for conflict detection; whitespace-only optional fields are absent.
            return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
        }
    }

    fileprivate struct AuxiliaryIdentifier: Equatable, Sendable, Codable {
        private(set) var value: String?
        private var isValid = true

        static func == (lhs: Self, rhs: Self) -> Bool {
            // Parser invalidity is not part of finalized event identity or copied-row deduplication.
            lhs.value == rhs.value
        }

        mutating func read(_ field: Field) throws {
            do {
                let value = try field.string()
                if self.isValid {
                    self.value = value
                }
            } catch AntigravityLocalReader.ScanFailure.invalid {
                self.invalidate()
            }
        }

        mutating func invalidate() {
            self.value = nil
            self.isValid = false
        }
    }

    private mutating func readVarint() throws -> UInt64 {
        var result: UInt64 = 0
        for index in 0..<10 {
            guard self.offset < self.bytes.endIndex else { break }
            let byte = self.bytes[self.offset]
            self.offset += 1
            if index == 9, byte > 1 {
                break
            }
            result |= UInt64(byte & 0x7F) << (index * 7)
            if byte & 0x80 == 0 {
                return result
            }
        }
        throw AntigravityLocalReader.ScanFailure.invalid
    }

    private mutating func nextField() throws -> Field {
        let tag = try self.readVarint()
        guard tag >> 3 > 0, tag >> 3 <= 536_870_911 else { throw AntigravityLocalReader.ScanFailure.invalid }
        let number = Int(tag >> 3)
        let wire = Int(tag & 7)
        if wire == 0 {
            return try Field(number: number, data: nil, value: self.readVarint())
        }
        let count: Int? = switch wire {
        case 1: 8
        case 2: try Int(exactly: self.readVarint())
        case 5: 4
        default: nil
        }
        guard let count, count <= self.bytes.endIndex - self.offset else {
            throw AntigravityLocalReader.ScanFailure.invalid
        }
        let end = self.offset + count
        let data = self.bytes[self.offset..<end]
        self.offset = end
        return Field(number: number, data: wire == 2 ? data : nil, value: nil)
    }

    private static func fields(
        _ bytes: ArraySlice<UInt8>,
        checkCancellation: () throws -> Void,
        visit: (Field) throws -> Void) throws
    {
        var reader = Self(slice: bytes)
        while reader.offset < reader.bytes.endIndex {
            try checkCancellation()
            try visit(reader.nextField())
        }
    }

    static func parseTurn(
        _ rootBytes: [UInt8],
        checkCancellation: () throws -> Void = {}) throws -> ParsedTurn?
    {
        var turn = ParsedTurn()
        var time = Timestamp()
        var usageAccumulators = ChatUsageAccumulators()
        var stepIndicesValid = true
        var foundChat = false
        do {
            // Repeated singular messages merge, scalars use last-one-wins. Every occurrence is validated.
            try self.fields(rootBytes[...], checkCancellation: checkCancellation) { field in
                switch field.number {
                case 1:
                    foundChat = true
                    try self.parseChat(
                        field.message(),
                        turn: &turn,
                        time: &time,
                        usageAccumulators: &usageAccumulators,
                        checkCancellation: checkCancellation)
                case 2:
                    if stepIndicesValid {
                        do {
                            try self.parseStepIndices(
                                field,
                                into: &turn.stepIndices,
                                checkCancellation: checkCancellation)
                        } catch AntigravityLocalReader.ScanFailure.invalid {
                            stepIndicesValid = false
                            turn.stepIndices.removeAll()
                        }
                    }
                case 4:
                    turn.stepUUID = try field.string()
                default:
                    break
                }
            }
            guard foundChat else { return nil }
            turn.timestampMs = time.milliseconds
            turn.usage = self.mergeUsage(
                primary: usageAccumulators.primary.finalized(),
                fallback: usageAccumulators.fallback.finalized())
            return turn
        } catch AntigravityLocalReader.ScanFailure.invalid {
            return nil
        }
    }

    struct StepMetadata: Equatable, Sendable {
        var stepUUID: String?
        var botID: String?
        var timestampMs: Int64?
        var firstTokenAtMs: Int64?
        var completedAtMs: Int64?
    }

    static func parseStepMetadata(
        _ bytes: [UInt8],
        checkCancellation: () throws -> Void = {}) throws -> StepMetadata?
    {
        var stepUUID: String?
        var botIdentifier = AuxiliaryIdentifier()
        var time = Timestamp()
        var timestampIsValid = true
        var firstTokenTime = Timestamp()
        var firstTokenIsValid = true
        var completedTime = Timestamp()
        var completedIsValid = true
        do {
            try self.fields(bytes[...], checkCancellation: checkCancellation) { field in
                switch field.number {
                case 1:
                    do {
                        try self.parseTimestampField(
                            field.message(), time: &time, checkCancellation: checkCancellation)
                    } catch AntigravityLocalReader.ScanFailure.invalid {
                        timestampIsValid = false
                    }
                case 6:
                    do {
                        try self.parseTimestampField(
                            field.message(), time: &firstTokenTime, checkCancellation: checkCancellation)
                    } catch AntigravityLocalReader.ScanFailure.invalid {
                        firstTokenIsValid = false
                    }
                case 7:
                    do {
                        try self.parseTimestampField(
                            field.message(), time: &completedTime, checkCancellation: checkCancellation)
                    } catch AntigravityLocalReader.ScanFailure.invalid {
                        completedIsValid = false
                    }
                case 9:
                    // Malformed auxiliary IDs disable exact matching, even if a later envelope is valid.
                    do {
                        try self.fields(field.message(), checkCancellation: checkCancellation) { subfield in
                            if subfield.number == 7 {
                                try botIdentifier.read(subfield)
                            }
                        }
                    } catch AntigravityLocalReader.ScanFailure.invalid {
                        botIdentifier.invalidate()
                    }
                case 12:
                    stepUUID = try field.string()
                default:
                    break
                }
            }
            return StepMetadata(
                stepUUID: stepUUID,
                botID: botIdentifier.value,
                timestampMs: timestampIsValid ? time.milliseconds : nil,
                firstTokenAtMs: firstTokenIsValid ? firstTokenTime.milliseconds : nil,
                completedAtMs: completedIsValid ? completedTime.milliseconds : nil)
        } catch AntigravityLocalReader.ScanFailure.invalid {
            return nil
        }
    }

    private static func mergeUsage(primary: ParsedUsage?, fallback: ParsedUsage?) -> ParsedUsage? {
        guard let primary else { return fallback }
        guard !primary.hasPositiveTokens, let fallback, fallback.hasPositiveTokens else { return primary }
        var merged = primary
        merged.newInput = fallback.newInput
        merged.cacheWrite = fallback.cacheWrite
        merged.cacheRead = fallback.cacheRead
        merged.output = fallback.output
        merged.reasoning = fallback.reasoning
        if merged.responseID == nil { merged.responseID = fallback.responseID }
        if merged.modelID == nil { merged.modelID = fallback.modelID }
        if merged.botID == nil { merged.botIdentifier = fallback.botIdentifier }
        return merged
    }

    private struct ChatUsageAccumulators {
        var primary = UsageAccumulator()
        var fallback = UsageAccumulator()
    }

    private static func parseChat(
        _ bytes: ArraySlice<UInt8>,
        turn: inout ParsedTurn,
        time: inout Timestamp,
        usageAccumulators: inout ChatUsageAccumulators,
        checkCancellation: () throws -> Void) throws
    {
        var ttftValid = true
        var streamValid = true
        try self.fields(bytes, checkCancellation: checkCancellation) { field in
            switch field.number {
            case 4:
                usageAccumulators.primary.hasField = true
                try self.parseUsage(
                    field.message(), into: &usageAccumulators.primary, checkCancellation: checkCancellation)
            case 9:
                try self.parseGeneration(field.message(), time: &time, checkCancellation: checkCancellation)
            case 11:
                if ttftValid {
                    do {
                        turn.ttftMs = try self.parseDurationMilliseconds(
                            field.message(), checkCancellation: checkCancellation)
                    } catch AntigravityLocalReader.ScanFailure.invalid {
                        ttftValid = false
                        turn.ttftMs = nil
                    }
                }
            case 12:
                if streamValid {
                    do {
                        turn.streamMs = try self.parseDurationMilliseconds(
                            field.message(), checkCancellation: checkCancellation)
                    } catch AntigravityLocalReader.ScanFailure.invalid {
                        streamValid = false
                        turn.streamMs = nil
                    }
                }
            case 17:
                do {
                    try self.parseFallbackEnvelope(
                        field.message(), into: &usageAccumulators.fallback, checkCancellation: checkCancellation)
                } catch AntigravityLocalReader.ScanFailure.invalid {
                    // Malformed optional fallback usage must not invalidate an otherwise valid primary record.
                    usageAccumulators.fallback = UsageAccumulator()
                }
            case 19:
                turn.model = try field.string()
            case 20:
                do {
                    if let requestID = try self.parseRequestIDMapEntry(
                        field.message(), checkCancellation: checkCancellation)
                    {
                        turn.requestID = requestID
                    }
                } catch AntigravityLocalReader.ScanFailure.invalid {
                    // Malformed optional metadata entries degrade softly without dropping billing.
                }
            case 21:
                turn.label = try field.string()
            default:
                break
            }
        }
    }

    private static func parseFallbackEnvelope(
        _ bytes: ArraySlice<UInt8>,
        into accumulator: inout UsageAccumulator,
        checkCancellation: () throws -> Void) throws
    {
        try self.fields(bytes, checkCancellation: checkCancellation) { field in
            guard field.number == 2 else { return }
            accumulator.hasField = true
            try self.parseUsage(field.message(), into: &accumulator, checkCancellation: checkCancellation)
        }
    }

    private static func parseUsage(
        _ bytes: ArraySlice<UInt8>,
        into accumulator: inout UsageAccumulator,
        checkCancellation: () throws -> Void) throws
    {
        try self.fields(bytes, checkCancellation: checkCancellation) { field in
            switch field.number {
            case 1:
                // Field 1 is the model enum ID (e.g. 1298 for gemini-3.7-flash), not a token count.
                // Keep it for copied-row identity so two rows differing only here still conflict,
                // but never add it to input or total tokens.
                accumulator.usage.modelID = try field.counter()
            case 2:
                accumulator.usage.newInput = try field.counter()
            case 3:
                // Total output (reasoning + text). Applied only after decoding all fields if both
                // field 9 and field 10 remain 0, preventing double-counting on reasoning-only turns.
                accumulator.totalOutputFallback = try field.counter()
            case 4:
                accumulator.usage.cacheWrite = try field.counter()
            case 5:
                accumulator.usage.cacheRead = try field.counter()
            case 7:
                try accumulator.usage.botIdentifier.read(field)
            case 9:
                accumulator.usage.reasoning = try field.counter()
            case 10:
                accumulator.usage.output = try field.counter()
            case 11:
                accumulator.usage.responseID = try field.string()
            case 12:
                if field.data != nil, let fallbackID = try? field.string() {
                    accumulator.fallbackResponseID = fallbackID
                }
            default:
                break
            }
        }
    }

    private static func parseStepIndices(
        _ field: Field,
        into indices: inout [Int64],
        checkCancellation: () throws -> Void) throws
    {
        if let value = field.value {
            guard indices.count < self.maxStepIndicesCount,
                  let index = Int64(exactly: value), index >= 0
            else { throw AntigravityLocalReader.ScanFailure.invalid }
            indices.append(index)
            return
        }
        let data = try field.message()
        var reader = Self(slice: data)
        while reader.offset < reader.bytes.endIndex {
            try checkCancellation()
            let raw = try reader.readVarint()
            guard indices.count < self.maxStepIndicesCount,
                  let index = Int64(exactly: raw), index >= 0
            else { throw AntigravityLocalReader.ScanFailure.invalid }
            indices.append(index)
        }
    }

    private static func parseDurationMilliseconds(
        _ bytes: ArraySlice<UInt8>,
        checkCancellation: () throws -> Void) throws -> Int
    {
        var seconds: Int64 = 0
        var nanos: Int64 = 0
        try self.fields(bytes, checkCancellation: checkCancellation) { field in
            switch field.number {
            case 1:
                let signed = try Int64(bitPattern: field.integer())
                guard signed >= 0, signed <= Int64(self.maxDurationMilliseconds / 1000) else {
                    throw AntigravityLocalReader.ScanFailure.invalid
                }
                seconds = signed
            case 2:
                let signed = try Int64(Int32(truncatingIfNeeded: Int64(bitPattern: field.integer())))
                guard signed >= 0, signed <= 999_999_999 else {
                    throw AntigravityLocalReader.ScanFailure.invalid
                }
                nanos = signed
            default:
                break
            }
        }
        let milliseconds = seconds * 1000 + nanos / 1_000_000
        guard milliseconds >= 0, milliseconds <= Int64(self.maxDurationMilliseconds) else {
            throw AntigravityLocalReader.ScanFailure.invalid
        }
        return Int(milliseconds)
    }

    private static func parseRequestIDMapEntry(
        _ bytes: ArraySlice<UInt8>,
        checkCancellation: () throws -> Void) throws -> String?
    {
        var key: String?
        var value: String?
        try self.fields(bytes, checkCancellation: checkCancellation) { field in
            switch field.number {
            case 1:
                key = try field.string()
            case 2:
                value = try field.string()
            default:
                break
            }
        }
        return key == "request_id" ? value : nil
    }

    private static func parseTimestampField(
        _ bytes: ArraySlice<UInt8>,
        time: inout Timestamp,
        checkCancellation: () throws -> Void) throws
    {
        try self.fields(bytes, checkCancellation: checkCancellation) { stamp in
            switch stamp.number {
            case 1:
                let seconds = try stamp.integer()
                guard seconds > 0, seconds <= 253_402_300_799 else {
                    throw AntigravityLocalReader.ScanFailure.invalid
                }
                time.seconds = seconds
            case 2:
                let nanos = try stamp.integer()
                guard nanos <= 999_999_999 else { throw AntigravityLocalReader.ScanFailure.invalid }
                time.nanos = nanos
            default: break
            }
        }
    }

    private static func parseGeneration(
        _ bytes: ArraySlice<UInt8>,
        time: inout Timestamp,
        checkCancellation: () throws -> Void) throws
    {
        try self.fields(bytes, checkCancellation: checkCancellation) { field in
            guard field.number == 4 else { return }
            try self.parseTimestampField(field.message(), time: &time, checkCancellation: checkCancellation)
        }
    }
}
