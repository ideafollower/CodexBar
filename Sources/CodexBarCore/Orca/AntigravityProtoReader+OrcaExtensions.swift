import Foundation

extension AntigravityProtoReader {
    private static let orcaMaxStepIndicesCount = 4096
    private static let orcaMaxDurationMilliseconds = 3_600_000

    struct UsageAccumulator {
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

    struct ChatUsageAccumulators {
        var primary = UsageAccumulator()
        var fallback = UsageAccumulator()
    }

    static func orcaMergeUsage(primary: ParsedUsage?, fallback: ParsedUsage?) -> ParsedUsage? {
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

    static func orcaParseFallbackEnvelope(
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

    static func orcaParseStepIndices(
        _ field: Field,
        into indices: inout [Int64],
        checkCancellation: () throws -> Void) throws
    {
        if let value = field.value {
            guard indices.count < self.orcaMaxStepIndicesCount,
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
            guard indices.count < self.orcaMaxStepIndicesCount,
                  let index = Int64(exactly: raw), index >= 0
            else { throw AntigravityLocalReader.ScanFailure.invalid }
            indices.append(index)
        }
    }

    static func orcaParseDurationMilliseconds(
        _ bytes: ArraySlice<UInt8>,
        checkCancellation: () throws -> Void) throws -> Int
    {
        var seconds: Int64 = 0
        var nanos: Int64 = 0
        try self.fields(bytes, checkCancellation: checkCancellation) { field in
            switch field.number {
            case 1:
                let signed = try Int64(bitPattern: field.integer())
                guard signed >= 0, signed <= Int64(self.orcaMaxDurationMilliseconds / 1000) else {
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
        guard milliseconds >= 0, milliseconds <= Int64(self.orcaMaxDurationMilliseconds) else {
            throw AntigravityLocalReader.ScanFailure.invalid
        }
        return Int(milliseconds)
    }

    static func orcaParseRequestIDMapEntry(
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
}
