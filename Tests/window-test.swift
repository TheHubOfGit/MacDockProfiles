// Fits windows of a helper process only; your own windows aren't touched.
import AppKit
@main @MainActor struct WindowTest {
    static var windows: [NSWindow] = []
    static func helper() {
        NSApplication.shared.setActivationPolicy(.accessory)
        let v = NSScreen.screens[0].visibleFrame
        func make(_ title: String, _ rect: NSRect, resizable: Bool = true, minHeight: CGFloat = 0) {
            let w = NSWindow(contentRect: rect, styleMask: resizable ? [.titled, .resizable] : [.titled], backing: .buffered, defer: false)
            w.title = title; w.minSize.height = minHeight
            w.orderFrontRegardless(); w.setFrame(rect, display: true); windows.append(w)
        }
        make("full", v)
        make("leftHalf", NSRect(x: v.minX, y: v.minY, width: 900, height: v.height))
        make("short", NSRect(x: v.minX + 90, y: v.maxY - 300, width: 300, height: 200))
        make("under", NSRect(x: v.minX + 400, y: v.minY - 30, width: 300, height: 400))
        make("fixedUnder", NSRect(x: v.minX + 750, y: v.minY - 30, width: 200, height: 200), resizable: false)
        make("fixedLeft", NSRect(x: v.minX, y: v.minY + 520, width: 80, height: 150), resizable: false)
        make("fixedFree", NSRect(x: v.minX + 750, y: v.minY + 300, width: 200, height: 200), resizable: false)
        make("minHeight", NSRect(x: v.minX + 1000, y: v.minY - 30, width: 200, height: 400), minHeight: 400)
        DispatchQueue.main.asyncAfter(deadline: .now() + 70) { exit(0) }
        NSApp.run()
    }
    static func main() {
        if CommandLine.arguments.contains("--helper") { return helper() }
        var failed = false
        func check(_ ok: Bool, _ what: String) { print(ok ? "ok   " : "FAIL ", what); if !ok { failed = true } }

        let full = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let bottom = WindowFitter.Display(full: full, visible: CGRect(x: 0, y: 30, width: 1000, height: 700))
        let left = WindowFitter.Display(full: full, visible: CGRect(x: 60, y: 30, width: 940, height: 770))
        func t(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ d: WindowFitter.Display) -> CGRect {
            WindowFitter.target(for: CGRect(x: x, y: y, width: w, height: h), on: d) }
        check(t(10, 30, 500, 770, bottom) == CGRect(x: 10, y: 30, width: 500, height: 699), "tall window shrinks")
        check(t(10, 30, 500, 600, bottom) == CGRect(x: 10, y: 30, width: 500, height: 699), "gap is filled")
        check(t(10, 700, 500, 300, bottom) == CGRect(x: 10, y: 429, width: 500, height: 300), "low window is lifted")
        check(t(0, 30, 1000, 700, left) == CGRect(x: 60, y: 30, width: 940, height: 770), "side Dock trims width")

        let right = WindowFitter.Display(full: full, visible: CGRect(x: 0, y: 30, width: 940, height: 770))
        func f(_ x: CGFloat, _ w: CGFloat, _ from: WindowFitter.Display, _ to: WindowFitter.Display) -> [CGFloat] {
            let r = WindowFitter.target(for: CGRect(x: x, y: 30, width: w, height: 700), on: to, from: from)
            return [r.minX, r.maxX] }
        check(f(60, 940, left, bottom) == [0, 1000], "full width returns after a left Dock")
        check(f(0, 939, right, bottom) == [0, 1000], "full width returns after a right Dock")
        check(f(60, 940, left, right) == [0, 939], "full width moves from left to right Dock")
        check(f(200, 400, left, right) == [200, 600], "window away from the sides keeps its width")
        check(t(0, 100, 90, 300, left).minX == 60 && t(0, 100, 90, 300, left).width == 90, "narrow window slides clear of a side Dock")
        func c(_ x: CGFloat, _ d: WindowFitter.Display) -> CGFloat { WindowFitter.clearOfDock(CGRect(x: x, y: 100, width: 200, height: 200), on: d).x }
        check(c(10, left) == 60 && c(790, right) == 739 && c(300, left) == 300, "fixed window slides clear of a side Dock")
        check(f(5, 990, bottom, left) == [65, 995] && f(65, 930, left, bottom) == [5, 995], "tiling margin is kept")

        guard AXIsProcessTrusted() else { print("SKIP live part: terminal lacks Accessibility access"); exit(failed ? 1 : 2) }
        let child = Process()
        child.executableURL = Bundle.main.executableURL; child.arguments = ["--helper"]
        try! child.run(); defer { child.terminate() }
        let app = AXUIElementCreateApplication(child.processIdentifier)
        func frames() -> [String: CGRect] {
            var list: CFTypeRef?
            AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &list)
            var out: [String: CGRect] = [:]
            for w in list as? [AXUIElement] ?? [] {
                var title: CFTypeRef?
                AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &title)
                out[title as? String ?? "?"] = WindowFitter.frame(w)
            }
            return out
        }
        for _ in 0..<50 where frames().count < 8 { usleep(100_000) }
        usleep(300_000)
        let before = frames(), dock = WindowFitter.displays()[0].usable.maxY
        WindowFitter.Session().fit([child.processIdentifier], to: WindowFitter.displays())
        usleep(300_000)
        let after = frames()
        for name in before.keys.sorted() { print("     ", name, before[name]!, "->", after[name] ?? .null) }
        print("      Dock top:", dock)
        for name in ["short", "under", "fixedUnder", "minHeight"] {
            check(abs((after[name]?.maxY ?? 0) - dock) <= 1, "\(name) ends at the Dock")
        }
        check(after["short"]?.origin == before["short"]?.origin && after["short"]?.width == before["short"]?.width, "top edge and width kept")
        check(after["under"]?.origin == before["under"]?.origin, "covered window shrinks instead of moving")
        check(after["fixedFree"] == before["fixedFree"], "fixed window clear of the Dock untouched")
        child.terminate()
        exit(failed ? 1 : 0)
    }
}
