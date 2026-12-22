import AppKit
import SwiftUI
import Combine
import UserNotifications
import CoreWLAN
import CoreLocation
import IOKit.ps

let argv = CommandLine.arguments
if argv.contains("--selftest") { exit(SelfTest.run() ? 0 : 1) }
if let i = argv.firstIndex(of: "--shots"), i + 1 < argv.count {
    MainActor.assumeIsolated { Shots.run(dir: argv[i + 1]) }
    exit(0)
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate, CWEventDelegate, CLLocationManagerDelegate {
    var item: NSStatusItem!
    var popover = NSPopover()
    var controller: Controller!
    var location = CLLocationManager()
    var sub: Any?
    var powerSource: CFRunLoopSource?

    func applicationDidFinishLaunching(_ n: Notification) {
        let engine = Engine(sys: RealSystem(), store: DefaultsStore(), vault: KeychainVault())
        controller = Controller(engine: engine, live: true)
        controller.refresh()

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = Self.glyph(filled: false)
        item.button?.target = self
        item.button?.action = #selector(togglePanel)

        let host = NSHostingController(rootView: PanelView(c: controller))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        popover.behavior = .transient
        popover.appearance = NSAppearance(named: .darkAqua)

        sub = controller.$snap.receive(on: DispatchQueue.main).sink { [weak self] s in
            self?.item.button?.image = Self.glyph(filled: s.active)
        }

        // Notifications
        UNUserNotificationCenter.current().delegate = self

        // Location is only needed to read the Wi-Fi name (home Wi-Fi rule).
        location.delegate = self
        if location.authorizationStatus == .notDetermined { location.requestAlwaysAuthorization() }

        // Wake, power source and Wi-Fi events
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.controller.run { $0.didWake() }
        }
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource({ c in
            guard let c = c else { return }
            Unmanaged<AppDelegate>.fromOpaque(c).takeUnretainedValue().controller.run { $0.powerChanged() }
        }, ctx)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode); powerSource = src
        }
        CWWiFiClient.shared().delegate = self
        try? CWWiFiClient.shared().startMonitoringEvent(with: .ssidDidChange)

        // Safety: a leftover disablesleep=1 from an earlier run?
        controller.q.async { [self] in
            let r = controller.engine.launchCheck()
            if r == .stale {
                DispatchQueue.main.async { self.offerRestore() }
            }
        }
    }

    func offerRestore() {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Your Mac is set to stay awake with the lid closed"
        a.informativeText = "That was left on, probably by an earlier Tuck. Turn normal sleep back on?"
        a.addButton(withTitle: "Restore normal sleep")
        a.addButton(withTitle: "Leave it")
        if a.runModal() == .alertFirstButtonReturn { controller.restore() }
    }

    @objc func togglePanel() {
        guard let b = item.button else { return }
        if popover.isShown { popover.performClose(nil); return }
        controller.refresh()
        popover.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    // Wi-Fi joined / changed
    func ssidDidChangeForWiFiInterface(withName interfaceName: String) {
        controller.run { e in e.wifiChanged(ssid: e.sys.currentSSID()) }
    }
    func locationManagerDidChangeAuthorization(_ m: CLLocationManager) { controller.refresh() }

    // Tapping a notification
    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
        switch r.notification.request.content.userInfo["action"] as? String {
        case NotifyAction.restore.rawValue: controller.restore()
        case NotifyAction.go.rawValue: controller.goFromNotification()
        default: break
        }
        done()
    }
    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification, withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }

    // Quit while active: ask
    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        let active = controller.q.sync { controller.engine.active }
        guard active else { return .terminateNow }
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Restore normal sleep before quitting?"
        a.informativeText = "On the go is still on. If you quit without restoring, your Mac will stay awake with the lid closed."
        a.addButton(withTitle: "Restore and quit")
        a.addButton(withTitle: "Quit, keep it on")
        a.addButton(withTitle: "Cancel")
        switch a.runModal() {
        case .alertFirstButtonReturn:
            let ok = controller.q.sync { controller.engine.restoreSleep() }
            return ok ? .terminateNow : .terminateCancel
        case .alertSecondButtonReturn: return .terminateNow
        default: return .terminateCancel
        }
    }

    /// Monochrome template glyph: a little bag. Filled while On the go.
    static func glyph(filled: Bool) -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setStroke(); NSColor.black.setFill()
            let body = NSBezierPath(roundedRect: NSRect(x: 3, y: 2.5, width: 12, height: 9.5), xRadius: 2.2, yRadius: 2.2)
            body.lineWidth = 1.5
            if filled { body.fill() } else { body.stroke() }
            let handle = NSBezierPath()
            handle.lineWidth = 1.5; handle.lineCapStyle = .round
            handle.move(to: NSPoint(x: 6.3, y: 12)); handle.curve(to: NSPoint(x: 11.7, y: 12),
                controlPoint1: NSPoint(x: 6.3, y: 16.3), controlPoint2: NSPoint(x: 11.7, y: 16.3))
            handle.stroke()
            return true
        }
        img.isTemplate = true
        return img
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
