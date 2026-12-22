import SwiftUI
import Combine

/// Set by --shots: ImageRenderer can't draw TextField/ScrollView, so those render as static stand-ins.
enum Look { static var staticShots = false }

struct Snapshot {
    var s: Settings
    var networks: [String]
    var status: String
    var chips: [Chip]
    var notice: String?
    var active: Bool
    var busy = false
    var wifiRules: Bool
    var hotspotListed: Bool
    var suggestion: String?
    var passwordPrompt: String?
    var passwordWrong = false
}

final class Controller: ObservableObject {
    let engine: Engine
    let q = DispatchQueue(label: "tuck.engine")
    @Published var snap: Snapshot
    private var timer: DispatchSourceTimer?
    private var lidTimer: DispatchSourceTimer?
    private var activity: NSObjectProtocol?

    init(engine: Engine, live: Bool) {
        self.engine = engine
        self.snap = Controller.snapshot(engine)
        engine.onChange = { [weak self] in self?.publish() }
        guard live else { return }
        let lt = DispatchSource.makeTimerSource(queue: q)
        lt.schedule(deadline: .now() + 5, repeating: 5)
        lt.setEventHandler { [weak self] in self?.engine.lidCheck() }
        lt.resume(); lidTimer = lt
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 15, repeating: 15)
        t.setEventHandler { [weak self] in
            guard let self = self else { return }
            self.engine.tick()
            self.updateActivity()
        }
        t.resume(); timer = t
    }

    static func snapshot(_ e: Engine) -> Snapshot {
        Snapshot(s: e.s, networks: e.networks, status: e.statusLine, chips: e.chips, notice: e.notice,
                 active: e.active, wifiRules: e.wifiRulesAvailable, hotspotListed: e.hotspotListed, suggestion: e.suggestedPlace,
                 passwordPrompt: e.passwordPrompt, passwordWrong: e.passwordWrong)
    }

    // runs on q
    private func publish() {
        let sn = Controller.snapshot(engine)
        DispatchQueue.main.async { self.snap = sn }
    }

    /// While active, tell macOS not to nap the app so the guards keep running with the lid closed.
    private func updateActivity() {
        if engine.active, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep], reason: "Tuck guards")
        } else if !engine.active, let a = activity {
            ProcessInfo.processInfo.endActivity(a); activity = nil
        }
    }

    func run(busy: Bool = false, _ f: @escaping (Engine) -> Void) {
        if busy { snap.busy = true }
        q.async { [self] in f(engine); updateActivity(); publish() }
    }

    func toggleGo() { run(busy: true) { $0.active ? $0.stop() : $0.go() } }
    func restore() { run(busy: true) { _ = $0.restoreSleep() } }
    func goFromNotification() { run(busy: true) { if !$0.active { $0.go() } } }
    func refresh() { run { $0.loadNetworks(); $0.refresh() } }

    func bind(_ kp: WritableKeyPath<Settings, Bool>) -> Binding<Bool> {
        Binding(get: { self.snap.s[keyPath: kp] }, set: { v in
            self.snap.s[keyPath: kp] = v
            self.run { $0.s[keyPath: kp] = v; $0.save() }
        })
    }
    var silentBinding: Binding<Bool> {
        Binding(get: { self.snap.s.silent }, set: { v in
            self.run(busy: true) { _ = $0.setSilent(v) }
        })
    }
    func setHotspot(_ n: String) { snap.s.hotspot = n; run { $0.s.hotspot = n; $0.save() } }
    func setThreshold(_ v: Int) { snap.s.threshold = v; run { $0.s.threshold = v; $0.save() } }
    func addStop(_ n: String) { run { $0.addStopNetwork(n) } }
    func removeStop(_ n: String) { run { $0.removeStopNetwork(n) } }
    func toggleStop(_ n: String) {
        if Places.contains(snap.s.stopNetworks, n) { removeStop(n) } else { addStop(n) }
    }
    func finishSetup(_ hotspot: String?, password: String?) { run(busy: true) { $0.finishSetup(hotspot: hotspot, password: password) } }
    func savePassword(_ pw: String) { run(busy: true) { $0.submitPassword(pw) } }
    func changePassword() { run { $0.requestPasswordChange() } }
    func skipSetup() { run { $0.skipSetup() } }
}

// MARK: - Look

private let ink = Color.white
private let dim = Color.white.opacity(0.5)
private let faint = Color.white.opacity(0.3)
private let cardFill = Color(white: 17 / 255)        // #111 on #000
private let hairline = Color.white.opacity(0.09)

struct Switch: View {
    @Binding var on: Bool
    var body: some View {
        ZStack(alignment: on ? .trailing : .leading) {
            Capsule().fill(on ? Color.white : Color.white.opacity(0.12))
            Circle().fill(on ? Color.black : Color.white.opacity(0.8)).frame(width: 14, height: 14).padding(2)
        }
        .frame(width: 32, height: 18)
        .contentShape(Capsule())
        .onTapGesture { withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) { on.toggle() } }
    }
}

struct SectionHeader: View {
    let text: String
    var body: some View {
        HStack {
            Text(text.uppercased()).font(.system(size: 9.5, weight: .semibold)).tracking(0.9).foregroundColor(faint)
            Spacer()
        }
        .padding(.horizontal, 6).padding(.bottom, 5)
    }
}

struct Card<C: View>: View {
    @ViewBuilder let content: C
    var body: some View {
        VStack(spacing: 0) { content }
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(cardFill))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(hairline, lineWidth: 0.5))
    }
}

struct Hair: View {
    var inset: CGFloat = 38
    var body: some View { Rectangle().fill(Color.white.opacity(0.07)).frame(height: 0.5).padding(.leading, inset) }
}

struct Icon: View {
    let name: String
    var body: some View {
        Image(systemName: name).font(.system(size: 12, weight: .regular)).foregroundColor(Color.white.opacity(0.7))
            .frame(width: 18, alignment: .center)
    }
}

/// One settings row: monochrome symbol, short label, optional secondary line, trailing control.
struct SettingRow<Trailing: View, Sub: View>: View {
    let icon: String
    let title: String
    @ViewBuilder var sub: Sub
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(spacing: 10) {
            Icon(name: icon)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13)).foregroundColor(ink).lineLimit(1)
                sub
            }
            Spacer(minLength: 6)
            trailing
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(minHeight: 38)
    }
}
extension SettingRow where Sub == EmptyView {
    init(icon: String, title: String, @ViewBuilder trailing: () -> Trailing) {
        self.icon = icon; self.title = title; self.sub = EmptyView(); self.trailing = trailing()
    }
}

struct Pill: View {
    let chip: Chip
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: chip.icon).font(.system(size: 8.5, weight: .medium))
            Text(chip.text).font(.system(size: 10.5, weight: .medium)).lineLimit(1)
        }
        .foregroundColor(Color.white.opacity(0.72))
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Capsule().fill(Color.white.opacity(0.06)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.1), lineWidth: 0.5))
    }
}

/// Wraps children onto new lines (chips).
struct Flow: Layout {
    var spacing: CGFloat = 6
    var center = false
    var maxItem: CGFloat = .infinity
    private func rows(_ maxW: CGFloat, _ subviews: Subviews) -> [[(Int, CGSize)]] {
        var out: [[(Int, CGSize)]] = [[]], x: CGFloat = 0
        for (i, v) in subviews.enumerated() {
            let ideal = v.sizeThatFits(.unspecified)
            let w = min(ideal.width, maxW, maxItem)
            let sz = w < ideal.width ? v.sizeThatFits(ProposedViewSize(width: w, height: nil)) : ideal
            if x > 0, x + sz.width > maxW { out.append([]); x = 0 }
            out[out.count - 1].append((i, sz)); x += sz.width + spacing
        }
        return out
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 300
        let r = rows(maxW, subviews)
        let h = r.map { $0.map(\.1.height).max() ?? 0 }.reduce(0, +) + spacing * CGFloat(max(0, r.count - 1))
        return CGSize(width: maxW, height: h)
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = b.minY
        for row in rows(b.width, subviews) {
            let w = row.map(\.1.width).reduce(0, +) + spacing * CGFloat(max(0, row.count - 1))
            var x = center ? b.minX + (b.width - w) / 2 : b.minX
            let h = row.map(\.1.height).max() ?? 0
            for (i, sz) in row {
                subviews[i].place(at: CGPoint(x: x, y: y + (h - sz.height) / 2), proposal: ProposedViewSize(sz))
                x += sz.width + spacing
            }
            y += h + spacing
        }
    }
}

// MARK: - The resin orb

struct OrbStyle: ButtonStyle {
    let active: Bool
    let busy: Bool
    func makeBody(configuration: Configuration) -> some View {
        Orb(active: active, busy: busy, pressed: configuration.isPressed)
    }
}

struct Orb: View {
    let active: Bool
    let busy: Bool
    var pressed = false
    private let size: CGFloat = 118

    var body: some View {
        Group {
            if Look.staticShots || !active {
                orb(breath: active ? 0.6 : 0)
            } else {
                TimelineView(.animation(minimumInterval: 1 / 30, paused: false)) { ctx in
                    let t = ctx.date.timeIntervalSinceReferenceDate
                    orb(breath: (sin(t * 2 * .pi / 3.4) + 1) / 2)
                }
            }
        }
        .frame(width: 210, height: 150)
        .scaleEffect(pressed ? 0.955 : 1)
        .animation(.spring(response: 0.22, dampingFraction: 0.6), value: pressed)
        .contentShape(Circle().size(width: size, height: size).offset(x: (210 - size) / 2, y: (150 - size) / 2))
    }

    private func orb(breath b: Double) -> some View {
        let warm = Color(red: 1, green: 0.82, blue: 0.56)
        let fill = active
            ? [Color(red: 1.0, green: 0.93, blue: 0.80), Color(red: 0.62, green: 0.53, blue: 0.44), Color(red: 0.13, green: 0.105, blue: 0.09)]
            : [Color(white: 0.56), Color(white: 0.22), Color(white: 0.03)]
        return ZStack {
            // halo: warm and breathing when on, a faint cool rim of light when off
            Circle()
                .fill(RadialGradient(colors: [active ? warm.opacity(0.30 + 0.22 * b) : Color.white.opacity(0.05), .clear],
                                     center: .center, startRadius: size * 0.38, endRadius: size * (0.78 + 0.08 * b)))
                .frame(width: 210, height: 210)
            ZStack {
            // body
            Circle()
                .fill(RadialGradient(colors: fill, center: UnitPoint(x: 0.36, y: 0.26), startRadius: 2, endRadius: size * 0.86))
                .shadow(color: .black.opacity(0.8), radius: 14, x: 0, y: 12)
                .shadow(color: active ? warm.opacity(0.35 + 0.25 * b) : .clear, radius: 18 + 6 * b)
            // smoke inside the resin
            Circle()
                .fill(AngularGradient(colors: [.white.opacity(0), .white.opacity(active ? 0.10 : 0.09), .white.opacity(0),
                                               .white.opacity(0.05), .white.opacity(0), .white.opacity(0.07), .white.opacity(0)],
                                      center: UnitPoint(x: 0.55, y: 0.6)))
                .blur(radius: 7)
                .clipShape(Circle())
            // soft light pooling at the bottom
            Circle()
                .fill(RadialGradient(colors: [Color.white.opacity(active ? 0.34 : 0.10), .clear],
                                     center: UnitPoint(x: 0.5, y: 1.02), startRadius: 0, endRadius: size * 0.5))
            // rim
            Circle()
                .strokeBorder(LinearGradient(colors: [.white.opacity(0.65), .white.opacity(0.04), .white.opacity(0.22)],
                                             startPoint: .top, endPoint: .bottom), lineWidth: 1)
            // gloss
            Ellipse()
                .fill(LinearGradient(colors: [.white.opacity(pressed ? 0.55 : 0.8), .white.opacity(0)], startPoint: .top, endPoint: .bottom))
                .frame(width: size * 0.46, height: size * 0.24)
                .offset(x: -size * 0.09, y: -size * 0.30)
            // pressed: the resin dims a touch
            Circle().fill(Color.black.opacity(pressed ? 0.14 : 0))
            Text(busy ? "…" : (active ? "On the go" : "Go"))
                .font(.system(size: active ? 15 : 20, weight: .semibold))
                .tracking(active ? 0 : 0.3)
                .foregroundColor(active ? Color(white: 0.08) : .white)
                .shadow(color: active ? .white.opacity(0.35) : .black.opacity(0.6), radius: 2, y: 1)
                .offset(y: size * 0.07)
            }
            .frame(width: size, height: size)
        }
    }
}

// MARK: - Battery threshold stepper (inline, compact)

struct MiniStepper: View {
    let value: Int
    let enabled: Bool
    let set: (Int) -> Void
    var body: some View {
        HStack(spacing: 0) {
            step("minus", value > 10) { set(max(10, value - 5)) }
            Text("\(value)%").font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundColor(ink).fixedSize().frame(minWidth: 25)
            step("plus", value < 30) { set(min(30, value + 5)) }
        }
        .padding(.horizontal, 1).frame(height: 20)
        .background(Capsule().fill(Color.white.opacity(0.07)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.1), lineWidth: 0.5))
        .opacity(enabled ? 1 : 0.4)
    }
    private func step(_ icon: String, _ ok: Bool, _ f: @escaping () -> Void) -> some View {
        Button(action: f) {
            Image(systemName: icon).font(.system(size: 7.5, weight: .bold)).foregroundColor(ok ? dim : faint.opacity(0.5))
                .frame(width: 12, height: 20).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!ok)
    }
}

// MARK: - Network picker (hotspot and places)

struct NetworkList: View {
    let networks: [String]
    let isSelected: (String) -> Bool
    var multi = false
    var hotspotFirst = true
    var tag: (String) -> String? = { _ in nil }
    var maxHeight: CGFloat = 200
    let pick: (String) -> Void
    @State private var query = ""

    /// Phone hotspots first (names like "Alex’s", "Martin’s iPhone", "Pixel 7"), then the rest in saved order.
    static func looksLikeHotspot(_ n: String) -> Bool {
        let l = n.lowercased()
        return ["iphone", "ipad", "hotspot", "android", "pixel", "galaxy", "huawei p", "xiaomi", "redmi", "oneplus"].contains { l.contains($0) }
            || l.hasSuffix("’s") || l.hasSuffix("'s")
    }
    var shown: [String] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let base = q.isEmpty ? networks : networks.filter { Places.norm($0.lowercased()).contains(Places.norm(q)) }
        guard hotspotFirst else { return base.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending } }
        let hot = base.filter(Self.looksLikeHotspot), rest = base.filter { !Self.looksLikeHotspot($0) }
        var out = hot + rest
        if !multi, let k = out.firstIndex(where: isSelected) { let sel = out.remove(at: k); out.insert(sel, at: 0) }
        return out
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundColor(dim)
                if Look.staticShots {
                    Text("Search networks").font(.system(size: 12.5)).foregroundColor(faint)
                    Spacer()
                } else {
                    TextField("Search networks", text: $query)
                        .textFieldStyle(.plain).font(.system(size: 12.5)).foregroundColor(ink)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            Rectangle().fill(hairline).frame(height: 0.5)
            if Look.staticShots {
                rows.frame(maxHeight: maxHeight, alignment: .top).clipped()
            } else {
                ScrollView { rows }.frame(maxHeight: maxHeight)
            }
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(cardFill))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(hairline, lineWidth: 0.5))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var rows: some View {
        LazyVStack(spacing: 0) {
            let list = shown
            ForEach(Array(list.enumerated()), id: \.offset) { i, n in
                let sel = isSelected(n)
                HStack(spacing: 9) {
                    if multi {
                        Image(systemName: sel ? "checkmark.circle.fill" : "circle").font(.system(size: 13))
                            .foregroundColor(sel ? ink : faint)
                    }
                    Text(n).font(.system(size: 12.5, weight: sel && !multi ? .semibold : .regular)).foregroundColor(ink).lineLimit(1)
                    if let t = tag(n) { Text(t).font(.system(size: 10.5)).foregroundColor(faint) }
                    Spacer()
                    if sel && !multi { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundColor(ink) }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(sel && !multi ? Color.white.opacity(0.06) : Color.clear)
                .contentShape(Rectangle())
                .onTapGesture { pick(n) }
                if i < list.count - 1 { Hair(inset: 12) }
            }
            if list.isEmpty {
                Text(networks.isEmpty ? "No saved Wi-Fi networks found" : "No match").font(.system(size: 12)).foregroundColor(dim).padding(12)
            }
        }
    }
}

// MARK: - Hotspot password row

struct PasswordRow: View {
    let ssid: String
    let wrong: Bool
    let save: (String) -> Void
    @State private var pw = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(wrong ? "Wrong password? Hotspot password for \(ssid)" : "Hotspot password for \(ssid)")
                .font(.system(size: 11, weight: .medium)).foregroundColor(wrong ? Color.orange : ink).lineLimit(2)
            HStack(spacing: 6) {
                Group {
                    if Look.staticShots { Text("••••••••").foregroundColor(dim).frame(maxWidth: .infinity, alignment: .leading) }
                    else { SecureField("Password", text: $pw).textFieldStyle(.plain).onSubmit { go() } }
                }
                .font(.system(size: 12)).padding(.horizontal, 8).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.07)))
                Button(action: go) {
                    Text("Save & join").font(.system(size: 11, weight: .semibold)).foregroundColor(.black)
                        .padding(.horizontal, 10).padding(.vertical, 5).background(Capsule().fill(Color.white))
                }.buttonStyle(.plain)
            }
            Text("Saved in your Mac’s Keychain. Find it on your iPhone under Personal Hotspot.")
                .font(.system(size: 10)).foregroundColor(faint).fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(cardFill))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(hairline, lineWidth: 0.5))
    }
    private func go() { let v = pw; guard !v.isEmpty else { return }; pw = ""; save(v) }
}

// MARK: - Panel

enum Page { case main, auto, pickHotspot, addPlaces }

struct PanelView: View {
    @ObservedObject var c: Controller
    @State var page: Page
    @State var chosen: String?
    @State private var setupPw = ""

    init(c: Controller, page: Page = .main, chosen: String? = nil) {
        self.c = c; _page = State(initialValue: page); _chosen = State(initialValue: chosen)
    }

    private var s: Settings { c.snap.s }
    private func go(_ p: Page) { withAnimation(.easeOut(duration: 0.18)) { page = p } }

    var body: some View {
        VStack(spacing: 0) {
            if !s.setupDone { setup }
            else {
                switch page {
                case .main: main.transition(.opacity)
                case .auto: auto.transition(.opacity.combined(with: .move(edge: .trailing)))
                case .pickHotspot: pickHotspot.transition(.opacity.combined(with: .move(edge: .trailing)))
                case .addPlaces: addPlaces.transition(.opacity.combined(with: .move(edge: .trailing)))
                }
            }
        }
        .frame(width: 312)
        .background(Color.black)
        .environment(\.colorScheme, .dark)
    }

    // MARK: first run
    private func checkLine(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: icon).font(.system(size: 9.5)).foregroundColor(dim).frame(width: 12).padding(.top, 1)
            Text(text).font(.system(size: 10.5)).foregroundColor(dim).fixedSize(horizontal: false, vertical: true)
        }
    }
    static func openWiFiSettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.Wi-Fi-Settings.extension") { NSWorkspace.shared.open(u) }
    }

    var setup: some View {
        VStack(spacing: 0) {
            Orb(active: false, busy: false).scaleEffect(0.5).frame(width: 110, height: 80)
            Text("Welcome to Tuck").font(.system(size: 17, weight: .semibold)).foregroundColor(ink)
            Text("1 · Which saved network is your phone’s hotspot?").font(.system(size: 12)).foregroundColor(dim)
                .padding(.top, 3).padding(.bottom, 10)
            NetworkList(networks: c.snap.networks, isSelected: { $0 == chosen }, maxHeight: 120) { chosen = $0 }
            Text("2 · Hotspot password (optional)").font(.system(size: 12)).foregroundColor(dim)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 10).padding(.bottom, 5)
            Group {
                if Look.staticShots { Text("••••••••").foregroundColor(dim).frame(maxWidth: .infinity, alignment: .leading) }
                else { SecureField("Password", text: $setupPw).textFieldStyle(.plain) }
            }
            .font(.system(size: 12)).padding(.horizontal, 8).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.07)))
            Text("On your iPhone: Settings → Personal Hotspot. Turn on Allow Others to Join and leave it on.")
                .font(.system(size: 10)).foregroundColor(faint).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
            VStack(alignment: .leading, spacing: 4) {
                checkLine("iphone", "On iPhone: Allow Others to Join → on")
                HStack(spacing: 6) {
                    checkLine("wifi", "On Mac: Wi-Fi settings → Ask to join hotspots → Automatic")
                    Button(action: { Self.openWiFiSettings() }) {
                        Text("Open").font(.system(size: 10, weight: .semibold)).foregroundColor(ink)
                            .padding(.horizontal, 7).padding(.vertical, 2).background(Capsule().fill(Color.white.opacity(0.12)))
                    }.buttonStyle(.plain)
                }
                checkLine("laptopcomputer", "Close the lid and go")
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 10)
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "key").font(.system(size: 10.5)).foregroundColor(dim).padding(.top, 1)
                Text("Finish setup asks for your Mac password once, so Tuck can switch lid-sleep on and off without asking again. Nothing else.")
                    .font(.system(size: 11)).foregroundColor(dim).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 4).padding(.top, 12).padding(.bottom, 14)
            Button(action: { c.finishSetup(chosen, password: setupPw); setupPw = "" }) {
                Text(c.snap.busy ? "…" : "Finish setup").font(.system(size: 13, weight: .semibold)).foregroundColor(.black)
                    .frame(maxWidth: .infinity).padding(.vertical, 9)
                    .background(Capsule().fill(Color.white))
                    .contentShape(Capsule())
            }.buttonStyle(.plain)
            Button(action: { c.skipSetup() }) {
                Text("Skip, ask for my password each time").font(.system(size: 11)).foregroundColor(dim)
                    .frame(maxWidth: .infinity).padding(.vertical, 8).contentShape(Rectangle())
            }.buttonStyle(.plain).padding(.top, 4)
        }
        .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 10)
    }

    // MARK: main
    var topBar: some View {
        HStack {
            Text("Tuck").font(.system(size: 13, weight: .semibold)).foregroundColor(ink)
            Spacer()
            Button(action: { NSApp.terminate(nil) }) {
                Image(systemName: "power").font(.system(size: 11, weight: .medium)).foregroundColor(dim)
                    .frame(width: 22, height: 22).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Quit Tuck")
        }
        .padding(.horizontal, 16).padding(.top, 10)
    }

    var autoSummary: String {
        var parts: [String] = []
        if s.autoPlugStop { parts.append("Charger") }
        let n = s.stopNetworks.count
        if n == 1 { parts.append(s.stopNetworks[0]) } else if n > 1 { parts.append("\(n) networks") }
        return parts.isEmpty ? "Off" : parts.joined(separator: " · ")
    }

    var main: some View {
        VStack(spacing: 0) {
            topBar
            Button(action: { c.toggleGo() }) { EmptyView() }
                .buttonStyle(OrbStyle(active: c.snap.active, busy: c.snap.busy))
                .padding(.top, -6)
            Flow(spacing: 5, center: true, maxItem: 130) {
                ForEach(c.snap.chips, id: \.self) { Pill(chip: $0) }
            }
            .padding(.horizontal, 16)
            if let n = c.snap.notice {
                Text(n).font(.system(size: 11)).foregroundColor(dim).multilineTextAlignment(.center)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 24).padding(.top, 7)
            }
            if let ssid = c.snap.passwordPrompt {
                PasswordRow(ssid: ssid, wrong: c.snap.passwordWrong) { c.savePassword($0) }
                    .padding(.horizontal, 16).padding(.top, 8)
            }

            VStack(spacing: 12) {
                VStack(spacing: 0) {
                    SectionHeader(text: "When I go")
                    Card {
                        SettingRow(icon: "personalhotspot", title: "Join hotspot", sub: {
                            if s.joinHotspot {
                                Button(action: { go(.pickHotspot) }) {
                                    HStack(spacing: 3) {
                                        Text(s.hotspot ?? "Choose your hotspot").lineLimit(1)
                                        Image(systemName: "chevron.right").font(.system(size: 7.5, weight: .bold))
                                    }
                                    .font(.system(size: 11)).foregroundColor(dim).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                if s.hotspot != nil {
                                    Button(action: { c.changePassword() }) {
                                        Text("Change hotspot password").font(.system(size: 11)).foregroundColor(faint)
                                            .contentShape(Rectangle())
                                    }.buttonStyle(.plain)
                                }
                            }
                        }, trailing: { Switch(on: c.bind(\.joinHotspot)) })
                        Hair()
                        SettingRow(icon: "laptopcomputer", title: "Screen turns off when you close the lid") { EmptyView() }
                    }
                }
                VStack(spacing: 0) {
                    SectionHeader(text: "Safety")
                    Card {
                        SettingRow(icon: "thermometer", title: "Dangerous heat → sleep") { Switch(on: c.bind(\.heatGuard)) }
                        Hair()
                        HStack(spacing: 5) {
                            Icon(name: "battery.25").fixedSize().padding(.trailing, 5)
                            Text("Battery below").font(.system(size: 13)).foregroundColor(ink).lineLimit(1).fixedSize()
                            MiniStepper(value: s.threshold, enabled: s.batteryGuard) { c.setThreshold($0) }.fixedSize()
                            Text("→ sleep").font(.system(size: 13)).foregroundColor(ink).lineLimit(1).fixedSize()
                            Spacer(minLength: 0)
                            Switch(on: c.bind(\.batteryGuard))
                        }
                        .padding(.horizontal, 12).padding(.vertical, 9).frame(minHeight: 38)
                    }
                }
                VStack(spacing: 0) {
                    SectionHeader(text: "Stop automatically")
                    Card {
                        Button(action: { go(.auto) }) {
                            SettingRow(icon: "stop.circle", title: autoSummary, sub: {
                                if s.stopNetworks.isEmpty && s.placesNudge {
                                    Text("Add the networks where Tuck should stop").font(.system(size: 11)).foregroundColor(dim)
                                }
                            }, trailing: {
                                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundColor(faint)
                            })
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 12).padding(.top, 14).padding(.bottom, 12)
        }
    }

    // MARK: sub-pages
    func header(_ title: String, back: Page = .main, trailing: AnyView? = nil) -> some View {
        HStack(spacing: 6) {
            Button(action: { go(back) }) {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                    Text(title).font(.system(size: 13, weight: .semibold))
                }
                .foregroundColor(ink).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Spacer()
            if let t = trailing { t }
        }
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 14)
    }

    var auto: some View {
        VStack(spacing: 0) {
            header("Stop automatically")
            VStack(spacing: 14) {
                Card {
                    SettingRow(icon: "powerplug", title: "Charger plugged in → stop") { Switch(on: c.bind(\.autoPlugStop)) }
                }
                VStack(spacing: 0) {
                    SectionHeader(text: "Stop when I connect to")
                    Card { places }
                }
                Card {
                    SettingRow(icon: "bell", title: "Unplugged → offer Go", sub: {
                        Text("Only when your hotspot is near").font(.system(size: 11)).foregroundColor(dim)
                    }, trailing: { Switch(on: c.bind(\.autoUnplugOffer)) })
                    Hair()
                    SettingRow(icon: "key", title: "Switch sleep without asking", sub: {
                        Text("Lets rules restore sleep silently. Nothing else.").font(.system(size: 11)).foregroundColor(dim)
                            .fixedSize(horizontal: false, vertical: true)
                    }, trailing: { Switch(on: c.silentBinding) })
                }
            }
            .padding(.horizontal, 12).padding(.bottom, 14)
        }
    }

    var places: some View {
        VStack(alignment: .leading, spacing: 0) {
            if s.stopNetworks.isEmpty {
                HStack(spacing: 10) {
                    Icon(name: "wifi")
                    Text("Add the networks where Tuck should stop").font(.system(size: 12)).foregroundColor(dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12).padding(.vertical, 11)
            } else {
                Flow(spacing: 6) {
                    ForEach(s.stopNetworks, id: \.self) { n in placeChip(n) }
                }
                .padding(12)
            }
            Hair(inset: 12)
            if let sug = c.snap.suggestion {
                Button(action: { c.addStop(sug) }) {
                    HStack(spacing: 10) {
                        Icon(name: "location")
                        Text("Add current network (\(sug))").font(.system(size: 12.5)).foregroundColor(ink).lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 12).padding(.vertical, 9).contentShape(Rectangle())
                }.buttonStyle(.plain)
                Hair()
            }
            Button(action: { go(.addPlaces) }) {
                HStack(spacing: 10) {
                    Icon(name: "plus")
                    Text("Add network").font(.system(size: 12.5)).foregroundColor(ink)
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundColor(faint)
                }
                .padding(.horizontal, 12).padding(.vertical, 9).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if c.snap.hotspotListed, let h = s.hotspot {
                note("exclamationmark.triangle", "\(h) is your hotspot, so it never stops Tuck.")
            }
            if !c.snap.wifiRules {
                note("location.slash", "Reading Wi-Fi names needs Location access: System Settings › Privacy & Security › Location Services.")
            }
        }
    }

    func note(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).font(.system(size: 10)).foregroundColor(dim).padding(.top, 1)
            Text(text).font(.system(size: 11)).foregroundColor(dim).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12).padding(.top, 2).padding(.bottom, 10)
    }

    func placeChip(_ n: String) -> some View {
        let hot = Places.contains([s.hotspot ?? "\u{0}"], n)
        return HStack(spacing: 5) {
            if hot { Image(systemName: "exclamationmark.triangle").font(.system(size: 8.5)).foregroundColor(dim) }
            Text(n).font(.system(size: 12)).foregroundColor(hot ? dim : ink).lineLimit(1)
            Button(action: { c.removeStop(n) }) {
                Image(systemName: "xmark").font(.system(size: 7.5, weight: .bold)).foregroundColor(dim)
                    .frame(width: 14, height: 14).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Remove")
        }
        .padding(.leading, 10).padding(.trailing, 5).padding(.vertical, 4)
        .background(Capsule().fill(Color.white.opacity(0.07)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
    }

    var pickHotspot: some View {
        VStack(spacing: 0) {
            header("Your hotspot")
            NetworkList(networks: c.snap.networks, isSelected: { $0 == s.hotspot }, maxHeight: 360) {
                c.setHotspot($0); go(.main)
            }
            .padding(.horizontal, 12).padding(.bottom, 14)
        }
    }

    var addPlaces: some View {
        VStack(spacing: 0) {
            header("Add networks", back: .auto, trailing: AnyView(
                Button(action: { go(.auto) }) {
                    Text("Done").font(.system(size: 12, weight: .semibold)).foregroundColor(.black)
                        .padding(.horizontal, 12).padding(.vertical, 4).background(Capsule().fill(Color.white))
                }.buttonStyle(.plain)))
            Text("Tap to add or remove. Tuck stops when you join one.")
                .font(.system(size: 11)).foregroundColor(dim).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18).padding(.bottom, 10).padding(.top, -6)
            NetworkList(networks: c.snap.networks, isSelected: { Places.contains(s.stopNetworks, $0) }, multi: true,
                        hotspotFirst: false, tag: { Places.contains([s.hotspot ?? "\u{0}"], $0) ? "hotspot" : nil },
                        maxHeight: 340) { c.toggleStop($0) }
                .padding(.horizontal, 12).padding(.bottom, 14)
        }
    }
}
