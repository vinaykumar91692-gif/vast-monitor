import SwiftUI
import AppKit
import QuartzCore
import CoreImage

@main
@MainActor struct VastMonitor: App {
    @StateObject private var store = Dashboard()
    @AppStorage("dark") private var dark = true
    @AppStorage(MonitorTheme.storageKey) private var themeID = "graphite"
    var body: some Scene {
        Window("Vast Monitor", id:"main") {
            Console(store:store,dark:$dark)
                .environment(\.monitorTheme, MonitorTheme.named(themeID))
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

struct VMCanvasGeometry: Equatable {
    var size: CGSize
    var origin: CGPoint
}

private struct VMCanvasKey: EnvironmentKey {
    static let defaultValue = VMCanvasGeometry(size: CGSize(width: 1280, height: 890), origin: .zero)
}
extension EnvironmentValues {
    var vmCanvas: VMCanvasGeometry {
        get { self[VMCanvasKey.self] }
        set { self[VMCanvasKey.self] = newValue }
    }
}

/// Draws the theme wallpaper aligned to the window inside a glass shape and blurs it by the
/// user's Glass blur setting, so every panel gets a real adjustable frosted-backdrop effect.
struct BlurredWallpaper<S: Shape>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.monitorTheme) private var theme
    @Environment(\.vmCanvas) private var canvas
    @AppStorage("glassTransparency") private var glassTransparency = 0.0
    let shape: S

    var body: some View {
        GeometryReader { geo in
            // Window-global origin for both the wallpaper and the panel, so the picture behind
            // the glass is the exact slice of the window wallpaper that sits at that spot.
            let origin = geo.frame(in: .global).origin
            if theme.id != "graphite", let wallpaper = theme.backgroundImage(dark: scheme == .dark) {
                // Same frame and centring as the window wallpaper, shifted by the panel's offset from
                // the wallpaper's top-left, so the picture behind the glass lines up exactly.
                Image(nsImage: wallpaper).resizable().scaledToFill()
                    .frame(width: canvas.size.width, height: canvas.size.height)
                    // Blur follows the single Glass transparency slider: 0 % = 16 pt frosted, 100 % = crystal clear.
                    .blur(radius: max(0, 16 * (1 - min(100, max(0, glassTransparency)) / 100)), opaque: true)
                    .offset(x: canvas.origin.x - origin.x, y: canvas.origin.y - origin.y)
            }
        }
        .clipShape(shape)
        .allowsHitTesting(false)
    }
}

@MainActor struct Surface: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.monitorTheme) private var theme
    @AppStorage("glassTransparency") private var glassTransparency = 0.0
    var inverted: Bool
    func body(content: Content) -> some View {
        let dark = scheme == .dark
        let colors = theme.colors(dark: dark)
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let backdrop = inverted ? colors.accent : colors.panel
        // Lead (inverted) cards are solid accent for guaranteed contrast; glass panels use the
        // per-theme fill strength derived from the wallpaper's brightest / darkest regions.
        let strength: Double = theme.id == "graphite" ? 1.0 : (inverted ? 1.0 : theme.glassStrength(dark: dark, transparency: glassTransparency))
        // At high transparency a reader scrim (black in dark, white in light) sits under the panel tint so
        // text stays readable over bright wallpapers while the wallpaper still shows through.
        let scrim: Double = theme.id == "graphite" || inverted ? 0 : min(0.6, max(0, glassTransparency) / 100 * (dark ? 0.55 : 0.45))
        let ink = inverted ? colors.background : colors.ink
        return content.padding(19).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            .foregroundStyle(ink)
            .background {
                ZStack {
                    shape.fill(backdrop)
                    if strength < 0.999 {
                        BlurredWallpaper(shape: shape)
                        if scrim > 0.001 { shape.fill((dark ? Color.black : Color.white).opacity(scrim)) }
                    }
                    shape.fill(backdrop.opacity(strength))
                    shape.fill(LinearGradient(colors: [Color.white.opacity(theme.id == "graphite" ? 0.0 : (dark ? 0.09 : 0.18)), Color.white.opacity(0)],
                                              startPoint: .topLeading, endPoint: .bottomTrailing))
                }
                .allowsHitTesting(false)
            }
            .overlay(shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(dark ? 0.34 : 0.80), Color.white.opacity(dark ? 0.07 : 0.22)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
            .shadow(color: .black.opacity(dark ? 0.22 : 0.07), radius: 18, y: 8)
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
    @State private var canvasSize: CGSize = .zero
    @State private var canvasOrigin: CGPoint = .zero
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.scenePhase) private var phase
    @State private var login: Login?
    @State private var manage: Machine?
    @AppStorage("vitalsRange") private var vitalsRange = VitalsRange.live
    @AppStorage("glassTransparency") private var glassTransparency = 0.0
    @Environment(\.monitorTheme) private var theme
    private var colors: (background: Color, panel: Color, accent: Color, ink: Color) { theme.colors(dark: dark) }
    private var ink: Color { colors.ink }
    /// Panel/capsule fill strength for the selected theme in the current appearance.
    private var glass: Double { theme.glassStrength(dark: dark, transparency: glassTransparency) }
    /// Reader scrim under capsule tints at high transparency (keeps chrome text readable on bright art).
    private var scrim: Double { theme.id == "graphite" ? 0 : min(0.6, max(0, glassTransparency) / 100 * (dark ? 0.55 : 0.45)) }
    private func record(_ canvas: GeometryProxy) {
        canvasSize = canvas.size
        let origin = canvas.frame(in: .global).origin
        if origin != canvasOrigin { canvasOrigin = origin }
    }
    private var background: Color { colors.background }
    private var s: Snapshot { store.snapshot }
    private var alertCount: Int { s.machines.reduce(0) { $0 + $1.warnings.count } }
    var body: some View {
        GeometryReader { window in
            let width = window.size.width
            let gutter = max(24, min(76, width * 0.028))
            let chartHeight = 200 + max(0, min(500, (window.size.height - 900) * 0.9))
            VStack(spacing: 0) {
                header(compact: width < 1040)
                    .padding(.horizontal, gutter)
                    .frame(height: 67)
                ScrollView {
                    VStack(alignment: .leading, spacing: 15) {
                        title
                        if store.page != .vitals {
                            if !store.warning.isEmpty { Text(store.warning).foregroundStyle(.orange) }
                            if !store.receipt.isEmpty { Text(store.receipt).foregroundStyle(Color.moss) }
                            ForEach(s.errors, id: \.self) { Text($0).foregroundStyle(.orange) }
                        }
                        content(width: width - 2 * gutter, chartHeight: chartHeight)
                        footer
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, gutter)
                    .padding(.bottom, 26)
                }
                .id(store.page)
            }
            .environment(\.vmCanvas, VMCanvasGeometry(size: canvasSize == .zero ? window.size : canvasSize, origin: canvasOrigin))
        }
        .coordinateSpace(name: "vmRoot")
        .foregroundStyle(ink).tint(colors.accent)
        .background {
            GeometryReader { canvas in
                ZStack {
                    background
                    if theme.id != "graphite", let wallpaper = theme.backgroundImage(dark: dark) {
                        Image(nsImage: wallpaper).resizable().scaledToFill()
                            .frame(width: canvas.size.width, height: canvas.size.height)
                            .clipped()
                    }
                }
                .onAppear { record(canvas) }
                .onChange(of: canvas.size) { _, _ in record(canvas) }
            }.ignoresSafeArea()
        }
        .sheet(item:$login) { kind in SignInView(store:store,kind:kind) }
        .sheet(item:$manage) { machine in ManageView(store:store,host:machine) }
        .onOpenURL { url in
            guard url.scheme == "vastmonitor", url.host == "widget" else { return }
            switch url.path {
            case "/overview": store.page = .overview
            case "/fleet": store.page = .machines
            case "/earnings": store.page = .earnings
            case "/vitals": store.page = .vitals
            default: break
            }
        }
        .task {
            WidgetPublishing.refreshCatalog()
            AnomalyNotifier.shared.request()
            await store.restoreConnections()
            if !DemoData.enabled && UpdateChecker.autoCheck { await UpdateChecker.shared.check() }
        }
        .task {
            await store.updateRate()
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds:21_600_000_000_000) } catch { return }
                await store.updateRate()
            }
        }
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(AlertRules.refreshInterval)) } catch { return }
                await store.pruneVitalsHistory()
                if phase == .active && login == nil && manage == nil {
                    if store.vitalsSource != nil { await store.updateHistory() }
                    else if store.savedVitals { await store.restoreVitals() }
                    if !store.connected && store.savedVast { await store.restoreVast() }
                }
                if store.connected && login == nil && manage == nil { await store.refresh() }
            }
        }
    }
    private func header(compact: Bool) -> some View {
        let account = store.connected ? "Account #" + s.account :
            store.loadingAccount ? "Restoring Vast.ai…" :
            store.savedVast ? "Saved Vast.ai account" : "Connect Vast.ai"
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
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background {
                ZStack {
                    BlurredWallpaper(shape: Capsule())
                    Capsule().fill((dark ? Color.black : Color.white).opacity(scrim))
                    Capsule().fill(colors.panel.opacity(glass))
                    Capsule().fill(LinearGradient(colors: [Color.white.opacity(theme.id == "graphite" ? 0.0 : (dark ? 0.09 : 0.16)), Color.white.opacity(0)],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing))
                }
                .allowsHitTesting(false)
            }
            .overlay(Capsule().strokeBorder(LinearGradient(colors: [Color.white.opacity(dark ? 0.32 : 0.78), Color.white.opacity(dark ? 0.07 : 0.22)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
            .frame(maxWidth:.infinity,alignment:.leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Vast Monitor")
            HStack(spacing:1) {
                ForEach(Page.allCases) { tab in
                    Button {
                        store.page = tab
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
                            if store.page == tab { Capsule().fill(colors.accent).matchedGeometryEffect(id:"tab",in:tabs) }
                        }.contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(tab.rawValue)
                    .accessibilityLabel(tab.rawValue)
                    .accessibilityValue(tab == .alerts && alertCount > 0 ? "\(alertCount) alerts" : "")
                    .accessibilityAddTraits(store.page == tab ? .isSelected : [])
                }
            }.padding(4).background {
                ZStack {
                    BlurredWallpaper(shape: Capsule())
                    Capsule().fill((dark ? Color.black : Color.white).opacity(scrim))
                    Capsule().fill(colors.panel.opacity(glass))
                    Capsule().fill(LinearGradient(colors: [Color.white.opacity(theme.id == "graphite" ? 0.0 : (dark ? 0.09 : 0.16)), Color.white.opacity(0)],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing))
                }
            }.overlay(Capsule().strokeBorder(LinearGradient(colors: [Color.white.opacity(dark ? 0.32 : 0.78), Color.white.opacity(dark ? 0.07 : 0.22)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
                .animation(reduce ? nil : .spring(duration: 0.47, bounce: 0.1), value: store.page)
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
                .disabled(store.busy || store.loadingAccount)
                .help(account)
                .accessibilityLabel(account)
            }
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background {
                ZStack {
                    BlurredWallpaper(shape: Capsule())
                    Capsule().fill((dark ? Color.black : Color.white).opacity(scrim))
                    Capsule().fill(colors.panel.opacity(glass))
                    Capsule().fill(LinearGradient(colors: [Color.white.opacity(theme.id == "graphite" ? 0.0 : (dark ? 0.09 : 0.16)), Color.white.opacity(0)],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing))
                }
                .allowsHitTesting(false)
            }
            .overlay(Capsule().strokeBorder(LinearGradient(colors: [Color.white.opacity(dark ? 0.32 : 0.78), Color.white.opacity(dark ? 0.07 : 0.22)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
            .frame(maxWidth:.infinity,alignment:.trailing)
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
    private var updateLabel: String {
        if store.page == .machines {
            return s.machinesDate.map { "Updated " + $0.formatted(date: .omitted, time: .shortened) }
                ?? "Machine data unavailable"
        }
        if store.page == .overview {
            return "Updated " + s.date.formatted(date: .omitted, time: .shortened)
        }
        return "Updated " + s.date.formatted(date: .omitted, time: .shortened) + "  ·  UTC earnings days"
    }
    private var title: some View {
        HStack(alignment:.center,spacing:12) {
            VStack(alignment:.leading,spacing:5) {
                Text(store.page == .overview ? "Host overview" : store.page.rawValue)
                    .font(.system(size:31,weight:.semibold)).tracking(-0.8)
                if store.page == .settings {
                    Text("Changes are saved automatically").foregroundStyle(.secondary)
                } else if store.page != .vitals {
                    if store.connected {
                        Text(updateLabel)
                            .foregroundStyle(.secondary)
                    } else {
                        let message = store.loadingAccount ? "Restoring saved connection…" :
                            store.vastNeedsApproval ? "Keychain approval required" :
                            store.savedVast ? "Couldn’t reach saved account" : "Vast.ai disconnected"
                        Text(message).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background {
                ZStack {
                    BlurredWallpaper(shape: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    RoundedRectangle(cornerRadius: 18, style: .continuous).fill((dark ? Color.black : Color.white).opacity(scrim))
                    RoundedRectangle(cornerRadius: 18, style: .continuous).fill(colors.panel.opacity(glass))
                    RoundedRectangle(cornerRadius: 18, style: .continuous).fill(LinearGradient(colors: [Color.white.opacity(theme.id == "graphite" ? 0.0 : (dark ? 0.09 : 0.16)), Color.white.opacity(0)],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing))
                }
                .allowsHitTesting(false)
            }
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(LinearGradient(colors: [Color.white.opacity(dark ? 0.32 : 0.78), Color.white.opacity(dark ? 0.07 : 0.22)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
            Spacer()
            HStack(spacing: 10) {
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
            }
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background {
                ZStack {
                    BlurredWallpaper(shape: Capsule())
                    Capsule().fill((dark ? Color.black : Color.white).opacity(scrim))
                    Capsule().fill(colors.panel.opacity(glass))
                    Capsule().fill(LinearGradient(colors: [Color.white.opacity(theme.id == "graphite" ? 0.0 : (dark ? 0.09 : 0.16)), Color.white.opacity(0)],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing))
                }
                .allowsHitTesting(false)
            }
            .overlay(Capsule().strokeBorder(LinearGradient(colors: [Color.white.opacity(dark ? 0.30 : 0.75), Color.white.opacity(dark ? 0.06 : 0.20)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
        }.padding(.vertical,14)
    }
    @ViewBuilder private func content(width: CGFloat, chartHeight: CGFloat) -> some View {
        if store.page != .vitals && !store.connected {
            if store.loadingAccount {
                HStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Text("Loading your Vast.ai account").foregroundStyle(.secondary)
                }.panel()
            } else if store.savedVast {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Resume your saved Vast.ai connection").font(.title3.weight(.semibold))
                    HStack {
                        Button(store.vastNeedsApproval ? "Allow Keychain access…" : "Retry") {
                            Task { await store.restoreVast(interactive: store.vastNeedsApproval) }
                        }
                        Button("Manage connection") { login = .vast }
                    }
                }.panel()
            } else {
                VStack(alignment:.leading,spacing:14) {
                    Label("Connect your host account",systemImage:"server.rack").font(.title2.weight(.medium))
                    Text("See your rented GPUs, earnings and payouts. Your key is stored in Keychain.")
                    Button("Connect Vast.ai") { login = .vast }.controlSize(.large)
                }.panel()
            }
            if store.page == .overview { vitalsSummary }
        } else {
            switch store.page {
            case .overview:
                let plotHeight = max(245, min(550, chartHeight * 0.72 + 55))
                summary
                HStack(alignment: .top, spacing: 15) {
                    IncomePlot(store: store, height: plotHeight)
                        .frame(maxHeight: .infinity, alignment: .top)
                    overviewSidebar
                        .frame(width: max(290, min(495, width * 0.28)))
                        .frame(maxHeight: .infinity, alignment: .top)
                }
                vitalsSummary
            case .vitals: vitals
            case .earnings:
                breakdown
                IncomePlot(store: store, height: min(430, max(290, chartHeight)))
                ledger
                payoutHistory
            case .machines: machines
            case .alerts: alerts
            case .settings: SettingsPage(store: store, dark: $dark)
            }
        }
    }
    private var summary: some View {
        let total = s.machines.compactMap(\.count).reduce(0, +)
        let rented = s.machines.compactMap(\.rented).reduce(0, +)
        let known = s.machinesDate != nil && s.machines.allSatisfy { $0.rented != nil && $0.count != nil }
        let count = s.machines.count
        return HStack(spacing: 0) {
            summaryMetric("Today", store.money(s.days[s.last]?.total), detail: "Since 00:00 UTC")
            Divider().frame(height: 44)
            summaryMetric("Period earnings", store.money(s.summary?.total), detail: "Last \(s.span) days")
            Divider().frame(height: 44)
            summaryMetric("Account balance", store.money(s.balance),
                          detail: store.moneyUnit == "INR" ? "Vast.ai · INR estimate" : "Reported by Vast.ai")
                .help("Reported balance " + store.money(s.balance, currency: "USD"))
            Divider().frame(height: 44)
            summaryMetric("GPUs rented", known ? "\(rented) / \(total)" : "—",
                          detail: s.machinesDate == nil ? "Fleet unavailable" : count == 1 ? "1 machine" : "\(count) machines")
        }
        .panel()
    }

    private func summaryMetric(_ title: String, _ value: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.subheadline.weight(.medium)).lineLimit(1)
            Text(value).font(.system(size: 27, weight: .semibold, design: .rounded))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
                .contentTransition(.numericText())
                .animation(reduce ? nil : .easeOut(duration: 0.3), value: value)
            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var breakdown: some View {
        HStack(spacing:14) {
            Figure(title:"Period earnings",value:store.money(s.summary?.total),caption:"Last \(s.span) days",lead:true)
            Figure(title:"GPU rental",value:store.money(s.summary?.gpu),caption:"Compute")
            Figure(title:"Storage",value:store.money(s.summary?.storage),caption:"Disk")
            Figure(title:"Bandwidth",value:store.money(s.summary?.network),caption:"Upload and download")
        }
    }
    private var overviewSidebar: some View {
        VStack(alignment: .leading, spacing: 14) {
            rental
            Divider()
            payoutDetails
        }
        .fixedSize(horizontal: false, vertical: true)
        .panel()
    }

    private var rental: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("GPU rental", systemImage: "server.rack")
                .font(.title3.weight(.semibold))
            if s.machines.isEmpty {
                Text(s.machinesDate == nil ? "Machine data unavailable." : "No machines reported.")
                    .foregroundStyle(.secondary)
            }
            ForEach(s.machines.prefix(4)) { machine in
                if machine.id != s.machines.first?.id { Divider() }
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(machine.name).font(.headline).lineLimit(1)
                            Text(machine.displayGPU + " · " + machine.status)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 6)
                        Button("Manage") { manage = machine }
                    }
                    if let count = machine.count, let used = machine.rented {
                        ProgressView(value: Double(used), total: Double(count))
                            .accessibilityLabel("\(used) of \(count) GPUs rented")
                        if s.machines.count > 1 {
                            Text("\(used) of \(count) GPUs rented").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if s.machines.count == 1 {
                        VStack(spacing: 6) {
                            rentalDetail("GPU / hour", store.money(machine.price, digits: store.priceDigits))
                            rentalDetail("Minimum bid", store.money(machine.bid, digits: store.priceDigits))
                            rentalDetail("Reliability", measure(machine.reliability, "%", digits: 2))
                            rentalDetail("Temperature", measure(machine.temperature, "°C"))
                        }
                        .padding(.top, 3)
                    }
                }
            }
            if s.machines.count > 4 { Button("All machines") { store.page = .machines } }
        }
    }

    private func rentalDetail(_ name: String, _ value: String) -> some View {
        HStack {
            Text(name).foregroundStyle(.secondary)
            Spacer(minLength: 6)
            Text(value).monospacedDigit()
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
    private var machines: some View {
        MachinesPage(store: store) { manage = $0 }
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
            Grid(alignment:.trailing,horizontalSpacing:22,verticalSpacing:9) {
                GridRow {
                    Text("Date UTC").frame(maxWidth:.infinity,alignment:.leading)
                    Text("GPU rental")
                    Text("Storage")
                    Text("Upload")
                    Text("Download")
                    Text("Total")
                }.foregroundStyle(.secondary)
                ForEach(Array((s.first...s.last).reversed()),id:\.self) { day in
                    let item = s.days[day]
                    GridRow {
                        Text(utcDate(dayDate(day))).frame(maxWidth:.infinity,alignment:.leading)
                        Text(store.money(item?.gpu))
                        Text(store.money(item?.storage))
                        Text(store.money(item?.upload))
                        Text(store.money(item?.download))
                        Text(store.money(item?.total)).bold()
                    }
                }
            }.monospacedDigit()
        }.panel()
    }
    private var payoutHistory: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Label("Payout history", systemImage: "wallet.bifold").font(.title3.bold())
                Spacer(minLength: 8)
                if let payout = s.nextPayout {
                    HStack(spacing: 8) {
                        Text("Next payout").font(.caption).foregroundStyle(.secondary)
                        Text(store.money(payout.amount)).font(.subheadline.weight(.semibold)).monospacedDigit()
                        Text("Pending").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Color.secondary.opacity(0.14), in: Capsule())
                        Text(payout.method + " · Issued " + utcDate(payout.date))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else if s.payoutsCheckedAt != nil {
                    Text("No pending payout.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if s.payouts.isEmpty {
                Text(s.payoutsLoaded ? "No payouts in this period." : "Payout history unavailable.")
                    .foregroundStyle(.secondary)
            } else {
                Grid(alignment:.trailing,horizontalSpacing:22,verticalSpacing:9) {
                    GridRow {
                        Text("Date").frame(maxWidth:.infinity,alignment:.leading)
                        Text("Invoice ID")
                        Text("Paid date")
                        Text("Service")
                        Text("Amount")
                    }.foregroundStyle(.secondary)
                    ForEach(s.payouts.prefix(10)) { item in
                        GridRow {
                            Text(utcDate(item.date)).frame(maxWidth:.infinity,alignment:.leading)
                            Text(item.id.isEmpty ? "—" : item.id)
                            Text(item.paid.map { utcDate($0) } ?? "Pending")
                                .foregroundStyle(item.paid == nil ? .secondary : .primary)
                            Text(item.method)
                            Text(store.money(item.amount)).bold()
                        }
                    }
                }.monospacedDigit()
            }
        }.panel()
    }

    private var payoutDetails: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("Next payout", systemImage: "wallet.bifold")
                .font(.title3.weight(.semibold))
            if let payout = s.nextPayout {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Text(store.money(payout.amount))
                            .font(.title2.weight(.semibold)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.65)
                        Text("Pending").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    }
                    Text(payout.method + " · Issued " + utcDate(payout.date))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            } else if s.payoutsCheckedAt != nil {
                Text("No pending payout.").foregroundStyle(.secondary)
            } else {
                Text("Payout information unavailable.").foregroundStyle(.secondary)
            }
        }
    }
    private var vitals: some View {
        VitalPanel(store:store,range:$vitalsRange) { login = .vitals }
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
        }.font(.caption).foregroundStyle(.secondary)
        .padding(.horizontal, 12).padding(.vertical, 5)
        .background {
            ZStack {
                BlurredWallpaper(shape: Capsule())
                Capsule().fill((dark ? Color.black : Color.white).opacity(scrim))
                    Capsule().fill(colors.panel.opacity(glass))
                Capsule().fill(LinearGradient(colors: [Color.white.opacity(theme.id == "graphite" ? 0.0 : (dark ? 0.09 : 0.16)), Color.white.opacity(0)],
                                              startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .allowsHitTesting(false)
        }
        .overlay(Capsule().strokeBorder(LinearGradient(colors: [Color.white.opacity(dark ? 0.25 : 0.70), Color.white.opacity(dark ? 0.06 : 0.20)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
    }
}
