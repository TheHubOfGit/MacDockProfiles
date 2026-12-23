// Changes the real Dock, fits only a helper's windows, then restores the Dock.
import AppKit
@main @MainActor struct SwitchTest {
    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        Task { do { try await run() } catch { print("FAIL ", error); exit(1) } }
        NSApp.run()
    }
    /// The helper's window frames by title.
    nonisolated static func frames(_ pid: pid_t) -> [String: CGRect] {
        var list: CFTypeRef?, out: [String: CGRect] = [:]
        AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXWindowsAttribute as CFString, &list)
        for window in list as? [AXUIElement] ?? [] {
            var title: CFTypeRef?
            AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title)
            if let title = title as? String { out[title] = WindowFitter.frame(window) }
        }
        return out
    }
    static func run() async throws {
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: CommandLine.arguments[1]); helper.arguments = ["--helper"]
        try helper.run()
        let pid = helper.processIdentifier
        try await Task.sleep(for: .seconds(1))
        let original = try DockState.current()
        func variant(_ size: Int, _ side: String = "bottom", hidden: Bool = false) -> DockState {
            var v = original.values
            v["tilesize"] = size; v["autohide"] = hidden; v["orientation"] = side
            return DockState(values: v)
        }
        let states = ["small": variant(38), "big": variant(80), "hidden": variant(80, hidden: true),
                      "left": variant(38, "left"), "right": variant(60, "right"), "left hidden": variant(38, "left", hidden: true)]
        let steps = ["small", "hidden", "big", "hidden", "small", "left", "small", "right", "small", "right", "left", "right",
                     "hidden", "left", "left hidden", "small", "enhanced", "left", "small", "right", "small"]
        var failed = false
        var known: [String: [WindowFitter.Display]] = [:]
        let first = frames(pid)

        func verify(_ name: String, _ final: WindowFitter.Display, _ note: String) {
            usleep(200_000) // the last adjustment may still be under way
            let now = frames(pid), usable = final.usable
            func near(_ a: CGFloat?, _ b: CGFloat?) -> Bool { abs((a ?? -999) - (b ?? 999)) <= 1 }
            let full = now["full"], half = now["leftHalf"], short = now["short"]
            var bad: [String] = []
            if !near(full?.minX, usable.minX) || !near(full?.maxX, usable.maxX) || !near(full?.maxY, usable.maxY) { bad.append("full \(full ?? .null)") }
            if !near(half?.minX, usable.minX) || !near(half?.maxX, first["leftHalf"]?.maxX) { bad.append("leftHalf \(half ?? .null)") }
            if !near(short?.minX, first["short"]?.minX) || !near(short?.width, first["short"]?.width) || !near(short?.maxY, usable.maxY) { bad.append("short \(short ?? .null)") }
            for (title, f) in now where title.hasPrefix("fixed") && (f.minX < usable.minX - 1 || f.maxX > usable.maxX + 1) { bad.append("\(title) \(f)") }
            let sides = [usable.minX > final.full.minX, usable.maxX < final.full.maxX, usable.maxY < final.full.maxY]
            let expected = name.contains("hidden") ? [false, false, false] : [name == "left", name == "right", name == "small" || name == "big"]
            if sides != expected { bad.append("Dock in the wrong place") }
            if !bad.isEmpty { failed = true }
            print(bad.isEmpty ? "ok   " : "FAIL ", name, "usable \(usable)", note, bad.joined(separator: ", "))
        }

        for name in steps {
            if name == "enhanced" { // the mode some Electron apps run in
                AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
                print("      enhanced mode on")
                continue
            }
            let start = Date()
            let settle = Task.detached {
                var last: CGRect?, at = 0.0
                while Date().timeIntervalSince(start) < 1.4 {
                    let now = frames(pid)["full"]
                    if now != last { last = now; at = Date().timeIntervalSince(start) }
                    usleep(5000)
                }
                return at
            }
            let session = WindowFitter.Session(from: WindowFitter.displays())
            try await states[name]!.apply()
            let final = try await session.follow([pid], guess: known[name])
            known[name] = final
            verify(name, final[0], String(format: "settled at %.2fs", await settle.value))
        }

        // Switching again before the first switch has settled, as the app does it.
        for delay in [60, 350] {
            let session = WindowFitter.Session(from: WindowFitter.displays())
            let interrupted = Task {
                try await states["left"]!.apply()
                _ = try await session.follow([pid], guess: known["left"])
            }
            try await Task.sleep(for: .milliseconds(delay))
            interrupted.cancel()
            try await states["small"]!.apply()
            verify("small", try await session.follow([pid], guess: known["small"])[0], "after interrupting left at \(delay) ms")
        }
        try await original.apply()
        try await Task.sleep(for: .seconds(1))
        let restored = try DockState.current().matches(original)
        print(restored ? "ok    Dock restored" : "FAIL  Dock not restored")
        helper.terminate()
        exit(failed || !restored ? 1 : 0)
    }
}
