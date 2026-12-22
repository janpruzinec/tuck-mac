import Foundation

/// Wi-Fi names compared exactly, except that curly and straight apostrophes count as the same
/// ("Alex’s iPhone" == "Alex's iPhone"). macOS uses the curly one; people often type the straight one.
enum Places {
    static func norm(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{2019}", with: "'")
         .replacingOccurrences(of: "\u{2018}", with: "'")
         .replacingOccurrences(of: "\u{02BC}", with: "'")
    }
    static func same(_ a: String, _ b: String) -> Bool { norm(a) == norm(b) }
    static func contains(_ list: [String], _ n: String) -> Bool { list.contains { same($0, n) } }
}

struct Chip: Hashable { var icon: String; var text: String }

struct Settings: Equatable {
    var joinHotspot = true
    var hotspot: String? = nil
    var screenOff = true
    var heatGuard = true
    var batteryGuard = true
    var threshold = 15
    var active = false
    // automatic rules
    var autoPlugStop = true
    var stopNetworks: [String] = []   // "Stop when I connect to": empty = rule does nothing
    var placesNudge = false           // migrated from the old home-Wi-Fi switch: nudge to add networks
    var autoUnplugOffer = false
    var silent = false          // the one-time "switch sleep without asking" opt-in
    var setupDone = false

    init(_ s: Store) {
        joinHotspot = (s.get("join") as? Bool) ?? true
        hotspot = s.get("hotspot") as? String
        screenOff = (s.get("screenOff") as? Bool) ?? true
        heatGuard = (s.get("heat") as? Bool) ?? true
        batteryGuard = (s.get("battery") as? Bool) ?? true
        threshold = min(30, max(10, (s.get("threshold") as? Int) ?? 15))
        active = (s.get("active") as? Bool) ?? false
        autoPlugStop = (s.get("autoPlug") as? Bool) ?? true
        if let list = s.get("stopNets") as? [String] {
            stopNetworks = list
            placesNudge = (s.get("placesNudge") as? Bool) ?? false
        } else {
            // Old builds had one vague switch ("any saved network except the hotspot").
            // If it was on, start with an empty list and gently ask for the real places.
            stopNetworks = []
            placesNudge = (s.get("autoHome") as? Bool) == true
        }
        autoUnplugOffer = (s.get("autoUnplug") as? Bool) ?? false
        silent = (s.get("silent") as? Bool) ?? false
        setupDone = (s.get("setupDone") as? Bool) ?? false
    }

    func save(_ s: Store) {
        s.set("join", joinHotspot); s.set("hotspot", hotspot); s.set("screenOff", screenOff)
        s.set("heat", heatGuard); s.set("battery", batteryGuard); s.set("threshold", threshold)
        s.set("active", active); s.set("autoPlug", autoPlugStop)
        s.set("stopNets", stopNetworks); s.set("placesNudge", placesNudge); s.set("autoHome", nil)
        s.set("autoUnplug", autoUnplugOffer); s.set("silent", silent); s.set("setupDone", setupDone)
    }
}

enum LaunchResult { case clean, stale, resumed }

/// All the logic. Not thread-safe by itself: callers use one serial queue.
final class Engine {
    let sys: SystemAPI
    let store: Store
    let vault: Vault
    var s: Settings
    var device: String?
    var networks: [String] = []
    var active = false
    var pendingRestore = false      // a guard slept the Mac; undo disablesleep on wake
    var notice: String?
    var thermal: Thermal = .cool
    var battery = Battery(percent: nil, onAC: false)
    var wifiRulesAvailable = false
    var currentSSID: String?
    var onChange: (() -> Void)?
    private var lastOnAC: Bool?
    private var hotStreak = 0       // consecutive checks at a dangerous temperature

    /// Set while the panel should ask for the hotspot password (the SSID it is for).
    var passwordPrompt: String?
    var passwordWrong = false
    var retriesStarted = 0          // for tests

    init(sys: SystemAPI, store: Store, vault: Vault = MemVault()) {
        self.sys = sys; self.store = store; self.vault = vault
        self.s = Settings(store)
    }

    func save() { s.save(store); onChange?() }

    // MARK: sensing
    func loadNetworks() {
        device = device ?? sys.wifiDevice()
        if let d = device { networks = sys.savedNetworks(device: d) }
        wifiRulesAvailable = sys.canReadWiFi()
        currentSSID = wifiRulesAvailable ? sys.currentSSID() : nil
        onChange?()
    }

    func readSensors() {
        thermal = sys.thermal()
        battery = sys.battery()
        if lastOnAC == nil { lastOnAC = battery.onAC }
    }

    func refresh() { readSensors(); onChange?() }

    var statusLine: String {
        if let n = notice { return n }
        var parts = [active ? "Lid can close" : "Normal sleep"]
        if let p = battery.percent { parts.append("\(p)%") }
        parts.append(thermal.word)
        return parts.joined(separator: " · ")
    }

    /// The pills under the orb.
    var chips: [Chip] {
        var out = [active ? Chip(icon: "laptopcomputer", text: "Lid can close") : Chip(icon: "moon.zzz", text: "Normal sleep")]
        if let p = battery.percent {
            let icon = battery.onAC ? "battery.100.bolt" : p >= 75 ? "battery.100" : p >= 50 ? "battery.75" : p >= 25 ? "battery.50" : "battery.25"
            out.append(Chip(icon: icon, text: "\(p)%"))
        }
        let w = thermal.word
        out.append(Chip(icon: "thermometer", text: w.prefix(1).uppercased() + w.dropFirst()))
        if let ssid = currentSSID { out.append(Chip(icon: "wifi", text: ssid)) }
        return out
    }

    // MARK: places ("Stop when I connect to")
    func addStopNetwork(_ n: String) {
        guard !n.isEmpty, !Places.contains(s.stopNetworks, n) else { return }
        s.stopNetworks.append(n); s.placesNudge = false; save()
    }
    func removeStopNetwork(_ n: String) { s.stopNetworks.removeAll { Places.same($0, n) }; save() }
    func isHotspot(_ n: String) -> Bool { s.hotspot.map { Places.same($0, n) } ?? false }
    /// The hotspot is on the list: harmless (it never stops Tuck) but worth a warning.
    var hotspotListed: Bool { s.stopNetworks.contains(where: isHotspot) }
    /// "Add current network (X)": the network the Mac is on now, if readable and not yet listed.
    var suggestedPlace: String? {
        guard let c = currentSSID, !c.isEmpty, !Places.contains(s.stopNetworks, c), !isHotspot(c) else { return nil }
        return c
    }

    // MARK: first-run setup
    /// One screen: the hotspot plus one admin dialog that installs the narrow sudoers rule.
    func finishSetup(hotspot: String?, password: String? = nil) {
        s.hotspot = hotspot
        if let h = hotspot, let pw = password, !pw.isEmpty { vault.setPassword(pw, for: h) }
        if hotspot == nil { s.joinHotspot = false }
        _ = setSilent(true)
        s.setupDone = true
        save()
    }

    func skipSetup() { s.setupDone = true; save() }

    @discardableResult
    func setSilent(_ on: Bool) -> Bool {
        let user = sys.currentUser()
        if on {
            guard Sudoers.content(user: user) != nil else { notice = "Can’t set this up for your user name"; onChange?(); return false }
            switch sys.installSudoers(user: user) {
            case .success: s.silent = true; notice = nil; save(); return true
            case .failure(let e):
                s.silent = false
                notice = e.cancelled ? "Okay · Tuck will ask for your password instead" : "Couldn’t set it up · Tuck will ask instead"
                save(); return false
            }
        } else {
            switch sys.removeSudoers() {
            case .success: s.silent = false; notice = nil; save(); return true
            case .failure: notice = "Couldn’t switch it off"; onChange?(); return false
            }
        }
    }

    /// Prefers the no-password path when the user opted in; falls back to the admin dialog.
    private func switchSleep(_ on: Bool) -> Result<Void, SysError> {
        if s.silent, sys.setDisableSleepSilently(on) { return .success(()) }
        return sys.setDisableSleep(on)
    }

    // MARK: Go
    func go() {
        guard !active else { return }
        notice = nil
        var joinWarning: String?
        if s.joinHotspot {
            guard let ssid = s.hotspot else { notice = "Pick your hotspot first"; onChange?(); return }
            device = device ?? sys.wifiDevice()
            if let d = device {
                switch sys.join(device: d, ssid: ssid, password: vault.password(for: ssid)) {
                case .joined: passwordPrompt = nil; passwordWrong = false
                case .needsPassword: askPassword(ssid)
                case .notFound, .failed:
                    joinWarning = Engine.hotspotHint
                    retryJoin(ssid: ssid, attemptsLeft: 6)
                }
            } else {
                joinWarning = Engine.hotspotHint
            }
        }
        if case .failure(let e) = switchSleep(true) {
            notice = e.cancelled ? "Not started · password cancelled" : "Couldn’t start · \(e.message.prefix(60))"
            onChange?(); return
        }
        active = true; s.active = true; pendingRestore = false
        // The screen turns off by itself when the lid closes; Go never blanks it (that hid the password box).
        notice = joinWarning
        save()
    }

    static let hotspotHint = "Hotspot not found · on your iPhone: Personal Hotspot → Allow Others to Join"
    /// The phone's hotspot often appears a few seconds late: keep trying for about 30 s, in the background.
    func retryJoin(ssid: String, attemptsLeft: Int) {
        guard attemptsLeft > 0, let d = device else { return }
        retriesStarted += 1
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self else { return }
            let r = self.sys.join(device: d, ssid: ssid, password: self.vault.password(for: ssid))
            DispatchQueue.main.async {
                guard self.active else { return }
                switch r {
                case .joined:
                    if self.notice == Engine.hotspotHint { self.notice = nil }; self.onChange?()
                case .needsPassword:
                    if self.notice == Engine.hotspotHint { self.notice = nil }
                    self.askPassword(ssid); self.onChange?()
                case .notFound, .failed: self.retryJoin(ssid: ssid, attemptsLeft: attemptsLeft - 1)
                }
            }
        }
    }

    private func askPassword(_ ssid: String) {
        passwordWrong = vault.password(for: ssid) != nil
        passwordPrompt = ssid
    }

    /// "Change hotspot password" item: show the field without a failed join.
    func requestPasswordChange() {
        guard let ssid = s.hotspot else { return }
        passwordWrong = false; passwordPrompt = ssid; onChange?()
    }

    /// Save the password in Tuck's Keychain item, then (while On the go) retry the join.
    func submitPassword(_ pw: String) {
        guard let ssid = passwordPrompt ?? s.hotspot, !pw.isEmpty else { return }
        guard vault.setPassword(pw, for: ssid) else { notice = "Couldn’t save to Keychain"; onChange?(); return }
        passwordWrong = false; passwordPrompt = nil
        if active, let d = device ?? sys.wifiDevice() {
            device = d
            switch sys.join(device: d, ssid: ssid, password: pw) {
            case .joined: notice = nil
            case .needsPassword: passwordWrong = true; passwordPrompt = ssid
            case .notFound, .failed: notice = Engine.hotspotHint; retryJoin(ssid: ssid, attemptsLeft: 6)
            }
        }
        onChange?()
    }

    // MARK: Stop / restore
    @discardableResult
    func restoreSleep() -> Bool {
        switch switchSleep(false) {
        case .failure(let e):
            notice = e.cancelled ? "Still on · password cancelled" : "Couldn’t restore · \(e.message.prefix(60))"
            onChange?(); return false
        case .success:
            markStopped(); return true
        }
    }

    private func markStopped() {
        active = false; s.active = false; pendingRestore = false; notice = nil
        save()
    }

    func stop() { restoreSleep() }

    // MARK: Guards (background timer; works with the lid closed)
    /// With lid-sleep off, Apple silicon keeps the internal screen lit behind a closed lid (heat, battery).
    /// Every few seconds while On the go: lid shut -> screen off.
    func lidCheck() {
        if active && sys.lidClosed() { sys.displaySleepNow() }
    }

    func tick() {
        readSensors()
        // Heat guard: only real danger (.critical or CPU limit < 40), seen on 2 checks in a row.
        hotStreak = (active && thermal == .critical) ? hotStreak + 1 : 0
        if active {
            if s.heatGuard, hotStreak >= 2 { hotStreak = 0; trip("Slept · Mac got dangerously hot") }
            else if s.batteryGuard, !battery.onAC, let p = battery.percent, p < s.threshold {
                trip("Slept · battery under \(s.threshold)%")
            }
        }
        onChange?()
    }

    private func trip(_ why: String) {
        active = false; s.active = false; s.save(store)
        if s.silent, sys.setDisableSleepSilently(false) {
            pendingRestore = false
        } else {
            pendingRestore = true       // no dialog possible with the lid shut: restore on wake
        }
        notice = why
        sys.sleepNow()
    }

    func didWake() {
        if pendingRestore { restoreSleep() }
        refresh()
    }

    // MARK: Automatic rules
    /// Called on every IOKit power-source change.
    func powerChanged() {
        readSensors()
        let now = battery.onAC, was = lastOnAC
        lastOnAC = now
        defer { onChange?() }
        guard let was = was, was != now else { return }
        if now, active, s.autoPlugStop {
            autoStop("Plugged in")
        } else if !now, !active, s.autoUnplugOffer, let ssid = s.hotspot, sys.hotspotInRange(ssid) == true {
            sys.notify(title: "Start On the go?", body: "\(ssid) is in range. Tap to start.", action: .go)
        }
    }

    /// Called when the Mac joins a Wi-Fi network (SSID change).
    /// Stops only on an exact (apostrophe-normalised) match with the user's list. The hotspot never stops it.
    func wifiChanged(ssid: String?) {
        currentSSID = ssid
        defer { onChange?() }
        guard active, wifiRulesAvailable, let ssid = ssid, !isHotspot(ssid),
              Places.contains(s.stopNetworks, ssid) else { return }
        autoStop("Joined \(ssid)")
    }

    private func autoStop(_ why: String) {
        if s.silent, sys.setDisableSleepSilently(false) { markStopped(); return }
        // No opt-in: can't ask for a password while nobody is looking.
        sys.displaySleepNow()
        sys.notify(title: "Tuck", body: "\(why) — tap to restore normal sleep", action: .restore)
        notice = "\(why) · tap the notification to restore sleep"
    }

    // MARK: Launch
    func launchCheck() -> LaunchResult {
        readSensors()
        if s.silent, !sys.sudoersInstalled() { s.silent = false; save() }
        let disabled = sys.isSleepDisabled()
        if disabled && s.active { active = true; onChange?(); return .resumed }
        if disabled { return .stale }
        if s.active { s.active = false; save() }
        return .clean
    }
}
