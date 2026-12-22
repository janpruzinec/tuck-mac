import IOKit
import Foundation
import CoreWLAN
import CoreLocation
import UserNotifications
import Security

// MARK: - Models

enum Thermal: Int, Comparable {
    case cool, warm, serious, critical
    static func < (a: Thermal, b: Thermal) -> Bool { a.rawValue < b.rawValue }
    var word: String {
        switch self {
        case .cool: return "cool"
        case .warm: return "warm"
        case .serious: return "hot"
        case .critical: return "dangerously hot"
        }
    }
}

struct Battery: Equatable {
    var percent: Int?
    var onAC: Bool
}

struct SysError: Error {
    var message: String
    var cancelled: Bool = false
}

// MARK: - Everything the app does to the Mac goes through this protocol

protocol SystemAPI {
    func wifiDevice() -> String?
    func savedNetworks(device: String) -> [String]
    /// `password` is Tuck's own saved hotspot password (nil if none yet).
    func join(device: String, ssid: String, password: String?) -> JoinResult
    /// Needs administrator rights: macOS shows its own password / Touch ID dialog.
    func setDisableSleep(_ on: Bool) -> Result<Void, SysError>
    func isSleepDisabled() -> Bool
    func displaySleepNow()
    /// True while the MacBook lid is shut (IORegistry AppleClamshellState).
    func lidClosed() -> Bool
    func sleepNow()
    func thermal() -> Thermal
    func battery() -> Battery
    // Automatic rules
    func currentUser() -> String
    func sudoersInstalled() -> Bool
    func installSudoers(user: String) -> Result<Void, SysError>   // one admin dialog
    func removeSudoers() -> Result<Void, SysError>                // one admin dialog
    /// Runs `sudo -n pmset -a disablesleep N`. Only works if the sudoers rule is installed. Never prompts.
    func setDisableSleepSilently(_ on: Bool) -> Bool
    func notify(title: String, body: String, action: NotifyAction)
    func canReadWiFi() -> Bool            // needs Location permission on recent macOS
    func currentSSID() -> String?
    func hotspotInRange(_ ssid: String) -> Bool?
}

enum NotifyAction: String { case restore, go }

enum JoinResult: Equatable {
    case joined
    case notFound
    case needsPassword      // association failed: no password saved yet, or the saved one is wrong
    case failed(String)
}

/// Where Tuck keeps hotspot passwords. Real one = Keychain; tests use an in-memory one.
protocol Vault {
    func password(for ssid: String) -> String?
    @discardableResult func setPassword(_ pw: String, for ssid: String) -> Bool
}

final class MemVault: Vault {
    var items: [String: String] = [:]
    func password(for ssid: String) -> String? { items[ssid] }
    func setPassword(_ pw: String, for ssid: String) -> Bool { items[ssid] = pw; return true }
}

/// Generic-password Keychain item per SSID: service "Tuck hotspot", account = SSID. Never logs the value.
final class KeychainVault: Vault {
    static let service = "Tuck hotspot"
    private func query(_ ssid: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: KeychainVault.service,
         kSecAttrAccount as String: ssid]
    }
    func password(for ssid: String) -> String? {
        var q = query(ssid)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    func setPassword(_ pw: String, for ssid: String) -> Bool {
        let data = Data(pw.utf8)
        if password(for: ssid) != nil {
            return SecItemUpdate(query(ssid) as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecSuccess
        }
        var q = query(ssid)
        q[kSecValueData as String] = data
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
}

/// The one narrow permission the opt-in installs. Only these two exact commands, for one user.
enum Sudoers {
    static let path = "/etc/sudoers.d/tuck"
    static func validUser(_ u: String) -> Bool {
        u.range(of: #"^[A-Za-z_][A-Za-z0-9_.-]{0,31}$"#, options: .regularExpression) != nil
    }
    static func content(user: String) -> String? {
        guard validUser(user) else { return nil }
        return "\(user) ALL = (root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1\n"
    }
    /// True only if `text` is exactly the canonical one-line rule for `user`.
    static func isSafe(_ text: String, user: String) -> Bool {
        guard let c = content(user: user) else { return false }
        return text == c
    }
}

protocol Store {
    func get(_ key: String) -> Any?
    func set(_ key: String, _ value: Any?)
}

final class DefaultsStore: Store {
    func get(_ key: String) -> Any? { UserDefaults.standard.object(forKey: "tuck." + key) }
    func set(_ key: String, _ value: Any?) { UserDefaults.standard.set(value, forKey: "tuck." + key) }
}

// MARK: - Parsing (pure, unit-tested by --selftest)

enum Parse {
    /// `networksetup -listallhardwareports` -> device of the Wi-Fi port (e.g. "en0")
    static func wifiDevice(_ out: String) -> String? {
        var isWifi = false
        for raw in out.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Hardware Port:") {
                let name = line.dropFirst("Hardware Port:".count).trimmingCharacters(in: .whitespaces).lowercased()
                isWifi = name == "wi-fi" || name == "airport"
            } else if isWifi, line.hasPrefix("Device:") {
                let d = line.dropFirst("Device:".count).trimmingCharacters(in: .whitespaces)
                return d.isEmpty ? nil : d
            }
        }
        return nil
    }

    /// `networksetup -listpreferredwirelessnetworks en0` -> ["Alex’s iPhone", ...]
    static func networks(_ out: String) -> [String] {
        var seen = Set<String>(), result: [String] = []
        for raw in out.components(separatedBy: .newlines) {
            guard raw.hasPrefix("\t") || raw.hasPrefix("    ") else { continue }   // header line is not indented
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty, seen.insert(name).inserted { result.append(name) }
        }
        return result
    }

    /// `pmset -g batt`
    static func battery(_ out: String) -> Battery {
        let onAC = out.contains("'AC Power'")
        var pct: Int?
        if let r = out.range(of: #"(\d{1,3})%"#, options: .regularExpression) {
            pct = Int(out[r].dropLast())
        }
        return Battery(percent: pct, onAC: onAC)
    }

    /// `pmset -g therm` -> CPU_Speed_Limit (100 = not throttled)
    static func thermalFromPmset(_ out: String) -> Thermal {
        guard let r = out.range(of: #"CPU_Speed_Limit\s*=\s*(\d+)"#, options: .regularExpression) else { return .cool }
        let digits = out[r].components(separatedBy: CharacterSet.decimalDigits.inverted).joined()
        guard let limit = Int(digits) else { return .cool }
        if limit < 40 { return .critical }
        if limit < 70 { return .serious }
        if limit < 100 { return .warm }
        return .cool
    }

    /// `pmset -g` -> is SleepDisabled 1
    static func sleepDisabled(_ out: String) -> Bool {
        for raw in out.components(separatedBy: .newlines) {
            let parts = raw.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if parts.count >= 2, parts[0] == "SleepDisabled" { return parts[1] == "1" }
        }
        return false
    }
}

// MARK: - The real thing

final class RealSystem: SystemAPI {
    @discardableResult
    private func run(_ path: String, _ args: [String]) -> (out: String, ok: Bool) {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return ("", false) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (String(decoding: data, as: UTF8.self), p.terminationStatus == 0)
    }

    func wifiDevice() -> String? {
        Parse.wifiDevice(run("/usr/sbin/networksetup", ["-listallhardwareports"]).out)
    }

    func savedNetworks(device: String) -> [String] {
        Parse.networks(run("/usr/sbin/networksetup", ["-listpreferredwirelessnetworks", device]).out)
    }

    func join(device: String, ssid: String, password: String?) -> JoinResult {
        // CoreWLAN: third-party apps can't use the system-saved password, so Tuck passes its own.
        let client = CWWiFiClient.shared()
        guard let i = client.interface(withName: device) ?? client.interface() else { return .failed("No Wi-Fi interface") }
        let names = [ssid, Places.norm(ssid), Places.norm(ssid).replacingOccurrences(of: "'", with: "\u{2019}")]
        var tried = Set<String>(), network: CWNetwork?
        for n in names where tried.insert(n).inserted {
            do {
                if let f = try i.scanForNetworks(withName: n).first { network = f; break }
            } catch { return .failed("Scan failed (\((error as NSError).code))") }
        }
        guard let net = network else { return .notFound }
        do { try i.associate(to: net, password: password); return .joined }
        catch { return .needsPassword }
    }

    func setDisableSleep(_ on: Bool) -> Result<Void, SysError> {
        let script = "do shell script \"/usr/bin/pmset -a disablesleep \(on ? 1 : 0)\" with prompt \"Tuck needs your permission to \(on ? "keep your Mac awake with the lid closed" : "turn normal sleep back on").\" with administrator privileges"
        let r = run("/usr/bin/osascript", ["-e", script])
        if r.ok { return .success(()) }
        let cancelled = r.out.contains("-128") || r.out.lowercased().contains("cancel")
        return .failure(SysError(message: r.out.trimmingCharacters(in: .whitespacesAndNewlines), cancelled: cancelled))
    }

    func isSleepDisabled() -> Bool { Parse.sleepDisabled(run("/usr/bin/pmset", ["-g"]).out) }
    func displaySleepNow() { run("/usr/bin/pmset", ["displaysleepnow"]) }
    func lidClosed() -> Bool {
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        guard let v = IORegistryEntrySearchCFProperty(root, kIOServicePlane, "AppleClamshellState" as CFString, kCFAllocatorDefault, IOOptionBits(kIORegistryIterateRecursively)) else { return false }
        return (v as? Bool) ?? false
    }
    func sleepNow() { run("/usr/bin/pmset", ["sleepnow"]) }

    func thermal() -> Thermal {
        var t: Thermal
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: t = .cool
        case .fair: t = .warm
        case .serious: t = .serious
        case .critical: t = .critical
        @unknown default: t = .cool
        }
        return max(t, Parse.thermalFromPmset(run("/usr/bin/pmset", ["-g", "therm"]).out))
    }

    func battery() -> Battery { Parse.battery(run("/usr/bin/pmset", ["-g", "batt"]).out) }

    // MARK: automatic rules
    func currentUser() -> String { NSUserName() }

    func sudoersInstalled() -> Bool { FileManager.default.fileExists(atPath: Sudoers.path) }

    private func admin(_ shell: String, prompt: String) -> Result<Void, SysError> {
        let esc = shell.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(esc)\" with prompt \"\(prompt)\" with administrator privileges"
        let r = run("/usr/bin/osascript", ["-e", script])
        if r.ok { return .success(()) }
        return .failure(SysError(message: r.out.trimmingCharacters(in: .whitespacesAndNewlines),
                                 cancelled: r.out.contains("-128") || r.out.lowercased().contains("cancel")))
    }

    func installSudoers(user: String) -> Result<Void, SysError> {
        guard let line = Sudoers.content(user: user)?.trimmingCharacters(in: .newlines) else {
            return .failure(SysError(message: "Unsupported user name"))
        }
        // Validate with visudo before installing, then validate the installed file; remove it if anything is off.
        let sh = "set -e; T=$(/usr/bin/mktemp); /usr/bin/printf '%s\\n' '\(line)' > \"$T\"; " +
                 "/usr/sbin/visudo -cf \"$T\" >/dev/null; " +
                 "/usr/bin/install -m 0440 -o root -g wheel \"$T\" \(Sudoers.path); /bin/rm -f \"$T\"; " +
                 "/usr/sbin/visudo -cf \(Sudoers.path) >/dev/null || { /bin/rm -f \(Sudoers.path); exit 1; }"
        return admin(sh, prompt: "Tuck wants to switch sleep on and off without asking each time. It allows only that one command.")
    }

    func removeSudoers() -> Result<Void, SysError> {
        admin("/bin/rm -f \(Sudoers.path)", prompt: "Tuck will go back to asking for your password.")
    }

    func setDisableSleepSilently(_ on: Bool) -> Bool {
        run("/usr/bin/sudo", ["-n", "/usr/bin/pmset", "-a", "disablesleep", on ? "1" : "0"]).ok
    }

    func notify(title: String, body: String, action: NotifyAction) {
        let c = UNUserNotificationCenter.current()
        c.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            guard ok else { return }
            let m = UNMutableNotificationContent()
            m.title = title; m.body = body; m.sound = .default
            m.userInfo = ["action": action.rawValue]
            c.add(UNNotificationRequest(identifier: "tuck.\(action.rawValue)", content: m, trigger: nil))
        }
    }

    func canReadWiFi() -> Bool {
        let st = CLLocationManager().authorizationStatus
        return st == .authorizedAlways
    }

    func currentSSID() -> String? { CWWiFiClient.shared().interface()?.ssid() }

    func hotspotInRange(_ ssid: String) -> Bool? {
        guard canReadWiFi(), let i = CWWiFiClient.shared().interface() else { return nil }
        guard let found = try? i.scanForNetworks(withName: ssid) else { return nil }
        return !found.isEmpty
    }
}
