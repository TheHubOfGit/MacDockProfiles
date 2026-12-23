// Live round trip: really switches the Dock and puts it back. Run with ./test.sh
import AppKit
@main @MainActor struct LiveTest {
    static func dockPID() -> pid_t? {
        // Fresh lookup; NSRunningApplication needs a run loop to notice changes.
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep"); p.arguments = ["-x", "Dock"]; p.standardOutput = pipe
        try! p.run(); p.waitUntilExit()
        return pid_t(String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").first ?? "")
    }
    static func check(_ ok: Bool, _ what: String) { print(ok ? "ok   " : "FAIL ", what); if !ok { failed = true } }
    nonisolated(unsafe) static var failed = false
    static func applyAndWait(_ s: DockState) async throws {
        let old = dockPID(), start = Date()
        try await s.apply()
        while Date().timeIntervalSince(start) < 20 { if let p = dockPID(), p != old { break }; usleep(50_000) }
        print(String(format: "      Dock back after %.2fs", Date().timeIntervalSince(start)))
        check(dockPID() != old, "Dock restarted")
        try await Task.sleep(for: .seconds(3)) // let the Dock rewrite its own preferences
    }
    static func main() async throws {
        let suite = "local.dockprofiles.test"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir); defaults.removePersistentDomain(forName: suite) }
        let original = try DockState.current()
        let store = try ProfileStore(folder: dir, defaults: defaults)
        check(store.active?.name == "Default", "first launch saves Default")

        var v = original.values
        v["persistent-apps"] = Array(original.apps.reversed().prefix(4))
        v["persistent-others"] = Array(original.others.prefix(1))
        v["orientation"] = "left"
        v["tilesize"] = 64
        v["magnification"] = true
        v["largesize"] = 100
        v["mineffect"] = "scale"
        v["show-process-indicators"] = true
        v["autohide-delay"] = nil // unset keys must be removed, then restored
        let small = DockState(values: v)
        check(!small.matches(original), "different layouts differ")
        for (key, value) in ["tilesize": 50, "magnification": !(original.values["magnification"] as? Bool ?? false), "mineffect": "scale"] as [String: Any] {
            var one = original.values
            one[key] = value
            check(!DockState(values: one).matches(original), "\(key) change is noticed")
        }
        let p = try store.add(name: "Small / Test", state: small)

        let reloaded = try ProfileStore(folder: dir, defaults: defaults)
        check(reloaded.profiles.map(\.name) == ["Default", "Small / Test"], "profiles reload in order")
        check(reloaded.profiles[0].state.matches(original), "Default survives disk")

        do {
            try await applyAndWait(reloaded.profiles[1].state)
            check(try DockState.current().matches(small), "switched layout sticks after Dock restart")
            let live = try DockState.current().values
            print("      live:", DockState.settings.map { "\($0.key)=\(live[$0.key] ?? "unset")" }.joined(separator: " "))
        } catch { check(false, "\(error)") }
        try await applyAndWait(reloaded.profiles[0].state)
        check(try DockState.current().matches(original), "original restored after Dock restart")
        check(NSArray(array: original.apps).count == (try DockState.current().apps.count), "same tile count")

        try reloaded.update(p.id, name: "Renamed", state: original)
        let again = try ProfileStore(folder: dir, defaults: defaults)
        check(again.named("renamed")?.state.matches(original) == true, "overwrite and rename persist")
        exit(failed ? 1 : 0)
    }
}
