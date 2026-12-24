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

enum VitalsRange: String, CaseIterable, Identifiable {
    case live = "Live", quarterHour = "15 minutes", hour = "1 hour"
    case sixHours = "6 hours", twelveHours = "12 hours", day = "24 hours"

    var id: Self { self }
    var live: Bool { self == .live }
    var span: TimeInterval {
        switch self {
        case .live: return 60
        case .quarterHour: return 15 * 60
        case .hour: return 3600
        case .sixHours: return 6 * 3600
        case .twelveHours: return 12 * 3600
        case .day: return 24 * 3600
        }
    }
}

struct VitalsWindow {
    let end: Date
    let range: VitalsRange
    var live: Bool { range.live }
    var span: TimeInterval { range.span }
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
    let dash: [CGFloat]
    let samples: [Sample]

    init<Record>(_ name: String, id: String? = nil, color: Color, dash: [CGFloat] = [], records: [Record],
                 date: KeyPath<Record, Date>, value: (Record) -> Double?) {
        self.id = id ?? name
        self.name = name
        self.color = color
        self.dash = dash
        samples = records.compactMap { record in
            guard let value = value(record), value.isFinite else { return nil }
            return Sample(date: record[keyPath: date], value: value)
        }
    }

    func closest(to date: Date) -> Sample? {
        var lower = 0
        var upper = samples.count
        while lower < upper {
            let pivot = (lower + upper) / 2
            if samples[pivot].date < date { lower = pivot + 1 } else { upper = pivot }
        }
        let before = lower > 0 ? samples[lower - 1] : nil
        let after = lower < samples.count ? samples[lower] : nil
        return [before, after].compactMap { $0 }.min {
            abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date))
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
        let interval = window.span >= 6 * 3600 ? window.span / 240 : 0
        guard interval > 60 else { return segments }
        return segments.map { segment in
            var reduced = [Sample]()
            var group = [Sample]()
            var previousBucket: Int?
            for sample in segment {
                let bucket = Int(floor(sample.date.timeIntervalSince1970 / interval))
                if let previousBucket, bucket != previousBucket {
                    reduced += extrema(group)
                    group.removeAll(keepingCapacity: true)
                }
                previousBucket = bucket
                group.append(sample)
            }
            reduced += extrema(group)
            return reduced
        }
    }

    private func extrema(_ bucket: [Sample]) -> [Sample] {
        guard let minimum = bucket.min(by: { $0.value < $1.value }),
              let maximum = bucket.max(by: { $0.value < $1.value }) else { return [] }
        if minimum.date == maximum.date { return [minimum] }
        return minimum.date < maximum.date ? [minimum, maximum] : [maximum, minimum]
    }
}

@MainActor struct VitalsChart: View {
    let title: String
    let icon: String
    let unit: VitalsUnit
    let series: [VitalsSeries]
    let window: VitalsWindow
    var capacity: Double? = nil
    var reference: Date? = nil
    var empty = "No readings in this range."
    var showPrimaryReadout = false
    @State private var selected: Date?
    @State private var hovered: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var visible: [VitalsSeries] {
        series.filter { curve in curve.samples.contains { window.domain.contains($0.date) } }
    }
    private var values: [Double] { visible.flatMap { curve in
        curve.samples.filter { window.domain.contains($0.date) }.map(\.value)
    } }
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
        guard let target = hovered ?? selected, window.domain.contains(target) else { return nil }
        return visible.compactMap { $0.closest(to: target)?.date }
            .filter { window.domain.contains($0) && abs($0.timeIntervalSince(target)) <= window.maxGap / 2 }
            .min { abs($0.timeIntervalSince(target)) < abs($1.timeIntervalSince(target)) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundStyle(series.first?.color ?? .secondary)
                Text(title).font(.headline)
                Spacer(minLength: 0)
            }
            if (series.count == 1 || showPrimaryReadout), let curve = series.first {
                HStack(spacing: 5) {
                    Text(unit.format(reading(curve)))
                        .font(.system(size: 23, weight: .semibold, design: .rounded)).monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: reading(curve))
                    if let capacity {
                        Text("/ " + unit.format(capacity)).font(.caption).foregroundStyle(.secondary)
                    }
                }.lineLimit(1).minimumScaleFactor(0.7)
            }
            if !visible.isEmpty {
                chart
            } else {
                Text(empty).font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 138)
            }
            legend
        }
        .panel()
        .onChange(of: window.range) { _, _ in
            selected = nil
            hovered = nil
        }
    }

    private func reading(_ curve: VitalsSeries) -> Double? {
        guard let date = activeDate ?? reference, window.domain.contains(date),
              let sample = curve.closest(to: date), sample.date == date else { return nil }
        return sample.value
    }

    private func tooltip(at date: Date, curves: [VitalsSeries], width: CGFloat) -> some View {
        let values = curves.compactMap { curve -> (curve: VitalsSeries, sample: VitalsSeries.Sample)? in
            guard let sample = curve.closest(to: date), sample.date == date else { return nil }
            return (curve, sample)
        }
        return VStack(alignment: .leading, spacing: 5) {
            Text(date, format: .dateTime.month(.abbreviated).day().hour().minute().second())
                .font(.caption2.weight(.medium)).foregroundStyle(.secondary)
            ForEach(values, id: \.curve.id) { item in
                HStack(spacing: 6) {
                    Circle().fill(item.curve.color).frame(width: 6, height: 6)
                    Text(item.curve.name).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(unit.format(item.sample.value)).monospacedDigit().fixedSize()
                }
                .font(.caption.weight(.medium))
            }
        }
        .padding(8)
        .frame(width: width, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .allowsHitTesting(false)
    }

    private var chart: some View {
        let curves = visible
        let inspected = activeDate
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
                                .lineStyle(StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round, dash: curve.dash))
                        }
                    }
                }
            }
            if let inspected {
                RuleMark(x: .value("Selected time", inspected))
                    .foregroundStyle(.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                ForEach(curves) { curve in
                    if let point = curve.closest(to: inspected), point.date == inspected {
                        PointMark(x: .value("Time", point.date), y: .value(title, point.value))
                            .foregroundStyle(curve.color)
                            .symbolSize(34)
                    }
                }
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
        .chartOverlay { proxy in
            GeometryReader { geometry in
                if let anchor = proxy.plotFrame {
                    let frame = geometry[anchor]
                    let width = min(205, frame.width)
                    ZStack(alignment: .topLeading) {
                        Color.clear.contentShape(Rectangle())
                            .onContinuousHover { phase in
                                switch phase {
                                case .active(let position):
                                    hovered = frame.contains(position)
                                        ? proxy.value(atX: position.x - frame.minX, as: Date.self) : nil
                                case .ended:
                                    hovered = nil
                                }
                            }
                        if let inspected, let x = proxy.position(forX: inspected), width > 0 {
                            let offset = x < frame.width / 2 ? x + 9 : x - width - 9
                            tooltip(at: inspected, curves: curves, width: width)
                                .offset(x: frame.minX + min(max(0, offset), max(0, frame.width - width)),
                                        y: frame.minY + 4)
                        }
                    }
                }
            }
        }
        .frame(height: 138)
        .animation(reduceMotion || !window.live || activeDate != nil ? nil : .easeOut(duration: 0.32), value: window.end)
        .accessibilityLabel(title)
    }

    @ViewBuilder private var legend: some View {
        if series.count > 1 && !visible.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 12)], alignment: .leading, spacing: 6) {
                ForEach(series) { curve in
                    HStack(spacing: 5) {
                        Circle().fill(curve.color).frame(width: 6, height: 6)
                        Text(curve.name).lineLimit(1)
                        Spacer(minLength: 0)
                        Text(unit.format(reading(curve))).monospacedDigit().fixedSize()
                            .contentTransition(.numericText())
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: reading(curve))
                    }
                    .help(curve.name + " · " + unit.format(reading(curve)))
                    .accessibilityElement(children: .combine)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}
