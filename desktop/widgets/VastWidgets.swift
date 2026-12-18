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
        Task {
            let now = Date()
            // Fetch straight from Vast.ai / the host so the widget refreshes while the app is closed.
            let fresh = await WidgetRefresh.fetch(widget)
            let data: WidgetData?
            let vitals: WidgetData?
            if widget == .vitals {
                data = fresh.vitals ?? WidgetData.read(.vitals)
                vitals = nil
            } else {
                data = fresh.account ?? WidgetData.read(widget)
                vitals = widget == .overview ? (fresh.vitals ?? WidgetData.read(.vitals)) : nil
            }
            var transitions = Set([now])
            for item in [data, vitals].compactMap({ $0 }) {
                let staleAt = item.updated.addingTimeInterval(1800)
                if staleAt > now { transitions.insert(staleAt) }
            }
            let entries = transitions.sorted().map { MonitorEntry(date: $0, data: data, vitals: vitals) }
            completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(300))))
        }
    }

    private var overviewVitals: WidgetData? { widget == .overview ? WidgetData.read(.vitals) : nil }
}

struct MonitorWidgetView: View {
    let widget: MonitorWidget
    let entry: MonitorEntry
    @Environment(\.widgetFamily) private var size

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Label(widget == .overview ? "Vast Monitor" : widget.name, systemImage: widget.symbol)
                    .font(.subheadline.weight(.semibold))
                    .widgetAccentable()
                Spacer(minLength: 0)
                if widget == .vitals, let host = entry.data?.host {
                    Text(host).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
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
            VitalsWidgetView(data: data, size: size)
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

/// Host vitals only — no earnings, balances or payouts.
struct VitalsWidgetView: View {
    let data: WidgetData
    let size: WidgetFamily

    var body: some View {
        switch size {
        case .systemSmall:
            VStack(alignment: .leading, spacing: 4) {
                Text(temperature).font(.system(.title2, design: .rounded, weight: .semibold))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
                Text("Hottest GPU").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                HStack(spacing: 10) {
                    if let gpu = data.gpu { Text("GPU " + percent(gpu)) }
                    if let cpu = data.cpu { Text("CPU " + percent(cpu)) }
                }
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                .lineLimit(1).minimumScaleFactor(0.75)
                if let ram = data.ram {
                    Text("RAM " + percent(ram)).font(.caption).monospacedDigit()
                        .foregroundStyle(.secondary).lineLimit(1)
                }
            }
        case .systemMedium:
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    tile("GPU temp", temperature)
                    tile("GPU", data.gpu.map(percent) ?? "—")
                    tile("CPU", data.cpu.map(percent) ?? "—")
                    tile("RAM", data.ram.map(percent) ?? "—")
                }
                HStack(spacing: 12) {
                    detail("Power", data.power.map { String(format: "%.0f W", $0) })
                    detail("Disk", data.disk.map(percent))
                    detail("Network", data.network.map(rate))
                }
            }
        default:
            VStack(alignment: .leading, spacing: 8) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                    tile("CPU", data.cpu.map(percent) ?? "—")
                    tile("RAM", data.ram.map(percent) ?? "—")
                    tile("GPU", data.gpu.map(percent) ?? "—")
                    tile("GPU temp", temperature)
                    tile("GPU power", data.power.map { String(format: "%.0f W", $0) } ?? "—")
                    tile("Root disk", data.disk.map(percent) ?? "—")
                    tile("Network", data.network.map(rate) ?? "—")
                    tile("GPUs", data.gpus.map { "\($0.count)" } ?? "—")
                }
                if let gpus = data.gpus, !gpus.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(gpus) { gpu in
                            HStack(spacing: 8) {
                                Text("GPU \(gpu.id)").font(.caption.weight(.semibold)).foregroundStyle(.white)
                                Spacer(minLength: 4)
                                Text(gpu.u.map(percent) ?? "—")
                                if let used = gpu.mu, let total = gpu.mt, total > 0 {
                                    Text(String(format: "%.1f/%.0f GiB", used / 1024, total / 1024))
                                }
                                Text(gpu.temp.map { String(format: "%.0f°C", $0) } ?? "—")
                                Text(gpu.p.map { String(format: "%.0f W", $0) } ?? "—")
                            }
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
            }
        }
    }

    private var temperature: String {
        data.temperature.map { String(format: "%.0f°C", $0) } ?? "—"
    }

    private func percent(_ value: Double) -> String { String(format: "%.0f%%", value) }

    private func rate(_ value: Double) -> String {
        if abs(value) >= 1_000_000 { return String(format: "%.1f MB/s", value / 1_000_000) }
        if abs(value) >= 1_000 { return String(format: "%.0f KB/s", value / 1_000) }
        return String(format: "%.0f B/s", value)
    }

    private func tile(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            Text(value).font(.system(.callout, design: .rounded, weight: .semibold))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 6).padding(.vertical, 5)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
    }

    private func detail(_ title: String, _ value: String?) -> some View {
        HStack(spacing: 3) {
            Text(title).foregroundStyle(.secondary)
            Text(value ?? "—").monospacedDigit().foregroundStyle(.white.opacity(0.85))
        }
        .font(.caption).lineLimit(1).minimumScaleFactor(0.75)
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
    case .fleet: return [.systemSmall]
    case .vitals: return [.systemSmall, .systemMedium, .systemLarge]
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
