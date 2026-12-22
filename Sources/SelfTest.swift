import Foundation

final class MemStore: Store {
    var d: [String: Any] = [:]
    func get(_ key: String) -> Any? { d[key] }
    func set(_ key: String, _ value: Any?) { d[key] = value }
}

/// A pretend Mac. Records every side effect; touches nothing real.
final class FakeSystem: SystemAPI {
    var log: [String] = []
    var device: String? = "en0"
    var nets = ["Home Wifi", "Alex’s iPhone", "Office", "Campus", "Studio", "Studio Guest", "Cafe Guest (802.1x)"]
    var joinResult = JoinResult.joined
    var requiredPassword: String?       // when set, join succeeds only with this password
    var lastPassword: String?
    var adminResult: Result<Void, SysError> = .success(())
    var sleepDisabled = false
    var therm = Thermal.cool
    var batt = Battery(percent: 64, onAC: false)
    var sudoers = false
    var installResult: Result<Void, SysError> = .success(())
    var wifiReadable = true
    var ssid: String? = nil
    var inRange: Bool? = true
    var user = "tester"

    func wifiDevice() -> String? { device }
    func savedNetworks(device: String) -> [String] { nets }
    var lid = false
    func lidClosed() -> Bool { lid }
    func join(device: String, ssid: String, password: String?) -> JoinResult {
        log.append("join \(device) \(ssid)" + (password == nil ? "" : " +pw"))
        lastPassword = password
        if let r = requiredPassword { return password == r ? .joined : .needsPassword }
        return joinResult
    }
    func setDisableSleep(_ on: Bool) -> Result<Void, SysError> {
        log.append("admin disablesleep \(on ? 1 : 0)")
        if case .success = adminResult { sleepDisabled = on }
        return adminResult
    }
    func isSleepDisabled() -> Bool { sleepDisabled }
    func displaySleepNow() { log.append("displaysleepnow") }
    func sleepNow() { log.append("sleepnow") }
    func thermal() -> Thermal { therm }
    func battery() -> Battery { batt }
    func currentUser() -> String { user }
    func sudoersInstalled() -> Bool { sudoers }
    func installSudoers(user: String) -> Result<Void, SysError> {
        log.append("install sudoers \(user)")
        if case .success = installResult { sudoers = true }
        return installResult
    }
    func removeSudoers() -> Result<Void, SysError> { log.append("remove sudoers"); sudoers = false; return .success(()) }
    func setDisableSleepSilently(_ on: Bool) -> Bool {
        guard sudoers else { return false }
        log.append("sudo disablesleep \(on ? 1 : 0)"); sleepDisabled = on; return true
    }
    func notify(title: String, body: String, action: NotifyAction) { log.append("notify \(action.rawValue) \(title) | \(body)") }
    func canReadWiFi() -> Bool { wifiReadable }
    func currentSSID() -> String? { ssid }
    func hotspotInRange(_ ssid: String) -> Bool? { inRange }
}

enum SelfTest {
    static var failures = 0
    static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        print((ok ? "PASS " : "FAIL ") + name + (ok || detail.isEmpty ? "" : "  -> " + detail))
        if !ok { failures += 1 }
    }

    /// An engine on a fresh fake Mac with a chosen hotspot and sensible sensors.
    static func make(_ tweak: (FakeSystem, Engine) -> Void = { _, _ in }) -> (FakeSystem, Engine) {
        let sys = FakeSystem(), e = Engine(sys: sys, store: MemStore())
        e.s.hotspot = "Alex’s iPhone"; e.s.setupDone = true
        tweak(sys, e)
        e.loadNetworks(); e.refresh()
        return (sys, e)
    }

    static func run() -> Bool {
        // --- parsing
        let nsOut = "Preferred networks on en0:\n\tHome Wifi\n\tAlex’s iPhone\n\tOffice\n\tHome Wifi\n"
        check("parse networks (curly apostrophe, de-dup)", Parse.networks(nsOut) == ["Home Wifi", "Alex’s iPhone", "Office"], "\(Parse.networks(nsOut))")
        check("parse networks (empty)", Parse.networks("Preferred networks on en0:\n").isEmpty)
        let hw = "Hardware Port: Ethernet\nDevice: en5\nEthernet Address: aa\n\nHardware Port: Wi-Fi\nDevice: en0\nEthernet Address: bb\n"
        check("parse wifi device", Parse.wifiDevice(hw) == "en0")
        let batt = "Now drawing from 'Battery Power'\n -InternalBattery-0 (id=1)\t64%; discharging; 3:20 remaining present: true\n"
        check("parse battery", Parse.battery(batt) == Battery(percent: 64, onAC: false))
        check("parse battery AC", Parse.battery("Now drawing from 'AC Power'\n -InternalBattery-0\t99%; charging;").onAC)
        check("parse pmset therm", Parse.thermalFromPmset("CPU_Scheduler_Limit = 100\nCPU_Speed_Limit = 50\n") == .serious)
        check("parse pmset therm (clean)", Parse.thermalFromPmset("Note: No thermal warning level has been recorded\n") == .cool)
        check("parse SleepDisabled", Parse.sleepDisabled(" SleepDisabled\t\t1\n displaysleep 10\n") && !Parse.sleepDisabled(" SleepDisabled\t\t0\n"))

        // --- Go -> right commands in order
        do {
            let (sys, e) = make()
            e.go()
            check("Go: join, then disablesleep 1; screen left on (lid turns it off)",
                  sys.log == ["join en0 Alex’s iPhone", "admin disablesleep 1"] && e.active, "\(sys.log)")
            check("Go: status line", e.statusLine == "Lid can close · 64% · cool", e.statusLine)
            e.stop()
            check("Stop: restores sleep", sys.log.last == "admin disablesleep 0" && !e.active && !sys.sleepDisabled, "\(sys.log)")
        }
        do {
            let (sys, e) = make { _, e in e.s.screenOff = false; e.s.joinHotspot = false }
            e.go()
            check("Go: toggles off -> only disablesleep", sys.log == ["admin disablesleep 1"], "\(sys.log)")
        }
        do {
            let (sys, e) = make { s, _ in s.joinResult = .notFound }
            e.go()
            check("Go: join fails -> hint shown, still goes", e.notice == Engine.hotspotHint && e.active, e.notice ?? "nil")
            check("Go: .notFound -> retry started, no password row", e.retriesStarted == 1 && e.passwordPrompt == nil)
            _ = sys
        }
        do {
            let (sys, e) = make { s, _ in s.requiredPassword = "secret" }
            e.go()
            check("Go: .needsPassword -> password row, no retry, still goes",
                  e.passwordPrompt == "Alex’s iPhone" && !e.passwordWrong && e.retriesStarted == 0 && e.active && e.notice != Engine.hotspotHint, "\(e.passwordPrompt ?? "nil")")
            e.submitPassword("bad")
            check("Save wrong password -> row stays with 'Wrong password?'", e.passwordPrompt != nil && e.passwordWrong && e.vault.password(for: "Alex’s iPhone") == "bad")
            e.submitPassword("secret")
            check("Save -> join called with the password, row hidden",
                  sys.lastPassword == "secret" && sys.log.last == "join en0 Alex’s iPhone +pw" && e.passwordPrompt == nil && !e.passwordWrong, "\(sys.log)")
            check("Save -> password is in the vault", e.vault.password(for: "Alex’s iPhone") == "secret")
            e.stop(); sys.log = []; sys.lastPassword = nil
            e.go()
            check("Later Go uses the stored password, no row",
                  sys.lastPassword == "secret" && e.passwordPrompt == nil && sys.log.first == "join en0 Alex’s iPhone +pw", "\(sys.log)")
            e.requestPasswordChange()
            check("Change hotspot password -> row shown without wrong flag", e.passwordPrompt == "Alex’s iPhone" && !e.passwordWrong)
        }
        do {
            let (sys, e) = make { s, _ in s.requiredPassword = "secret" }
            _ = e.vault.setPassword("old", for: "Alex’s iPhone")
            e.go()
            check("Stored password rejected -> row with wrong flag, no retry", e.passwordPrompt != nil && e.passwordWrong && e.retriesStarted == 0)
            _ = sys
        }
        do {
            let (sys, e) = make { s, _ in s.joinResult = .notFound }
            e.go(); sys.joinResult = .joined; e.submitPassword("x")
            check("Save without a prompt open is harmless and joins when active", sys.log.last == "join en0 Alex’s iPhone +pw" && e.notice == nil, "\(sys.log) \(e.notice ?? "nil")")
        }
        do {
            let (sys, e) = make { s, _ in s.adminResult = .failure(SysError(message: "User canceled. (-128)", cancelled: true)) }
            e.go()
            check("Go: password cancelled -> not active, screen stays on", !e.active && !sys.log.contains("displaysleepnow"), "\(sys.log)")
        }
        do {
            let (sys, e) = make { _, e in e.s.hotspot = nil }
            e.go()
            check("Go: no hotspot chosen -> asks, runs nothing", sys.log.isEmpty && !e.active && e.notice == "Pick your hotspot first")
        }

        // --- lid closed -> screen off (Apple silicon keeps it lit with lid-sleep off)
        do {
            let (sys, e) = make(); sys.lid = true; e.lidCheck()
            check("Lid: closed while not On the go -> nothing", sys.log.isEmpty, "\(sys.log)")
            e.go(); sys.log = []; sys.lid = false; e.lidCheck()
            check("Lid: open while On the go -> screen stays on", sys.log.isEmpty, "\(sys.log)")
            sys.lid = true; e.lidCheck()
            check("Lid: closed while On the go -> screen off", sys.log == ["displaysleepnow"], "\(sys.log)")
        }
        // --- guards
        do {
            let (sys, e) = make(); e.go(); sys.log = []
            sys.therm = .serious; e.tick(); e.tick(); e.tick()
            check("Heat guard: .serious / light throttling never triggers", e.active && sys.log.isEmpty, "\(sys.log) \(e.active)")
            sys.therm = .critical; e.tick()
            check("Heat guard: one critical reading is not enough", e.active && sys.log.isEmpty)
            sys.therm = .warm; e.tick(); sys.therm = .critical; e.tick()
            check("Heat guard: streak resets when it cools", e.active && sys.log.isEmpty)
            e.tick()
            check("Heat guard: 2 consecutive critical -> ends commute mode and sleeps", !e.active && sys.log == ["sleepnow"] && e.pendingRestore, "\(sys.log)")
            e.didWake()
            check("Heat guard: restores on wake", sys.log.last == "admin disablesleep 0" && !e.pendingRestore, "\(sys.log)")
        }
        check("pmset CPU_Speed_Limit 39 is critical, 40 is not", Parse.thermalFromPmset("CPU_Speed_Limit = 39") == .critical && Parse.thermalFromPmset("CPU_Speed_Limit = 40") == .serious)
        do {
            let (sys, e) = make { s, e in s.sudoers = true; e.s.silent = true }; e.go(); sys.log = []
            sys.therm = .critical; e.tick(); e.tick()
            check("Heat guard (opted in): restores silently, then sleeps", sys.log == ["sudo disablesleep 0", "sleepnow"], "\(sys.log)")
        }
        do {
            let (sys, e) = make { s, e in e.s.heatGuard = false }; e.go(); sys.log = []
            sys.therm = .critical; e.tick(); e.tick(); e.tick()
            check("Heat guard off: nothing happens", e.active && sys.log.isEmpty)
        }
        do {
            let (sys, e) = make(); e.go(); sys.log = []
            sys.batt = Battery(percent: 14, onAC: false); e.tick()
            check("Battery guard: 14% < 15% triggers", !e.active && sys.log == ["sleepnow"], "\(sys.log)")
        }
        do {
            let (sys, e) = make(); e.go(); sys.log = []
            sys.batt = Battery(percent: 15, onAC: false); e.tick()
            check("Battery guard: exactly 15% does not trigger", e.active)
            sys.batt = Battery(percent: 5, onAC: true); e.tick()
            check("Battery guard: charging does not trigger", e.active)
            e.s.threshold = 30; sys.batt = Battery(percent: 25, onAC: false); e.tick()
            check("Battery guard: adjustable threshold (30%)", !e.active)
        }
        do {
            let (sys, e) = make(); sys.therm = .critical; e.tick(); e.tick(); e.tick()
            check("Guards ignore an inactive Tuck", sys.log.isEmpty)
        }

        // --- launch / stale
        do {
            let (_, e) = make { s, _ in s.sleepDisabled = true }
            check("Stale disablesleep detected (mode was not active)", e.launchCheck() == .stale)
        }
        do {
            let (_, e) = make { s, e in s.sleepDisabled = true; e.s.active = true }
            check("Kept-on state resumes after relaunch", e.launchCheck() == .resumed && e.active)
        }
        do {
            let (_, e) = make()
            check("Clean launch", e.launchCheck() == .clean)
            e.s.active = true; e.s.silent = true
            _ = e.launchCheck()
            check("Launch drops a silent opt-in whose sudoers file is gone", !e.s.silent && !e.s.active)
        }

        // --- sudoers content (string only; nothing is installed)
        do {
            let c = Sudoers.content(user: "tester") ?? ""
            let expected = "tester ALL = (root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1\n"
            check("Sudoers: exact content", c == expected, c)
            let cmds = c.components(separatedBy: "NOPASSWD: ").last!.trimmingCharacters(in: .newlines).components(separatedBy: ", ")
            check("Sudoers: only the two pmset commands, one line",
                  Set(cmds) == ["/usr/bin/pmset -a disablesleep 0", "/usr/bin/pmset -a disablesleep 1"]
                  && c.components(separatedBy: "\n").filter { !$0.isEmpty }.count == 1
                  && !c.contains("*") && !c.contains("ALL=(ALL)") && !c.contains("(ALL)"), c)
            check("Sudoers: rejects hostile user names",
                  Sudoers.content(user: "") == nil && Sudoers.content(user: "a b") == nil
                  && Sudoers.content(user: "x\nALL ALL=(ALL) NOPASSWD: ALL") == nil && Sudoers.content(user: "%admin") == nil)
            check("Sudoers: isSafe accepts canonical, rejects edits",
                  Sudoers.isSafe(expected, user: "tester") && !Sudoers.isSafe(expected + "tester ALL=(ALL) ALL\n", user: "tester")
                  && !Sudoers.isSafe(expected, user: "other"))
            check("Sudoers: path", Sudoers.path == "/etc/sudoers.d/tuck")
        }

        // --- first-run setup + opt-in
        do {
            let sys = FakeSystem(), e = Engine(sys: sys, store: MemStore())
            e.loadNetworks()
            e.finishSetup(hotspot: "Alex’s iPhone")
            check("Setup: one admin install, hotspot saved, opted in",
                  sys.log == ["install sudoers tester"] && e.s.silent && e.s.setupDone && e.s.hotspot == "Alex’s iPhone", "\(sys.log)")
            sys.log = []; e.go(); e.stop()
            check("After setup: Go/Stop never show the password dialog",
                  sys.log == ["join en0 Alex’s iPhone", "sudo disablesleep 1", "sudo disablesleep 0"], "\(sys.log)")
            check("Defaults: plug-in ON, no stop networks, unplug offer OFF, screen/heat/battery ON 15",
                  e.s.autoPlugStop && e.s.stopNetworks.isEmpty && !e.s.placesNudge && !e.s.autoUnplugOffer && e.s.screenOff && e.s.heatGuard && e.s.batteryGuard && e.s.threshold == 15)
            _ = e.setSilent(false)
            check("Opt-out removes the rule", sys.log.last == "remove sudoers" && !e.s.silent)
        }
        do {
            let sys = FakeSystem(), e = Engine(sys: sys, store: MemStore()); e.loadNetworks()
            e.finishSetup(hotspot: "Alex’s iPhone", password: "pw1")
            check("Setup: optional hotspot password goes to the vault", e.vault.password(for: "Alex’s iPhone") == "pw1")
            let e2 = Engine(sys: FakeSystem(), store: MemStore()); e2.finishSetup(hotspot: "X", password: "")
            check("Setup: password can be skipped", e2.vault.password(for: "X") == nil && e2.s.setupDone)
        }
        do {
            let sys = FakeSystem(); sys.installResult = .failure(SysError(message: "", cancelled: true))
            let e = Engine(sys: sys, store: MemStore()); e.loadNetworks()
            e.finishSetup(hotspot: "Office")
            e.go()
            check("Setup cancelled: falls back to the dialog, still works", !e.s.silent && e.s.setupDone && sys.log.contains("admin disablesleep 1") && e.active, "\(sys.log)")
        }

        // --- automatic rules
        do {
            let (sys, e) = make { s, e in s.sudoers = true; e.s.silent = true }
            e.go(); sys.log = []
            sys.batt = Battery(percent: 64, onAC: true); e.powerChanged()
            check("Plug-in event -> stop (silent restore)", !e.active && sys.log == ["sudo disablesleep 0"] && !sys.sleepDisabled, "\(sys.log)")
        }
        do {
            let (sys, e) = make()
            e.go(); sys.log = []
            sys.batt = Battery(percent: 64, onAC: true); e.powerChanged()
            check("Plug-in, no opt-in -> screen off + notification, no password dialog",
                  sys.log == ["displaysleepnow", "notify restore Tuck | Plugged in — tap to restore normal sleep"] && e.active, "\(sys.log)")
        }
        do {
            let (sys, e) = make { _, e in e.s.autoPlugStop = false }
            e.go(); sys.log = []
            sys.batt = Battery(percent: 64, onAC: true); e.powerChanged()
            check("Plug-in rule off -> nothing", e.active && sys.log.isEmpty)
        }
        // --- places: "Stop when I connect to"
        do {
            let (sys, e) = make { s, e in s.sudoers = true; e.s.silent = true; e.s.stopNetworks = ["Campus", "Studio"] }
            e.go(); sys.log = []
            e.wifiChanged(ssid: "Office")
            check("Places: unlisted network does not stop", e.active && sys.log.isEmpty, "\(sys.log)")
            e.wifiChanged(ssid: "Studio Guest"); e.wifiChanged(ssid: "studio")
            check("Places: matching is exact (no prefix, no case folding)", e.active && sys.log.isEmpty, "\(sys.log)")
            e.wifiChanged(ssid: "Studio")
            check("Places: listed network stops On the go", !e.active && sys.log == ["sudo disablesleep 0"], "\(sys.log)")
        }
        do {
            let (sys, e) = make { s, e in s.sudoers = true; e.s.silent = true; e.s.stopNetworks = ["Alex’s iPhone", "Campus"] }
            check("Places: hotspot on the list is flagged for a UI warning", e.hotspotListed)
            e.go(); sys.log = []
            e.wifiChanged(ssid: "Alex’s iPhone"); e.wifiChanged(ssid: "Alex's iPhone")
            check("Places: the hotspot never stops, even if listed", e.active && sys.log.isEmpty, "\(sys.log)")
        }
        do {
            let (sys, e) = make { s, e in s.sudoers = true; e.s.silent = true; e.s.stopNetworks = ["Martin's Home"] }
            e.go(); sys.log = []
            e.wifiChanged(ssid: "Martin’s Home")
            check("Places: curly and straight apostrophes match", !e.active && sys.log == ["sudo disablesleep 0"], "\(sys.log)")
            check("Places: norm", Places.norm("Alex’s ‘x’") == "Alex's 'x'" && Places.same("Alex’s", "Alex's") && !Places.same("JPs", "Alex's"))
            e.addStopNetwork("Martin’s Home")
            check("Places: adding the same name with the other apostrophe is a no-op", e.s.stopNetworks == ["Martin's Home"], "\(e.s.stopNetworks)")
            e.removeStopNetwork("Martin’s Home")
            check("Places: remove matches either apostrophe", e.s.stopNetworks.isEmpty)
        }
        do {
            let (sys, e) = make { s, e in s.sudoers = true; e.s.silent = true }
            e.go(); sys.log = []
            e.wifiChanged(ssid: "Home Wifi")
            check("Places: empty list does nothing (no more 'any saved network')", e.active && sys.log.isEmpty, "\(sys.log)")
        }
        do {
            let st = MemStore(); st.d["autoHome"] = true
            let set = Settings(st)
            check("Migration: old home-Wi-Fi ON -> empty list + nudge", set.stopNetworks.isEmpty && set.placesNudge)
            set.save(st)
            check("Migration: old key dropped after save", st.d["autoHome"] == nil && Settings(st).placesNudge)
            let st2 = MemStore(); st2.d["autoHome"] = false
            check("Migration: old home-Wi-Fi OFF -> empty list, no nudge", Settings(st2).stopNetworks.isEmpty && !Settings(st2).placesNudge)
            let e = Engine(sys: FakeSystem(), store: st)
            e.addStopNetwork("Campus"); e.addStopNetwork("Studio")
            let back = Settings(st)
            check("Places: list persists; adding clears the nudge", back.stopNetworks == ["Campus", "Studio"] && !back.placesNudge, "\(back.stopNetworks)")
        }
        do {
            let (_, e) = make { s, e in s.ssid = "Campus"; e.s.stopNetworks = ["Studio"] }
            check("Places: suggests the current network", e.suggestedPlace == "Campus", e.suggestedPlace ?? "nil")
            e.addStopNetwork("Campus")
            check("Places: no suggestion once listed", e.suggestedPlace == nil)
            let (_, e2) = make { s, _ in s.ssid = "Alex's iPhone" }
            check("Places: never suggests the hotspot", e2.suggestedPlace == nil)
        }
        do {
            let (sys, e) = make { s, _ in s.wifiReadable = false }
            e.go(); sys.log = []
            e.s.stopNetworks = ["Home Wifi"]
            e.wifiChanged(ssid: "Home Wifi")
            check("Places rule inert when SSID is unreadable", e.active && sys.log.isEmpty && !e.wifiRulesAvailable)
        }
        do {
            let (sys, e) = make { _, e in e.s.autoUnplugOffer = true }
            sys.batt = Battery(percent: 80, onAC: true); e.refresh(); e.powerChanged()
            sys.log = []
            sys.batt = Battery(percent: 80, onAC: false); e.powerChanged()
            check("Unplug + hotspot in range -> notification only, never auto-starts",
                  sys.log == ["notify go Start On the go? | Alex’s iPhone is in range. Tap to start."] && !e.active, "\(sys.log)")
            sys.batt = Battery(percent: 80, onAC: true); e.powerChanged(); sys.log = []
            sys.inRange = false; sys.batt = Battery(percent: 80, onAC: false); e.powerChanged()
            check("Unplug, hotspot not in range -> silent", sys.log.isEmpty)
        }

        print(failures == 0 ? "SELFTEST OK" : "SELFTEST FAILED (\(failures))")
        return failures == 0
    }
}
