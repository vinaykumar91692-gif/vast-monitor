import SwiftUI
import WidgetKit

struct OverviewWidgetView: View {
    let data: WidgetData
    let vitals: WidgetData?
    let date: Date
    @Environment(\.widgetFamily) private var family

    private var preferredCurrency: String { data.currency == "INR" ? "INR" : "USD" }
    private var fullWidth: Bool { family == .systemExtraLarge }

    var body: some View {
        if fullWidth {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 8) {
                    today
                    balance
                    fleet
                    payout
                }
                hostActivity
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                tiles
                hostActivity
            }
        }
    }

    private var tiles: some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow { today; balance }
            GridRow { fleet; payout }
        }
        .frame(maxWidth: .infinity)
    }

    private var today: some View {
        let currentDay = widgetUTCDay(data.updated) == widgetUTCDay(date)
        return tile("Today’s earnings", widgetMoney(currentDay ? data.today : nil, currency: preferredCurrency),
                    detail: "Since 00:00 UTC", lead: true)
    }

    private var balance: some View {
        tile("Account balance", widgetMoney(data.displayedBalance, currency: preferredCurrency), detail: "Vast.ai")
    }

    private var fleet: some View {
        let capacity = data.totalGPUs.flatMap { total in data.rentedGPUs.map { "\($0) / \(total)" } }
        let count = data.machines.map { $0 == 1 ? "1 machine" : "\($0) machines" }
        let offline = data.offline.flatMap { $0 > 0 ? "\($0) offline" : nil }
        return tile("GPUs rented", capacity ?? "—", detail: [count, offline].compactMap { $0 }.joined(separator: " · "))
    }

    private var payout: some View {
        let note = data.pendingPayout != nil ? data.payoutMethod ?? "Pending" :
            (data.payoutChecked == true ? "No pending payout" : "Unavailable")
        return tile("Next payout", widgetMoney(data.pendingPayout, currency: preferredCurrency), detail: note)
    }

    private var hostActivity: some View {
        let current = vitals.flatMap { date.timeIntervalSince($0.updated) < 1800 ? $0 : nil }
        let temperature = current?.temperature ?? data.temperature
        let model = data.gpuModel ?? "Host activity"
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "waveform.path.ecg").widgetAccentable()
                Text(model).fontWeight(.semibold).lineLimit(1)
                Spacer(minLength: 0)
                if let rate = data.listingRate {
                    Text(widgetMoney(rate, currency: preferredCurrency, digits: 3) + "/GPU/hr").lineLimit(1)
                }
            }
            .font(.caption)
            if fullWidth {
                HStack(alignment: .top, spacing: 10) {
                    metric("Hottest GPU", temperature.map { String(format: "%.0f°C", $0) })
                    metric("Peak GPU", percent(current?.gpu))
                    metric("CPU", percent(current?.cpu))
                    metric("RAM", percent(current?.ram))
                    metric("Reliability", percent(data.reliability, digits: 2))
                }
                .padding(.top, 2)
            } else {
                HStack(alignment: .top, spacing: 8) {
                    metric("Hottest GPU", temperature.map { String(format: "%.0f°C", $0) })
                    metric(current == nil ? "Reliability" : "Peak GPU",
                           current == nil ? percent(data.reliability, digits: 2) : percent(current?.gpu))
                    if current != nil {
                        metric("CPU", percent(current?.cpu))
                        metric("RAM", percent(current?.ram))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(.horizontal, fullWidth ? 14 : 10)
        .padding(.vertical, fullWidth ? 12 : 8)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    private func tile(_ label: String, _ value: String, detail: String, lead: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
            Text(value).font(.system(fullWidth ? .title2 : .title2, design: .rounded, weight: .semibold))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.55)
            Text(detail.isEmpty ? "—" : detail).font(.caption2).opacity(0.72)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, minHeight: fullWidth ? 56 : 0, alignment: .leading)
        .padding(fullWidth ? 10 : 9)
        .foregroundStyle(lead ? Color.black : Color.white)
        .background(lead ? Color(white: 0.91) : .white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }

    private func metric(_ label: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2).opacity(0.65).lineLimit(1).minimumScaleFactor(0.75)
            Text(value ?? "—").font((fullWidth ? Font.title3 : .callout).weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func percent(_ value: Double?, digits: Int = 0) -> String? {
        value.map { String(format: "%.*f%%", digits, $0) }
    }
}
