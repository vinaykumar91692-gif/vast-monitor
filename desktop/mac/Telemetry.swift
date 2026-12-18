import SwiftUI
import Charts

@MainActor struct IncomePlot: View {
    @ObservedObject var store: Dashboard
    @Environment(\.accessibilityReduceMotion) var reduce
    @State private var selected: Int?
    @State private var shown = false
    private var s: Snapshot { store.snapshot }
    private var step: Int { max(1,Int(ceil(Double(s.span)/6))) }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text("Daily earnings").font(.title3.bold())
                Spacer()
                if let day = selected, let item = s.days[day] {
                    Text(utcDate(dayDate(day),"d MMM")+"  ·  "+store.money(item.total)).monospacedDigit()
                } else {
                    Text(store.moneyUnit+"  ·  UTC").font(.caption)
                }
            }
            if s.days.isEmpty {
                Text("No daily earnings reported for this period.").frame(height:200)
            } else {
                Chart {
                    ForEach(s.first..<(s.last+1),id:\.self) { day in
                        if let record = s.days[day] {
                            BarMark(x:.value("Day",day),y:.value("Earnings",shown ? store.convert(record.total) : 0))
                                .cornerRadius(4)
                                .foregroundStyle(Color.primary.opacity(selected == day || (selected == nil && day == s.last) ? 0.98 : 0.62))
                        }
                    }
                }
                .chartXScale(domain:(Double(s.first)-0.5)...(Double(s.last)+0.5))
                .chartXSelection(value:$selected)
                .chartXAxis {
                    AxisMarks(values:Array(stride(from:s.first, through:s.last, by:step))) { value in
                        if let day = value.as(Int.self) {
                            AxisValueLabel { Text(utcDate(dayDate(day),"d MMM")) }
                        }
                    }
                }
                .chartYAxis { AxisMarks(position:.leading,values:.automatic(desiredCount:5)) }
                .frame(height:200)
                .animation(reduce ? nil : .easeOut(duration:0.68),value:shown)
                .animation(reduce ? nil : .easeInOut(duration:0.55),value:s.span)
                .onAppear { shown = true }
            }
        }.panel()
    }
}

