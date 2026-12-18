import SwiftUI
import WidgetKit

struct MonitorEntry: TimelineEntry {
    let date: Date
    let data: WidgetData?
    var vitals: WidgetData? = nil
    var isStale: Bool { data.map { date.timeIntervalSince($0.updated) >= 1800 } ?? false }
}

struct MonitorTimeline: TimelineProvider {
    let widget: MonitorWidget

    func placeholder(in context: Context) -> MonitorEntry {
        MonitorEntry(date: Date(), data: .example(widget),
                     vitals: widget == .overview ? .example(.vitals) : nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (MonitorEntry) -> Void) {
        let data = WidgetData.read(widget)
        if context.isPreview && data == nil {
            completion(placeholder(in: context))
        } else {
            completion(MonitorEntry(date: Date(), data: data, vitals: overviewVitals))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<MonitorEntry>) -> Void) {
        let now = Date()
        let data = WidgetData.read(widget)
        let vitals = overviewVitals
        var transitions = Set([now])
        for item in [data, vitals].compactMap({ $0 }) {
            let staleAt = item.updated.addingTimeInterval(1800)
            if staleAt > now { transitions.insert(staleAt) }
        }
        let entries = transitions.sorted().map { MonitorEntry(date: $0, data: data, vitals: vitals) }
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(900))))
    }

    private var overviewVitals: WidgetData? { widget == .overview ? WidgetData.read(.vitals) : nil }
}

struct MonitorWidgetView: View {
    let widget: MonitorWidget
    let entry: MonitorEntry
    @Environment(\.widgetFamily) private var size

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(widget == .overview ? "Vast Monitor" : widget.name, systemImage: widget.symbol)
                .font(.subheadline.weight(.semibold))
                .widgetAccentable()
            Spacer(minLength: 2)
            if let data = entry.data {
                metrics(data)
                    .privacySensitive()
                Spacer(minLength: 0)
                Text(widgetUpdateLabel(updated: data.updated, reference: entry.date, stale: entry.isStale))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Text(widget == .vitals ? "Connect a host in Vast Monitor" : "Open Vast Monitor to sync")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .widgetURL(widget.url)
        .containerBackground(for: .widget) {
            Color(white: 0.075)
        }
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
    }

    @ViewBuilder private func metrics(_ data: WidgetData) -> some View {
        switch widget {
        case .overview:
            OverviewWidgetView(data: data, vitals: entry.vitals, date: entry.date)
        case .fleet:
            let total = data.totalGPUs
            let rented = data.rentedGPUs
            headline(rented.flatMap { used in total.map { "\(used)/\($0)" } } ?? "—", "GPUs rented")
            if let total, total > 0, let rented {
                ProgressView(value: Double(rented), total: Double(total)).tint(.white).widgetAccentable()
            }
            if let count = data.machines {
                let offline = data.offline.flatMap { $0 > 0 ? " · \($0) offline" : nil } ?? ""
                Text((count == 1 ? "1 machine" : "\(count) machines") + offline)
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
        case .earnings:
            HStack(alignment: .firstTextBaseline) {
                let today = widgetUTCDay(data.updated) == widgetUTCDay(entry.date) ? data.today : nil
                headline(widgetMoney(today, currency: data.currency), "Today · UTC")
                if size == .systemMedium {
                    Spacer()
                    headline(widgetMoney(data.week, currency: data.currency), "Last 7 days")
                }
            }
            if let days = data.days, days.contains(where: { $0 != nil }) {
                let highest = max(0.01, days.compactMap { $0 }.filter { $0 > 0 }.max() ?? 0)
                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(days.indices, id: \.self) { index in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(index == days.indices.last ? Color.white : Color.white.opacity(0.50))
                            .frame(height: max(1, 22 * max(0, days[index] ?? 0) / highest))
                    }
                }
                .frame(height: 22, alignment: .bottom)
                .accessibilityHidden(true)
            }
        case .vitals:
            headline(data.temperature.map { String(format: "%.0f°C", $0) } ?? "—", "Hottest GPU")
            HStack(spacing: 12) {
                if let gpu = data.gpu { Text("GPU " + String(format: "%.0f%%", gpu)) }
                if let cpu = data.cpu { Text("CPU " + String(format: "%.0f%%", cpu)) }
            }
            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            .lineLimit(1).minimumScaleFactor(0.75)
        }
    }

    private func headline(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value)
                .font(.system(.title2, design: .rounded, weight: .semibold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.5)
            Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

}

func widgetMoney(_ value: Double?, currency: String?, digits: Int = 2) -> String {
    guard let value else { return "—" }
    let unit = currency == "INR" ? "INR" : "USD"
    return value.formatted(.currency(code: unit).locale(Locale(identifier: unit == "INR" ? "en_IN" : "en_US"))
        .precision(.fractionLength(digits)))
}

func widgetUpdateLabel(updated: Date, reference: Date, stale: Bool) -> String {
    let sameDay = Calendar.current.isDate(updated, inSameDayAs: reference)
    let timestamp = updated.formatted(date: sameDay ? .omitted : .abbreviated, time: .shortened)
    return (stale ? "Last synced " : "Updated ") + timestamp
}

func widgetUTCDay(_ date: Date) -> Int { Int(date.timeIntervalSince1970 / 86400) }

private func configuration(for widget: MonitorWidget) -> some WidgetConfiguration {
    StaticConfiguration(kind: widget.kind, provider: MonitorTimeline(widget: widget)) { entry in
        MonitorWidgetView(widget: widget, entry: entry)
    }
    .configurationDisplayName(widget.name)
    .description(widget.description)
    .supportedFamilies(families(for: widget))
}

private func families(for widget: MonitorWidget) -> [WidgetFamily] {
    switch widget {
    case .overview: return [.systemLarge, .systemExtraLarge]
    case .earnings: return [.systemSmall, .systemMedium]
    case .fleet, .vitals: return [.systemSmall]
    }
}

struct OverviewWidget: Widget {
    var body: some WidgetConfiguration { configuration(for: .overview) }
}

struct FleetWidget: Widget {
    var body: some WidgetConfiguration { configuration(for: .fleet) }
}

struct EarningsWidget: Widget {
    var body: some WidgetConfiguration { configuration(for: .earnings) }
}

struct VitalsWidget: Widget {
    var body: some WidgetConfiguration { configuration(for: .vitals) }
}

@main struct VastWidgetBundle: WidgetBundle {
    var body: some Widget {
        OverviewWidget()
        FleetWidget()
        EarningsWidget()
        VitalsWidget()
    }
}
