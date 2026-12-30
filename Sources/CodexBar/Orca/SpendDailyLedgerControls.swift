import Foundation
import SwiftUI

enum SpendDailyLedgerSortKey: String, CaseIterable, Identifiable {
    case day
    case tokens
    case requests
    case spend

    var id: Self {
        self
    }

    var title: String {
        switch self {
        case .day: OrcaStrings.dailyLedgerSortDay
        case .tokens: OrcaStrings.dailyLedgerSortTokens
        case .requests: OrcaStrings.dailyLedgerSortRequests
        case .spend: OrcaStrings.dailyLedgerSortSpend
        }
    }
}

enum SpendDailyLedgerSortOrder: String, Equatable {
    case descending
    case ascending

    mutating func toggle() {
        self = self == .descending ? .ascending : .descending
    }

    var symbolName: String {
        switch self {
        case .descending: "chevron.down"
        case .ascending: "chevron.up"
        }
    }

    var helpText: String {
        switch self {
        case .descending: OrcaStrings.dailyLedgerSortDescendingHelp
        case .ascending: OrcaStrings.dailyLedgerSortAscendingHelp
        }
    }
}

struct SpendDailyLedgerPage: Equatable {
    let rows: [SpendDashboardModel.DailySummary]
    let page: Int
    let pageCount: Int
    let pageSize: Int
    let totalCount: Int

    var rangeStart: Int {
        self.rows.isEmpty ? 0 : (self.page - 1) * self.pageSize + 1
    }

    var rangeEnd: Int {
        self.rows.isEmpty ? 0 : self.rangeStart + self.rows.count - 1
    }

    var canGoPrevious: Bool {
        self.page > 1
    }

    var canGoNext: Bool {
        self.page < self.pageCount
    }
}

enum SpendDailyLedgerOrdering {
    static let pageSizeOptions = [10, 20, 30, 50]
    static let defaultPageSize = 10

    static func normalizedPageSize(_ raw: Int) -> Int {
        self.pageSizeOptions.contains(raw) ? raw : self.defaultPageSize
    }

    static func sorted(
        _ summaries: [SpendDashboardModel.DailySummary],
        by key: SpendDailyLedgerSortKey,
        order: SpendDailyLedgerSortOrder) -> [SpendDashboardModel.DailySummary]
    {
        summaries.sorted { lhs, rhs in
            switch key {
            case .day:
                return order == .descending ? lhs.day > rhs.day : lhs.day < rhs.day
            case .tokens:
                return Self.compareOptional(
                    lhs.totalTokens, rhs.totalTokens, order: order, lhsDay: lhs.day, rhsDay: rhs.day)
            case .requests:
                return Self.compareOptional(
                    lhs.requestCount, rhs.requestCount, order: order, lhsDay: lhs.day, rhsDay: rhs.day)
            case .spend:
                return Self.compareOptional(
                    lhs.totalCost, rhs.totalCost, order: order, lhsDay: lhs.day, rhsDay: rhs.day)
            }
        }
    }

    static func page(
        from summaries: [SpendDashboardModel.DailySummary],
        sortKey: SpendDailyLedgerSortKey,
        sortOrder: SpendDailyLedgerSortOrder,
        page: Int,
        pageSize: Int) -> SpendDailyLedgerPage
    {
        let resolvedPageSize = max(1, pageSize)
        let sorted = self.sorted(summaries, by: sortKey, order: sortOrder)
        let total = sorted.count
        let pageCount = max(1, (total + resolvedPageSize - 1) / resolvedPageSize)
        let clampedPage = min(max(page, 1), pageCount)
        guard total > 0 else {
            return SpendDailyLedgerPage(
                rows: [],
                page: 1,
                pageCount: 1,
                pageSize: resolvedPageSize,
                totalCount: 0)
        }
        let startIndex = (clampedPage - 1) * resolvedPageSize
        let endIndex = min(startIndex + resolvedPageSize, total)
        return SpendDailyLedgerPage(
            rows: Array(sorted[startIndex..<endIndex]),
            page: clampedPage,
            pageCount: pageCount,
            pageSize: resolvedPageSize,
            totalCount: total)
    }

    private static func compareOptional<T: Comparable>(
        _ lhs: T?,
        _ rhs: T?,
        order: SpendDailyLedgerSortOrder,
        lhsDay: Date,
        rhsDay: Date) -> Bool
    {
        switch (lhs, rhs) {
        case let (lhsValue?, rhsValue?):
            if lhsValue != rhsValue {
                return order == .descending ? lhsValue > rhsValue : lhsValue < rhsValue
            }
            return lhsDay > rhsDay
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        case (nil, nil):
            return lhsDay > rhsDay
        }
    }
}

struct SpendDailyLedgerToolbar: View {
    let totalCount: Int
    @Binding var sortKey: SpendDailyLedgerSortKey
    @Binding var sortOrder: SpendDailyLedgerSortOrder
    @Binding var pageSize: Int

    var body: some View {
        HStack(spacing: 8) {
            Picker(OrcaStrings.dailyLedgerSortLabel, selection: self.$sortKey) {
                ForEach(SpendDailyLedgerSortKey.allCases) { key in
                    Text(key.title).tag(key)
                }
            }
            .pickerStyle(.menu)
            .controlSize(.small)
            .fixedSize()
            .accessibilityIdentifier("spend-daily-ledger-sort-picker")

            Button {
                self.sortOrder.toggle()
            } label: {
                Image(systemName: self.sortOrder == .descending ? "arrow.down" : "arrow.up")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help(self.sortOrder.helpText)
            .accessibilityLabel(self.sortOrder.helpText)
            .accessibilityIdentifier("spend-daily-ledger-sort-order-button")

            if self.totalCount > SpendDailyLedgerOrdering.defaultPageSize {
                Picker(OrcaStrings.dailyLedgerPageSizeLabel, selection: self.$pageSize) {
                    ForEach(SpendDailyLedgerOrdering.pageSizeOptions, id: \.self) { size in
                        Text(OrcaStrings.dailyLedgerPageSizeOption(size)).tag(size)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .fixedSize()
                .accessibilityIdentifier("spend-daily-ledger-page-size-picker")
            }
        }
    }
}

struct SpendDailyLedgerSortableColumnHeader: View {
    let title: String
    let key: SpendDailyLedgerSortKey
    let alignment: Alignment
    @Binding var activeKey: SpendDailyLedgerSortKey
    @Binding var sortOrder: SpendDailyLedgerSortOrder

    private var isActive: Bool {
        self.activeKey == self.key
    }

    var body: some View {
        Button {
            if self.isActive {
                self.sortOrder.toggle()
            } else {
                self.activeKey = self.key
                self.sortOrder = .descending
            }
        } label: {
            HStack(spacing: 3) {
                if self.alignment == .trailing {
                    Spacer(minLength: 0)
                }
                Text(self.title)
                    .lineLimit(1)
                if self.isActive {
                    Image(systemName: self.sortOrder.symbolName)
                        .font(.system(size: 9, weight: .semibold))
                }
                if self.alignment == .leading {
                    Spacer(minLength: 0)
                }
            }
            .foregroundStyle(self.isActive ? Color.primary : Color.secondary)
            .fontWeight(self.isActive ? .semibold : .regular)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct SpendDailyLedgerPaginationFooter: View {
    let page: SpendDailyLedgerPage
    @Binding var currentPage: Int

    var body: some View {
        if self.page.pageCount > 1 {
            HStack(spacing: 12) {
                Text(OrcaStrings.dailyLedgerRangeSummary(
                    start: self.page.rangeStart,
                    end: self.page.rangeEnd,
                    total: self.page.totalCount))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                Spacer(minLength: 0)

                HStack(spacing: 6) {
                    Button {
                        self.currentPage = max(1, self.page.page - 1)
                    } label: {
                        Label(OrcaStrings.dailyLedgerPreviousPage, systemImage: "chevron.left")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!self.page.canGoPrevious)
                    .help(OrcaStrings.dailyLedgerPreviousPage)
                    .accessibilityLabel(OrcaStrings.dailyLedgerPreviousPage)
                    .accessibilityIdentifier("spend-daily-ledger-prev-page")

                    let pageText = "\(codexBarLocalizedInteger(self.page.page)) / "
                        + codexBarLocalizedInteger(self.page.pageCount)
                    Text(pageText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 44)

                    Button {
                        self.currentPage = min(self.page.pageCount, self.page.page + 1)
                    } label: {
                        Label(OrcaStrings.dailyLedgerNextPage, systemImage: "chevron.right")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!self.page.canGoNext)
                    .help(OrcaStrings.dailyLedgerNextPage)
                    .accessibilityLabel(OrcaStrings.dailyLedgerNextPage)
                    .accessibilityIdentifier("spend-daily-ledger-next-page")
                }
            }
            .padding(.top, 10)
        }
    }
}
