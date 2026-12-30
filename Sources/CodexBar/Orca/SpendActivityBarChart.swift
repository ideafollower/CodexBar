import Charts
import CodexBarCore
import Foundation
import SwiftUI

enum SpendActivityChartStyle: String, CaseIterable, Identifiable {
    case bar
    case grid

    var id: Self {
        self
    }

    var title: String {
        switch self {
        case .bar: OrcaStrings.tokenActivityChartBar
        case .grid: OrcaStrings.tokenActivityChartGrid
        }
    }
}

struct SpendActivityBarChartModel: Equatable {
    struct Entry: Identifiable, Equatable {
        let id: Int
        let date: Date
        let endDate: Date
        let tokens: Int
        let isCovered: Bool
    }

    static let dailyVisibleDays = 45

    let mode: SpendActivityViewMode
    let entries: [Entry]
    let domain: ClosedRange<Date>
    let unit: Calendar.Component
    let calendar: Calendar
    let barCalendar: Calendar

    static func make(series: SpendActivitySeries, mode: SpendActivityViewMode) -> Self {
        var weekCalendar = series.calendar
        weekCalendar.firstWeekday = 1

        switch mode {
        case .daily:
            var entries: [Entry] = []
            entries.reserveCapacity(series.visibleIndices.count)
            for index in series.visibleIndices {
                guard let date = series.date(at: index) else { continue }
                let endDate = series.calendar.date(byAdding: .day, value: 1, to: date)
                    ?? date.addingTimeInterval(86400)
                entries.append(Entry(
                    id: index,
                    date: date,
                    endDate: endDate,
                    tokens: series.isCovered[index] ? series.daily[index] : 0,
                    isCovered: series.isCovered[index]))
            }
            let lower = entries.first?.date ?? series.rangeStart
            let upper = entries.last?.endDate ?? series.today.addingTimeInterval(86400)
            return Self(
                mode: mode,
                entries: entries,
                domain: lower...max(upper, lower.addingTimeInterval(86400)),
                unit: .day,
                calendar: series.calendar,
                barCalendar: series.calendar)

        case .weekly, .cumulative:
            let weekly = series.weeklyActivity()
            let activity = mode == .cumulative ? weekly.cumulative() : weekly
            var entries: [Entry] = []
            entries.reserveCapacity(activity.values.count)
            for column in activity.values.indices {
                guard let start = series.weekStartDate(at: column) else { continue }
                let endInclusive = series.calendar.date(
                    byAdding: .day,
                    value: SpendActivitySeries.dayCount - 1,
                    to: start) ?? start
                guard start <= series.today, endInclusive >= series.rangeStart else { continue }
                let endExclusive = series.calendar.date(
                    byAdding: .day,
                    value: SpendActivitySeries.dayCount,
                    to: start) ?? start.addingTimeInterval(Double(SpendActivitySeries.dayCount) * 86400)
                let covered = activity.isCovered[column]
                entries.append(Entry(
                    id: column,
                    date: start,
                    endDate: endExclusive,
                    tokens: covered ? activity.values[column] : 0,
                    isCovered: covered))
            }
            let lower = entries.first?.date ?? series.start
            let upper = entries.last?.endDate ?? series.today.addingTimeInterval(86400)
            return Self(
                mode: mode,
                entries: entries,
                domain: lower...max(upper, lower.addingTimeInterval(86400)),
                unit: .weekOfYear,
                calendar: series.calendar,
                barCalendar: weekCalendar)
        }
    }

    var peakEntry: Entry? {
        self.entries
            .filter { $0.isCovered && $0.tokens > 0 }
            .max { lhs, rhs in
                if lhs.tokens != rhs.tokens { return lhs.tokens < rhs.tokens }
                return lhs.date < rhs.date
            }
    }

    var yDomain: ClosedRange<Double> {
        let peak = Double(self.peakEntry?.tokens ?? 0)
        let padded = peak * 1.15
        let upper = max(1.0, padded.isFinite ? padded : peak)
        return 0...upper
    }

    var needsHorizontalScroll: Bool {
        self.mode == .daily && self.entries.count > Self.dailyVisibleDays
    }

    var visibleDuration: TimeInterval {
        TimeInterval(Self.dailyVisibleDays) * 86400
    }

    var initialScrollPosition: Date {
        let target = self.domain.upperBound.addingTimeInterval(-self.visibleDuration)
        return max(self.domain.lowerBound, target)
    }

    func entry(at date: Date) -> Entry? {
        guard !self.entries.isEmpty else { return nil }
        if let direct = self.entries.first(where: { $0.date <= date && date < $0.endDate }) {
            return direct
        }
        return self.entries.min { lhs, rhs in
            abs(self.center(of: lhs).timeIntervalSince(date)) < abs(self.center(of: rhs).timeIntervalSince(date))
        }
    }

    func center(of entry: Entry) -> Date {
        let duration = entry.endDate.timeIntervalSince(entry.date)
        return entry.date.addingTimeInterval(duration / 2)
    }
}

struct SpendActivityBarChartView: View {
    let series: SpendActivitySeries
    let mode: SpendActivityViewMode
    let selectedDay: Date?
    let onSelectDay: ((Date?) -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hoveredEntryID: Int?

    var body: some View {
        let model = SpendActivityBarChartModel.make(series: self.series, mode: self.mode)
        let palette = SpendActivityPalette(colorScheme: self.colorScheme, contrast: self.contrast)
        let inspected = self.inspectedEntry(in: model)
        VStack(alignment: .leading, spacing: 8) {
            self.inspectionRow(model: model, inspected: inspected)
            self.chartContainer(model: model, palette: palette, inspected: inspected)
        }
        .onChange(of: self.mode) { _, _ in
            self.hoveredEntryID = nil
        }
    }

    private func inspectedEntry(in model: SpendActivityBarChartModel) -> SpendActivityBarChartModel.Entry? {
        if let hoveredEntryID, let match = model.entries.first(where: { $0.id == hoveredEntryID }) {
            return match
        }
        if self.mode == .daily, let selectedDay {
            let target = self.series.calendar.startOfDay(for: selectedDay)
            if let match = model.entries.first(where: { self.series.calendar.isDate($0.date, inSameDayAs: target) }) {
                return match
            }
        }
        return nil
    }

    @ViewBuilder
    private func inspectionRow(
        model: SpendActivityBarChartModel,
        inspected: SpendActivityBarChartModel.Entry?) -> some View
    {
        HStack(spacing: 8) {
            if let inspected {
                Text(self.entryDateText(inspected))
                    .foregroundStyle(.secondary)
                Text(self.entryTokenText(inspected))
                    .fontWeight(.semibold)
                    .monospacedDigit()
            } else if let peak = model.peakEntry {
                Text(OrcaStrings.tokenActivityPeakLabel)
                    .foregroundStyle(.secondary)
                Text("\(self.entryDateText(peak)) · \(self.entryTokenText(peak))")
                    .monospacedDigit()
            }
            Spacer(minLength: 0)
        }
        .font(.caption)
        .frame(minHeight: 16)
    }

    @ViewBuilder
    private func chartContainer(
        model: SpendActivityBarChartModel,
        palette: SpendActivityPalette,
        inspected: SpendActivityBarChartModel.Entry?) -> some View
    {
        if model.needsHorizontalScroll {
            self.chart(model: model, palette: palette, inspected: inspected)
                .chartScrollableAxes(.horizontal)
                .chartXVisibleDomain(length: model.visibleDuration)
                .chartScrollPosition(initialX: model.initialScrollPosition)
        } else {
            self.chart(model: model, palette: palette, inspected: inspected)
        }
    }

    private func chart(
        model: SpendActivityBarChartModel,
        palette: SpendActivityPalette,
        inspected: SpendActivityBarChartModel.Entry?) -> some View
    {
        let yLabel = L("Token activity")
        let xLabel = self.mode == .daily ? L("Day") : L("Weekly")
        let selectedStart = self.selectedDay.map { self.series.calendar.startOfDay(for: $0) }
        return Chart {
            ForEach(model.entries) { entry in
                self.barMark(
                    for: entry,
                    model: model,
                    xLabel: xLabel,
                    yLabel: yLabel,
                    selectedStart: selectedStart,
                    palette: palette)
            }
            if let inspected {
                RuleMark(x: .value(xLabel, model.center(of: inspected)))
                    .foregroundStyle(.secondary.opacity(0.4))
            }
        }
        .chartLegend(.hidden)
        .chartXScale(domain: model.domain, range: .plotDimension(startPadding: 10, endPadding: 10))
        .chartYScale(domain: model.yDomain)
        .chartXAxis {
            if self.mode == .daily {
                AxisMarks(values: .stride(by: .day, count: 7)) { value in
                    AxisTick()
                    AxisValueLabel {
                        if let date = value.as(Date.self) {
                            Text(self.axisText(date))
                                .font(.caption)
                                .foregroundStyle(Color.primary.opacity(0.8))
                                .fixedSize()
                        }
                    }
                }
            } else {
                AxisMarks(values: .stride(by: .month, count: 1)) { value in
                    AxisTick()
                    AxisValueLabel {
                        if let date = value.as(Date.self) {
                            Text(self.axisText(date))
                                .font(.caption)
                                .foregroundStyle(Color.primary.opacity(0.8))
                                .fixedSize()
                        }
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine().foregroundStyle(.secondary.opacity(0.15))
                AxisValueLabel {
                    if let tokens = value.as(Double.self) {
                        Text(UsageFormatter.tokenCountString(Int(tokens.rounded())))
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(Color.primary.opacity(0.8))
                    }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case let .active(location):
                            self.hoveredEntryID = self.entry(
                                at: location,
                                proxy: proxy,
                                geometry: geometry,
                                model: model)?.id
                        case .ended:
                            self.hoveredEntryID = nil
                        }
                    }
                    .onTapGesture { location in
                        guard self.mode == .daily,
                              let onSelectDay = self.onSelectDay,
                              let tapped = self.entry(at: location, proxy: proxy, geometry: geometry, model: model),
                              tapped.isCovered
                        else { return }
                        onSelectDay(SpendActivityDaySelection.day(
                            from: self.series,
                            at: tapped.id,
                            selectedDay: self.selectedDay))
                    }
            }
        }
        .frame(height: 170)
        .environment(\.calendar, model.barCalendar)
        .environment(\.timeZone, self.series.calendar.timeZone)
        .accessibilityLabel(L("Token activity"))
        .accessibilityIdentifier("spend-activity-bar-chart")
    }

    @ChartContentBuilder
    private func barMark(
        for entry: SpendActivityBarChartModel.Entry,
        model: SpendActivityBarChartModel,
        xLabel: String,
        yLabel: String,
        selectedStart: Date?,
        palette: SpendActivityPalette) -> some ChartContent
    {
        let isSelected = self.mode == .daily
            && selectedStart.map { self.series.calendar.isDate(entry.date, inSameDayAs: $0) } == true
        let isHovered = self.hoveredEntryID == entry.id
        let barColor = self.barColor(
            entry: entry,
            isHovered: isHovered,
            isSelected: isSelected,
            palette: palette)
        BarMark(
            x: .value(xLabel, entry.date, unit: model.unit, calendar: model.barCalendar),
            yStart: .value(yLabel, 0.0),
            yEnd: .value(yLabel, Double(entry.tokens)),
            width: .ratio(0.72))
            .foregroundStyle(barColor)
            .cornerRadius(0)
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3))
            .accessibilityLabel(self.entryDateText(entry))
            .accessibilityValue(self.entryTokenText(entry))
    }

    private func barColor(
        entry: SpendActivityBarChartModel.Entry,
        isHovered: Bool,
        isSelected: Bool,
        palette: SpendActivityPalette) -> Color
    {
        if !entry.isCovered {
            return palette.unavailableFill
        }
        if isHovered || isSelected {
            return palette.color(forLevel: 4)
        }
        if entry.tokens > 0 {
            return palette.color(forLevel: 2)
        }
        return palette.color(forLevel: 0)
    }

    private func entry(
        at location: CGPoint,
        proxy: ChartProxy,
        geometry: GeometryProxy,
        model: SpendActivityBarChartModel) -> SpendActivityBarChartModel.Entry?
    {
        guard let frame = proxy.plotFrame,
              geometry[frame].contains(location),
              let date = proxy.value(atX: location.x - geometry[frame].minX, as: Date.self)
        else { return nil }
        return model.entry(at: date)
    }

    private func axisText(_ date: Date) -> String {
        let format = Date.FormatStyle(
            locale: codexBarLocalizedLocale(),
            calendar: self.series.calendar,
            timeZone: self.series.calendar.timeZone)
        if self.mode == .daily {
            return date.formatted(format.month().day())
        }
        return date.formatted(format.month(.abbreviated))
    }

    private func entryDateText(_ entry: SpendActivityBarChartModel.Entry) -> String {
        let startText = SpendActivityDateFormatting.mediumDateString(entry.date, calendar: self.series.calendar)
        guard self.mode != .daily else { return startText }
        let lastDay = self.series.calendar.date(byAdding: .day, value: -1, to: entry.endDate) ?? entry.date
        let clampedLastDay = min(lastDay, self.series.today)
        let endText = SpendActivityDateFormatting.mediumDateString(clampedLastDay, calendar: self.series.calendar)
        return "\(startText) – \(endText)"
    }

    private func entryTokenText(_ entry: SpendActivityBarChartModel.Entry) -> String {
        entry.isCovered ? UsageFormatter.tokenCountString(entry.tokens) : L("Unavailable")
    }
}
