import SwiftUI
import AppKit
import QuartzCore

@main
@MainActor struct VastMonitor: App {
    @StateObject private var store = Dashboard()
    @AppStorage("dark") private var dark = true
    var body: some Scene {
        Window("Vast Monitor", id:"main") {
            Console(store:store,dark:$dark)
                .preferredColorScheme(dark ? .dark : .light)
                .frame(minWidth:930,minHeight:650)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width:1280,height:890)
        .commands {
            CommandGroup(after:.toolbar) {
                Button("Refresh") { Task { await store.refreshCurrentPage() } }
                    .keyboardShortcut("r",modifiers:.command)
                Button("Export CSV…") { store.export() }.keyboardShortcut("e",modifiers:[.command,.shift])
                    .disabled(!store.connected || store.page == .vitals)
            }
        }
    }
}

func measure(_ v: Double?, _ unit: String, digits: Int = 1) -> String {
    guard let n = v else { return "—" }
    return String(format:"%.*f",digits,n)+unit
}
func dayDate(_ day: Int) -> Date { Date(timeIntervalSince1970:Double(day)*86400) }

extension Color {
    static let smoke = Color(red:0.876,green:0.88,blue:0.868)
    static let graphite = Color(red:0.086,green:0.09,blue:0.08)
    static let pearl = Color(red:0.95,green:0.955,blue:0.945)
    static let moss = Color(red:0.34,green:0.64,blue:0.48)
}

@MainActor struct Surface: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    var inverted: Bool
    func body(content: Content) -> some View {
        let dark = scheme == .dark
        let backdrop: Color = inverted ? (dark ? .smoke : .graphite) : (dark ? .graphite : .pearl)
        let ink: Color = dark != inverted ? .smoke : .graphite
        return content.padding(19).frame(maxWidth:.infinity,alignment:.leading)
            .foregroundStyle(ink).background(backdrop,in:RoundedRectangle(cornerRadius:20,style:.continuous))
            .shadow(color:.black.opacity(dark ? 0 : 0.045),radius:7,y:4)
    }
}
extension View {
    func panel(_ inverted: Bool = false) -> some View { modifier(Surface(inverted:inverted)) }
}
@MainActor struct Figure: View {
    let title, value, caption: String
    var lead = false
    @Environment(\.accessibilityReduceMotion) var reduce
    var body: some View {
        VStack(alignment:.leading,spacing:9) {
            Text(title).font(.subheadline.weight(.medium))
            Text(value).font(.system(size:26,weight:.semibold,design:.rounded)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.55).contentTransition(.numericText())
                .animation(reduce ? nil : .easeOut(duration:0.4),value:value)
            Text(caption).font(.caption).opacity(0.74).lineLimit(1)
        }.panel(lead)
    }
}
enum Login: String, Identifiable {
    case vast, vitals
    var id: String { rawValue }
}

@MainActor struct Console: View {
    @ObservedObject var store: Dashboard
    @Binding var dark: Bool
    @Namespace private var tabs
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.scenePhase) private var phase
    @State private var login: Login?
    @State private var manage: Machine?
    @State private var showAll = false
    @State private var hour = false
    private var ink: Color { dark ? .smoke : .graphite }
    private var background: Color { dark ? .black : Color(white:0.90) }
    private var s: Snapshot { store.snapshot }
    private var alertCount: Int { s.machines.reduce(0) { $0 + $1.warnings.count } }
    var body: some View {
        VStack(spacing:0) {
            GeometryReader { geometry in
                header(compact: geometry.size.width < 1040)
                    .padding(.horizontal, 22)
                    .frame(maxHeight: .infinity)
            }
            .frame(height: 67)
            ScrollView {
                VStack(alignment:.leading,spacing:15) {
                    title
                    if store.page != .vitals {
                        if !store.warning.isEmpty { Text(store.warning).foregroundStyle(.orange) }
                        if !store.receipt.isEmpty { Text(store.receipt).foregroundStyle(Color.moss) }
                        ForEach(s.errors,id:\.self) { Text($0).foregroundStyle(.orange) }
                    }
                    content
                    footer
                }.padding(.horizontal,24).padding(.bottom,26)
            }.id(store.page)
        }
        .foregroundStyle(ink).tint(ink).background(background.ignoresSafeArea())
        .sheet(item:$login) { kind in SignInView(store:store,kind:kind) }
        .sheet(item:$manage) { machine in ManageView(store:store,host:machine) }
        .task { await store.restoreConnections() }
        .task {
            await store.updateRate()
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds:21_600_000_000_000) } catch { return }
                await store.updateRate()
            }
        }
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                if phase == .active && login == nil && manage == nil {
                    if store.vitalsSource != nil { await store.updateHistory() }
                    else if store.savedVitals { await store.restoreVitals() }
                    if store.connected { await store.refresh() }
                    else if store.savedVast { await store.restoreVast() }
                }
            }
        }
    }
    private func header(compact: Bool) -> some View {
        let account = store.connected ? "Account #" + s.account : "Connect Vast.ai"
        let labelTransition = AnyTransition.asymmetric(
            insertion: .opacity.combined(with: .offset(x: -5)),
            removal: .opacity
        )
        return HStack(spacing:10) {
            HStack(spacing:8) {
                Image(nsImage:NSApplication.shared.applicationIconImage).resizable().frame(width:34,height:34)
                if !compact {
                    Text("Vast Monitor").font(.headline).fixedSize()
                        .transition(labelTransition)
                }
            }.frame(maxWidth:.infinity,alignment:.leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Vast Monitor")
            HStack(spacing:1) {
                ForEach(Page.allCases) { tab in
                    Button {
                        withAnimation(reduce ? nil : .spring(duration:0.47,bounce:0.1)) { store.page = tab }
                    } label: {
                        HStack(spacing:6) {
                            Image(systemName:tab.symbol)
                            if !compact {
                                HStack(spacing: 6) {
                                    Text(tab.rawValue).fixedSize()
                                    if tab == .alerts && alertCount > 0 {
                                        Text(String(alertCount)).font(.caption)
                                    }
                                }
                                .transition(labelTransition)
                            }
                        }
                        .font(.system(size:12,weight:.medium)).padding(.horizontal,12).frame(height:35)
                        .foregroundStyle(store.page == tab ? background : ink)
                        .background {
                            if store.page == tab { Capsule().fill(ink).matchedGeometryEffect(id:"tab",in:tabs) }
                        }.contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(tab.rawValue)
                    .accessibilityLabel(tab.rawValue)
                    .accessibilityValue(tab == .alerts && alertCount > 0 ? "\(alertCount) alerts" : "")
                    .accessibilityAddTraits(store.page == tab ? .isSelected : [])
                }
            }.padding(4).background(dark ? Color.graphite : Color.pearl,in:Capsule())
            HStack(spacing:13) {
                Button { changeTheme() } label: {
                    Image(systemName:dark ? "sun.max" : "moon").font(.title3)
                }.buttonStyle(.plain).help("Switch appearance").accessibilityLabel("Switch appearance")
                Button { login = .vast } label: {
                    if compact {
                        Image(systemName: store.connected ? "person.crop.circle.fill" : "person.crop.circle")
                            .font(.title3)
                            .transition(.opacity)
                    } else {
                        Text(account).fixedSize().transition(labelTransition)
                    }
                }
                .controlSize(.large)
                .disabled(store.busy)
                .help(account)
                .accessibilityLabel(account)
            }.frame(maxWidth:.infinity,alignment:.trailing)
        }
        .animation(reduce ? nil : .easeInOut(duration: 0.22), value: compact)
    }
    private func changeTheme() {
        guard !reduce, let view = NSApp.keyWindow?.contentView,
              let bitmap = view.bitmapImageRepForCachingDisplay(in:view.bounds) else { dark.toggle(); return }
        view.cacheDisplay(in:view.bounds,to:bitmap)
        let overlay = NSImageView(frame:view.bounds)
        let image = NSImage(size:view.bounds.size)
        image.addRepresentation(bitmap)
        overlay.image = image
        overlay.wantsLayer = true
        view.addSubview(overlay)
        let center = view.convert(view.window?.mouseLocationOutsideOfEventStream ?? .zero,from:nil)
        let radius = hypot(view.bounds.width,view.bounds.height)
        let shape = CAShapeLayer()
        shape.fillRule = .evenOdd
        shape.frame = overlay.bounds
        func hole(_ r: CGFloat) -> CGPath {
            let path = CGMutablePath()
            path.addRect(overlay.bounds)
            path.addEllipse(in:CGRect(x:center.x-r,y:center.y-r,width:r*2,height:r*2))
            return path
        }
        let effect = CABasicAnimation(keyPath:"path")
        effect.fromValue = hole(0.5)
        effect.toValue = hole(radius)
        effect.duration = 0.58
        effect.timingFunction = CAMediaTimingFunction(name:.easeInEaseOut)
        shape.path = hole(radius)
        overlay.layer?.mask = shape
        shape.add(effect,forKey:"reveal")
        dark.toggle()
        DispatchQueue.main.asyncAfter(deadline:.now()+0.6) { overlay.removeFromSuperview() }
    }
    private var title: some View {
        HStack(alignment:.center,spacing:12) {
            VStack(alignment:.leading,spacing:5) {
                Text(store.page == .overview ? "Host overview" : store.page.rawValue)
                    .font(.system(size:31,weight:.semibold)).tracking(-0.8)
                if store.page != .vitals {
                    if store.connected {
                        Text("Updated "+s.date.formatted(date:.omitted,time:.standard)+"  ·  UTC earnings days")
                            .foregroundStyle(.secondary)
                    } else { Text(store.restoringVast ? "Reconnecting to Vast.ai…" : "Vast.ai disconnected").foregroundStyle(.secondary) }
                }
            }
            Spacer()
            if store.page == .vitals ? store.connecting : store.busy { ProgressView().controlSize(.small) }
            Button {
                Task { await store.refreshCurrentPage() }
            } label: { Image(systemName:"arrow.clockwise") }.help("Refresh").disabled(store.page == .vitals ? store.connecting : store.busy || store.restoringVast)
            if store.page != .vitals {
                Picker("Currency",selection:$store.moneyUnit) {
                    Text("₹ INR").tag("INR")
                    Text("$ USD").tag("USD")
                }.labelsHidden().frame(width:83)
                Picker("Period",selection:$store.span) {
                    ForEach([7,14,30,90],id:\.self) { n in Text("Last \(n) days").tag(n) }
                }.labelsHidden().frame(width:130).disabled(store.busy)
                .onChange(of:store.span) { _, newValue in
                    if newValue != s.span { Task { await store.refresh() } }
                }
                Button { store.export() } label: { Label("Export",systemImage:"square.and.arrow.up") }
                    .disabled(!store.connected)
            }
        }.padding(.vertical,14)
    }
    @ViewBuilder private var content: some View {
        if store.page != .vitals && !store.connected {
            VStack(alignment:.leading,spacing:14) {
                Label("Connect your host account",systemImage:"server.rack").font(.title2.weight(.medium))
                Text("See your rented GPUs, earnings and payouts. Your key stays in memory until you disconnect or quit.")
                Button("Connect Vast.ai") { login = .vast }.controlSize(.large)
            }.panel()
            if store.page == .overview { vitalsSummary }
        } else {
            switch store.page {
            case .overview:
                summary
                HStack(alignment:.top,spacing:15) {
                    IncomePlot(store:store)
                    rental.frame(width:310)
                }
                vitalsSummary
                payouts
            case .vitals: vitals
            case .earnings:
                breakdown
                IncomePlot(store:store)
                payouts
                ledger
            case .machines: machines
            case .alerts: alerts
            }
        }
    }
    private var summary: some View {
        let n = s.machines.compactMap(\.count).reduce(0,+)
        let used = s.machines.compactMap(\.rented).reduce(0,+)
        let known = n > 0 && s.machines.allSatisfy { $0.rented != nil && $0.count != nil }
        return HStack(spacing:14) {
            Figure(title:"Period earnings",value:store.money(s.summary?.total),caption:"Last \(s.span) days",lead:true)
            Figure(title:"Today",value:store.money(s.days[s.last]?.total),caption:"Since 00:00 UTC")
            Figure(title:"Account balance",value:store.money(s.balance),caption:"Vast.ai")
            Figure(title:"Rented GPUs",value:known ? "\(used) / \(n)" : "—",caption:"\(s.machines.count) machines")
        }
    }
    private var breakdown: some View {
        HStack(spacing:14) {
            Figure(title:"Period earnings",value:store.money(s.summary?.total),caption:"Last \(s.span) days",lead:true)
            Figure(title:"GPU rental",value:store.money(s.summary?.gpu),caption:"Compute")
            Figure(title:"Storage",value:store.money(s.summary?.storage),caption:"Disk")
            Figure(title:"Bandwidth",value:store.money(s.summary?.network),caption:"Upload and download")
        }
    }
    private var rental: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("GPU rental").font(.title3.bold())
            if s.machines.isEmpty { Text("No machines reported.") }
            ForEach(s.machines.prefix(4)) { m in
                HStack {
                    VStack(alignment:.leading,spacing:4) {
                        Text(m.name).font(.headline).lineLimit(1)
                        Text(m.status+"  ·  "+m.gpu).font(.caption)
                    }
                    Spacer()
                    Button("Manage") { manage = m }
                }
                if let n = m.count, let used = m.rented {
                    ProgressView(value:Double(used),total:Double(n))
                    Text("\(used) of \(n) GPUs rented").font(.caption)
                }
                if s.machines.count == 1 {
                    Divider()
                    LabeledContent("GPU / hour",value:store.money(m.price,digits:3))
                    LabeledContent("Minimum bid",value:store.money(m.bid,digits:3))
                    LabeledContent("Reliability",value:measure(m.reliability,"%",digits:2))
                    LabeledContent("Temperature",value:measure(m.temperature,"°C"))
                }
            }
            if s.machines.count > 4 { Button("All machines") { store.page = .machines } }
        }.frame(minHeight:230,alignment:.topLeading).panel()
    }
    private var machines: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                TextField("Search machines, GPUs or locations",text:$store.query).textFieldStyle(.roundedBorder)
                Picker("Status",selection:$store.statusFilter) {
                    ForEach(["All","Rented","Partial","Idle","Online","Offline","Unknown"],id:\.self) { Text($0).tag($0) }
                }.frame(width:155)
            }
            if store.machines.isEmpty { Text("No matching machines.") }
            ForEach(store.machines) { machine in
                Divider()
                MachineRow(store:store,machine:machine) { manage = machine }
            }
        }.panel()
    }
    private var alerts: some View {
        VStack(alignment:.leading,spacing:15) {
            if alertCount == 0 {
                Text(s.machines.isEmpty ? "No machine readings." : "No alerts in the available readings.")
            }
            ForEach(s.machines) { m in
                ForEach(m.warnings,id:\.self) { message in
                    HStack {
                        Image(systemName:"exclamationmark.triangle").foregroundStyle(.orange)
                        Text(m.name).bold()
                        Text(message)
                        Spacer()
                        Button("Inspect") { manage = m }
                    }
                }
            }
        }.panel()
    }
    private var ledger: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("Daily breakdown").font(.title3.bold())
            Grid(alignment:.trailing,horizontalSpacing:24,verticalSpacing:9) {
                GridRow {
                    Text("Date UTC").frame(maxWidth:.infinity,alignment:.leading)
                    Text("GPU rental")
                    Text("Storage")
                    Text("Bandwidth")
                    Text("Total")
                }.foregroundStyle(.secondary)
                ForEach(Array((s.first...s.last).reversed()),id:\.self) { day in
                    let item = s.days[day]
                    GridRow {
                        Text(utcDate(dayDate(day))).frame(maxWidth:.infinity,alignment:.leading)
                        Text(store.money(item?.gpu))
                        Text(store.money(item?.storage))
                        Text(store.money(item?.network))
                        Text(store.money(item?.total)).bold()
                    }
                }
            }.monospacedDigit()
        }.panel()
    }
    private var payouts: some View {
        let show = showAll || store.page == .earnings
        let paid = s.payouts.filter { $0.paid != nil }.map(\.amount).reduce(0,+)
        let pending = s.payouts.filter { $0.paid == nil }.map(\.amount).reduce(0,+)
        return VStack(alignment:.leading,spacing:13) {
            HStack {
                Text("Payouts").font(.title3.bold())
                Spacer()
                if !s.payouts.isEmpty { Text("Paid "+store.money(paid)+"   ·   Pending "+store.money(pending)) }
            }
            if s.payouts.isEmpty {
                Text(s.errors.contains(where: { $0.hasPrefix("Payouts") }) ? "Payouts unavailable." : "No payout invoices in this period.")
            }
            ForEach(s.payouts.prefix(show ? s.payouts.count : 3)) { p in
                Divider()
                HStack {
                    Text(utcDate(p.date)).frame(width:130,alignment:.leading)
                    Text(p.method).frame(width:140,alignment:.leading)
                    Text(p.paid.map { "Paid  ·  "+utcDate($0) } ?? "Pending")
                    Spacer()
                    Text(store.money(p.amount)).monospacedDigit().bold()
                }
            }
            if store.page == .overview && s.payouts.count > 3 {
                Button(showAll ? "Show less" : "All payouts") { showAll.toggle() }
            }
        }.panel()
    }
    private var vitals: some View {
        VitalPanel(store:store,hour:$hour) { login = .vitals }
    }
    private var vitalsSummary: some View {
        VitalsSummary(store: store, connect: { login = .vitals }, openVitals: { store.page = .vitals })
    }
    private var footer: some View {
        HStack {
            if store.moneyUnit == "INR" {
                Text("₹"+measure(store.rate,"",digits:2)+" per USD  ·  "+store.rateDate)
            }
            Spacer()
            Link("Vast.ai console ↗",destination:URL(string:"https://cloud.vast.ai/")!)
        }.font(.caption).foregroundStyle(.secondary).padding(.vertical,6)
    }
}

@MainActor struct MachineRow: View {
    @ObservedObject var store: Dashboard
    let machine: Machine
    let inspect: () -> Void
    var body: some View {
        HStack(spacing:16) {
            VStack(alignment:.leading,spacing:4) {
                Text(machine.name).bold()
                Text("#"+machine.id+"  ·  "+machine.gpu).font(.caption)
            }.frame(maxWidth:.infinity,alignment:.leading)
            Text(machine.status)
            Text((machine.rented.map { String($0) } ?? "–")+" / "+(machine.count.map { String($0) } ?? "–")+" rented")
            Text(measure(machine.temperature,"°C"))
            Text(measure(machine.reliability,"%",digits:2)+" reliable")
            Text(store.money(machine.price,digits:3)+"/hr")
            Text(store.money(store.snapshot.hosts[machine.id]?.total)).bold()
            Button("Manage",action:inspect)
        }.monospacedDigit()
    }
}
