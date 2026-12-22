import SwiftUI
import AppKit

enum Shots {
    @MainActor static func run(dir: String) {
        NSApplication.shared.setActivationPolicy(.prohibited)   // no Dock icon, no menu bar icon, no windows
        Look.staticShots = true
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

        func controller(_ tweak: (FakeSystem, Engine) -> Void) -> Controller {
            let (_, e) = SelfTest.make(tweak)
            return Controller(engine: e, live: false)
        }
        func save(_ name: String, _ c: Controller, page: Page = .main, chosen: String? = nil) {
            let r = ImageRenderer(content: PanelView(c: c, page: page, chosen: chosen).padding(0).background(Color.black))
            r.scale = 2
            guard let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else { print("render failed: \(name)"); return }
            try? png.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
            print("wrote \(name).png  \(Int(img.size.width))x\(Int(img.size.height)) pt")
        }

        let places: (FakeSystem, Engine) -> Void = { s, e in s.ssid = "Office"; e.s.stopNetworks = ["Campus", "Studio", "Studio Guest"] }
        save("1-off", controller { s, e in places(s, e) })
        save("2-on", controller { s, e in s.ssid = "Alex’s iPhone"; e.s.stopNetworks = ["Campus"]; e.go() })
        save("3-hotspot-picker", controller { _, _ in }, page: .pickHotspot)
        save("4-hot-warning", controller { s, e in e.go(); s.therm = .critical; e.tick() })
        save("5-setup", controller { _, e in e.s.setupDone = false; e.s.hotspot = nil }, chosen: "Alex’s iPhone")
        save("11-needs-password", controller { s, e in s.requiredPassword = "x"; e.go() })
        save("6-stop-auto", controller { s, e in places(s, e) }, page: .auto)
        save("7-add-networks", controller { s, e in places(s, e) }, page: .addPlaces)
        save("8-migrated-main", controller { s, e in s.ssid = "Campus"; e.s.placesNudge = true })
        save("9-auto-hotspot-listed-no-location", controller { s, e in s.wifiReadable = false; e.s.stopNetworks = ["Alex’s iPhone", "Campus"] }, page: .auto)
        save("10-auto-empty-suggest", controller { s, e in s.ssid = "Campus"; e.s.placesNudge = true }, page: .auto)
    }
}
