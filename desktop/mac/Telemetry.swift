import SwiftUI
import Charts

struct IncomeComponent: Identifiable {
    let id: String
    let name: String
    let color: Color
    let value: (Income) -> Double
}

@MainActor struct IncomePlot: View {
    @ObservedObject var store: Dashboard
    var height: CGFloat = 200
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var selected: Double?
    @State private var progress = 0.0
    private var s: Snapshot { store.snapshot }
    private var step: Int { max(1, Int(ceil(Double(s.span) / 6))) }
    private var domain: ClosedRange<Double> {
        let values = s.days.values.map { store.convert($0.total) }
        let low = min(0, values.min() ?? 0)
        let high = max(0, values.max() ?? 0)
        let range = high - low
        guard range > 0, range.isFinite else { return 0...1 }
        let exponent = floor(log10(range / 4))
        let power = exponent.isFinite ? pow(10, exponent) : 0
        let unit = ([1.0, 2, 2.5, 5, 10].first { $0 * power >= range / 4 } ?? 10) * power
        guard unit.isFinite, unit > 0 else { return 0...1 }
        let lower = floor(low / unit) * unit, upper = ceil(high / unit) * unit
        guard lower.isFinite, upper.isFinite, lower <= upper else { return 0...1 }
        return lower...upper
    }
    private var axisDays: [Double] {
        stride(from: s.first, through: s.last, by: step).map { Double($0) }
    }
    @Environment(\.monitorTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    private var chartAccent: Color { theme.id == "graphite" ? .primary : theme.colors(dark: scheme == .dark).accent }
    private var components: [IncomeComponent] {
        [IncomeComponent(id: "gpu", name: "GPU rental", color: chartAccent.opacity(0.92), value: { $0.gpu }),
         IncomeComponent(id: "storage", name: "Storage", color: chartAccent.opacity(0.52), value: { $0.storage }),
         IncomeComponent(id: "network", name: "Bandwidth", color: chartAccent.opacity(0.24), value: { $0.network })]
    }
    private var totals: Income {
        if let summary = s.summary { return summary }
        return s.days.values.reduce(Income(), +)
    }

    var body: some View {
        let selectedDay = selected.map { Int($0.rounded()) }
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Daily earnings").font(.title3.bold())
                Spacer()
                if let day = selectedDay, (s.first...s.last).contains(day) {
                    Text(utcDate(dayDate(day), "d MMM") + "  ·  " + store.money(s.days[day]?.total))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                } else {
                    Text(store.moneyUnit + "  ·  UTC").font(.caption)
                }
            }
            legend
            if s.days.isEmpty {
                Text("No daily earnings reported for this period.").frame(height: height)
            } else {
                chart(selectedDay: selectedDay)
                    .task {
                        guard !reduce, progress == 0 else { return }
                        do { try await Task.sleep(for: .milliseconds(35)) } catch { return }
                        withAnimation(.easeOut(duration: 0.55)) { progress = 1 }
                    }
            }
        }
        .onChange(of: s.span) { selected = nil }
        .onChange(of: store.moneyUnit) { selected = nil }
        .onChange(of: reduce) { if reduce { progress = 1 } }
        .panel()
    }

    private var legend: some View {
        HStack(spacing: 14) {
            ForEach(components) { part in
                HStack(spacing: 5) {
                    Circle().fill(part.color).frame(width: 7, height: 7)
                    Text(part.name).foregroundStyle(.secondary).lineLimit(1)
                    Text(store.money(part.value(totals))).monospacedDigit().lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            Text("Total").foregroundStyle(.secondary).lineLimit(1)
            Text(store.money(totals.total)).fontWeight(.semibold).monospacedDigit().lineLimit(1)
        }
        .font(.caption)
        .minimumScaleFactor(0.7)
        .accessibilityElement(children: .combine)
    }

    private func chart(selectedDay: Int?) -> some View {
        let half = s.span <= 14 ? 0.43 : 0.40
        return Chart {
            ForEach(s.first...s.last, id: \.self) { day in
                if let record = s.days[day] {
                    RectangleMark(
                        xStart: .value("Day start", Double(day) - half),
                        xEnd: .value("Day end", Double(day) + half),
                        yStart: .value("Zero", 0.0),
                        yEnd: .value("Earnings", store.convert(record.total) * (reduce ? 1 : progress))
                    )
                    .cornerRadius(s.span > 30 ? 2 : 4)
                    .foregroundStyle(chartAccent.opacity(
                        selectedDay == day || (selectedDay == nil && day == s.last) ? 0.98 : 0.62
                    ))
                    .accessibilityLabel(utcDate(dayDate(day)))
                    .accessibilityValue(store.money(record.total))
                }
            }
            if let selectedDay, (s.first...s.last).contains(selectedDay) {
                RuleMark(x: .value("Selected day", Double(selectedDay)))
                    .foregroundStyle(.secondary.opacity(0.55))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        .chartXScale(domain: (Double(s.first) - 0.5)...(Double(s.last) + 0.5))
        .chartYScale(domain: domain)
        .chartXSelection(value: $selected)
        .chartXAxis {
            AxisMarks(values: axisDays) { value in
                if let day = value.as(Double.self) {
                    AxisValueLabel { Text(utcDate(dayDate(Int(day)), "d MMM")) }
                }
            }
        }
        .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 5)) }
        .frame(height: height)
        .accessibilityLabel("Daily earnings")
    }
}
