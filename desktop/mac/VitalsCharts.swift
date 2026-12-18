import Charts
import SwiftUI

enum VitalsUnit {
    case percent, capacity, rate, temperature, fan, watts, load, count

    func format(_ value: Double?) -> String {
        switch self {
        case .percent: return measure(value, "%")
        case .capacity: return measure(value, " GiB")
        case .rate:
            guard let value else { return "—" }
            if abs(value) >= 1_000_000 { return measure(value / 1_000_000, " MB/s") }
            if abs(value) >= 1_000 { return measure(value / 1_000, " KB/s") }
            return measure(value, " B/s", digits: 0)
        case .temperature: return measure(value, " °C")
        case .fan: return measure(value, " RPM", digits: 0)
        case .watts: return measure(value, " W", digits: 0)
        case .load: return measure(value, "", digits: 2)
        case .count: return measure(value, "", digits: 0)
        }
    }

    func axisLabel(_ value: Double) -> String {
        if self == .rate { return format(value) }
        return value.formatted(.number.precision(.fractionLength(0...1)))
    }

    var minimumTop: Double {
        switch self {
        case .percent, .temperature: return 100
        case .rate: return 1000
        case .watts: return 50
        case .fan: return 1000
        default: return 1
        }
    }
}

struct VitalsWindow {
    let end: Date
    let live: Bool
    var span: TimeInterval { live ? 60 : 3600 }
    var domain: ClosedRange<Date> { end.addingTimeInterval(-span)...end }
    var maxGap: TimeInterval { live ? 12 : 150 }

    var axisDates: [Date] {
        let interval = span / 4
        let first = ceil(domain.lowerBound.timeIntervalSince1970 / interval) * interval
        return stride(from: first, through: end.timeIntervalSince1970, by: interval)
            .map { Date(timeIntervalSince1970: $0) }
    }
}

struct VitalsSeries: Identifiable {
    struct Sample: Identifiable {
        let date: Date
        let value: Double
        var id: Date { date }
    }

    let id: String
    let name: String
    let color: Color
    let samples: [Sample]

    init<Record>(_ name: String, id: String? = nil, color: Color, records: [Record],
                 date: KeyPath<Record, Date>, value: (Record) -> Double?) {
        self.id = id ?? name
        self.name = name
        self.color = color
        samples = records.compactMap { record in
            guard let value = value(record), value.isFinite else { return nil }
            return Sample(date: record[keyPath: date], value: value)
        }
    }

    func segments(in window: VitalsWindow) -> [[Sample]] {
        var segments = [[Sample]]()
        for sample in samples where window.domain.contains(sample.date) {
            if let last = segments.last?.last, sample.date.timeIntervalSince(last.date) <= window.maxGap {
                segments[segments.count - 1].append(sample)
            } else {
                segments.append([sample])
            }
        }
        return segments
    }
}

@MainActor struct VitalsChart: View {
    let title: String
    let icon: String
    let unit: VitalsUnit
    let series: [VitalsSeries]
    let window: VitalsWindow
    var capacity: Double? = nil
    var empty = "No readings in this range."
    @State private var selected: Date?

    private var visible: [VitalsSeries] {
        series.filter { curve in curve.samples.contains { window.domain.contains($0.date) } }
    }
    private var values: [Double] { visible.flatMap { $0.samples.map(\.value) } }
    private var lower: Double {
        guard let low = values.min(), low < 0 else { return 0 }
        return floor(low / 10) * 10
    }
    private var upper: Double {
        let peak = max(capacity ?? 0, values.max() ?? 0, unit.minimumTop)
        if unit == .percent && peak == 100 { return 100 }
        let magnitude = pow(10, floor(log10(peak)))
        let step = magnitude / 2
        return ceil(peak / step) * step
    }
    private var activeDate: Date? {
        guard let selected, window.domain.contains(selected) else { return nil }
        return selected
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundStyle(series.first?.color ?? .secondary)
                Text(title).font(.headline)
                Spacer(minLength: 0)
                if let activeDate {
                    Text(activeDate, format: .dateTime.hour().minute().second())
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            HStack(spacing: 5) {
                Text(unit.format(headline?.value))
                    .font(.system(size: 23, weight: .semibold, design: .rounded)).monospacedDigit()
                if let capacity, activeDate == nil {
                    Text("/ " + unit.format(capacity)).font(.caption).foregroundStyle(.secondary)
                } else if visible.count > 1, let headline {
                    Text(headline.name).font(.caption).foregroundStyle(.secondary)
                }
            }.lineLimit(1).minimumScaleFactor(0.7)
            if !visible.isEmpty {
                chart
            } else {
                Text(empty).font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 138)
            }
            legend
        }
        .panel()
        .onChange(of: window.live) { _, _ in selected = nil }
    }

    private func reading(_ series: VitalsSeries) -> Double? {
        guard let activeDate else { return series.samples.last { window.domain.contains($0.date) }?.value }
        let nearest = series.samples.min { abs($0.date.timeIntervalSince(activeDate)) < abs($1.date.timeIntervalSince(activeDate)) }
        guard let nearest, abs(nearest.date.timeIntervalSince(activeDate)) <= window.maxGap / 2 else { return nil }
        return nearest.value
    }

    private var headline: (name: String, value: Double)? {
        visible.compactMap { curve in reading(curve).map { (name: curve.name, value: $0) } }
            .max { $0.value < $1.value }
    }

    private var chart: some View {
        let curves = visible
        return Chart {
            ForEach(curves) { curve in
                let segments = curve.segments(in: window)
                ForEach(segments.indices, id: \.self) { index in
                    let segment = segments[index]
                    let identity = curve.id + ":" + String(index)
                    ForEach(segment) { sample in
                        if segment.count == 1 {
                            PointMark(x: .value("Time", sample.date), y: .value(title, sample.value))
                                .foregroundStyle(curve.color)
                                .symbolSize(16)
                        } else {
                            if curves.count == 1 {
                                AreaMark(x: .value("Time", sample.date), y: .value(title, sample.value),
                                         series: .value("Segment", identity), stacking: .unstacked)
                                .foregroundStyle(
                                    LinearGradient(colors: [curve.color.opacity(0.28), curve.color.opacity(0.02)],
                                                   startPoint: .top, endPoint: .bottom)
                                )
                            }
                            LineMark(x: .value("Time", sample.date), y: .value(title, sample.value),
                                     series: .value("Segment", identity))
                                .foregroundStyle(curve.color)
                                .lineStyle(StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
                        }
                    }
                }
            }
            if let activeDate {
                RuleMark(x: .value("Selected time", activeDate))
                    .foregroundStyle(.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        .chartXScale(domain: window.domain)
        .chartYScale(domain: lower...upper)
        .chartXSelection(value: $selected)
        .chartXAxis {
            AxisMarks(values: window.axisDates) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3])).foregroundStyle(.secondary.opacity(0.22))
                if let date = value.as(Date.self) {
                    AxisValueLabel {
                        Text(date, format: window.live ? .dateTime.hour().minute().second() : .dateTime.hour().minute())
                            .font(.system(size: 9)).monospacedDigit()
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(.secondary.opacity(0.28))
                if let number = value.as(Double.self) {
                    AxisValueLabel {
                        Text(unit.axisLabel(number)).font(.system(size: 9)).monospacedDigit()
                            .frame(width: unit == .rate ? 47 : 30, alignment: .trailing)
                    }
                }
            }
        }
        .chartPlotStyle { $0.clipped() }
        .frame(height: 138)
        .transaction {
            $0.animation = nil
            $0.disablesAnimations = true
        }
        .accessibilityLabel(title)
    }

    private var legend: some View {
        HStack(spacing: 12) {
            ForEach(visible.prefix(4)) { curve in
                HStack(spacing: 5) {
                    Circle().fill(curve.color).frame(width: 6, height: 6)
                    Text(curve.name)
                    if visible.count > 1 {
                        Text(unit.format(reading(curve))).monospacedDigit()
                    }
                }
                .lineLimit(1)
                .help(curve.name + " · " + unit.format(reading(curve)))
            }
            if visible.count > 4 { Text("+\(visible.count - 4)") }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .frame(height: 13, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
