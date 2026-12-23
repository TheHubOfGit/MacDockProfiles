import AppKit
import ApplicationServices

/// Resizes other apps' windows so they end exactly where the Dock begins.
/// All rects use Accessibility coordinates: origin at the top left, y down.
enum WindowFitter {
    struct Display: Sendable, Equatable, Codable {
        let full: CGRect
        let usable: CGRect // without the menu bar and Dock

        init(full: CGRect, visible: CGRect) {
            self.full = full
            // macOS ignores a resize that would end closer than one point to
            // the Dock when the window currently reaches under it.
            let below: CGFloat = visible.maxY < full.maxY ? 1 : 0
            let right: CGFloat = visible.maxX < full.maxX ? 1 : 0
            usable = CGRect(x: visible.minX, y: visible.minY,
                            width: visible.width - right, height: visible.height - below)
        }
    }

    @MainActor static func displays() -> [Display] {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        func flip(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height) }
        return NSScreen.screens.map { Display(full: flip($0.frame), visible: flip($0.visibleFrame)) }
    }

    @MainActor static func openApps() -> [pid_t] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isHidden }
            .map(\.processIdentifier)
    }

    /// With `prompt`, macOS shows its permission prompt if access isn't granted.
    static func hasPermission(prompt: Bool) -> Bool {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": prompt] as CFDictionary)
    }

    /// Where a window belongs. The top edge stays put and the bottom edge goes
    /// to the Dock. With `old`, the layout before a switch, side edges that
    /// touched its usable area follow it. Other side edges only move if the
    /// Dock would cover them.
    static func target(for window: CGRect, on display: Display, from old: Display? = nil) -> CGRect {
        let usable = display.usable
        var left = window.minX, right = window.maxX, top = window.minY
        if let old {
            // Tiled windows can sit a few points inside the edge. Keep that inset.
            let leftInset = window.minX - old.usable.minX, rightInset = old.usable.maxX - window.maxX
            if abs(leftInset) <= 10 { left = usable.minX + max(0, leftInset) }
            if abs(rightInset) <= 10 { right = usable.maxX - max(0, rightInset) }
        }
        if usable.minX > display.full.minX { left = max(left, usable.minX) }
        if usable.maxX < display.full.maxX { right = min(right, usable.maxX) }
        if right - left < 100 { // too narrow to trim, so slide it clear instead
            left = min(max(window.minX, usable.minX), max(usable.minX, usable.maxX - window.width))
            right = left + window.width
        }
        // A window starting this low has no room to shrink, so lift it instead.
        if usable.maxY - top < 100 { top = max(usable.minY, usable.maxY - window.height) }
        return CGRect(x: left, y: top, width: right - left, height: usable.maxY - top)
    }

    @MainActor private static var queues: [pid_t: DispatchQueue] = [:]

    /// One round of fitting. It always works from the frames windows had when
    /// it began, so repeating it, or switching again midway, loses nothing.
    final class Session: @unchecked Sendable {
        private let old: [Display]?
        private let lock = NSLock()
        private var originals: [AXUIElement: CGRect] = [:]

        /// Pass the layout before a Dock switch to let side edges follow it.
        init(from old: [Display]? = nil) { self.old = old }

        /// Returns immediately. Apps are handled in parallel so a slow one
        /// doesn't hold up the rest, but each app's requests stay in order.
        @MainActor func fit(_ apps: [pid_t], to displays: [Display]) {
            queues = queues.filter { apps.contains($0.key) }
            for pid in apps {
                let queue = queues[pid] ?? DispatchQueue(label: "fit.\(pid)", qos: .userInteractive)
                queues[pid] = queue
                queue.async {
                    let app = AXUIElementCreateApplication(pid)
                    AXUIElementSetMessagingTimeout(app, 1) // don't wait long for hung apps
                    let windows = value(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
                    let jobs = windows.compactMap { self.job(for: $0, on: displays) }
                    guard !jobs.isEmpty else { return }
                    // In this mode, which some Electron apps turn on, a move is
                    // dropped when a resize follows it. VoiceOver needs the
                    // mode, so with VoiceOver on, the slower retry has to do.
                    let mode = "AXEnhancedUserInterface" as CFString
                    let pause = value(app, mode as String) as? Bool == true
                        && !NSWorkspace.shared.isVoiceOverEnabled
                    if pause { AXUIElementSetAttributeValue(app, mode, kCFBooleanFalse) }
                    defer { if pause { AXUIElementSetAttributeValue(app, mode, kCFBooleanTrue) } }
                    jobs.forEach(self.run)
                }
            }
        }

        /// Fits windows around a Dock restart as early as possible. Uses
        /// `guess` (the space this Dock took last time) straight away, then
        /// follows what the new Dock really claims, normally about 0.3 s later.
        /// Returns the final layout.
        @MainActor func follow(_ apps: [pid_t], guess: [Display]?) async throws -> [Display] {
            var last = old ?? displays(), fitted: [Display]?
            if let guess, guess.map(\.full) == last.map(\.full) {
                fit(apps, to: guess)
                fitted = guess
            }
            var refits: [ContinuousClock.Instant] = []
            let clock = ContinuousClock(), end = clock.now + .milliseconds(1500)
            while clock.now < end {
                let now = displays()
                if now != last {
                    last = now
                    // Apps learn about the new Dock at slightly different times
                    // and refuse to grow until they do, so repeat.
                    refits = [0, 40, 100, 200, 400].map { clock.now + .milliseconds($0) }
                }
                if let next = refits.first, clock.now >= next {
                    refits.removeFirst()
                    fit(apps, to: last)
                    fitted = last
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            if fitted != last { fit(apps, to: last) }
            return last
        }

        private func original(of window: AXUIElement, now: CGRect) -> CGRect {
            lock.withLock {
                if let known = originals[window] { return known }
                originals[window] = now
                return now
            }
        }

        private struct Job {
            let window: AXUIElement, current: CGRect
            let target: CGRect? // nil if the window can't be resized
            let display: Display
        }

        /// Nil if the window should be left alone or is already in place.
        private func job(for window: AXUIElement, on displays: [Display]) -> Job? {
            guard value(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
                  value(window, kAXMinimizedAttribute) as? Bool != true,
                  value(window, "AXFullScreen") as? Bool != true,
                  let current = frame(window) else { return nil }
            let start = original(of: window, now: current)
            func overlap(_ d: Display) -> CGFloat {
                let r = d.full.intersection(start)
                return r.isNull ? 0 : r.width * r.height
            }
            guard let display = displays.max(by: { overlap($0) < overlap($1) }), overlap(display) > 0 else { return nil }
            guard settable(window, kAXSizeAttribute) else {
                let clear = clearOfDock(current, on: display) == current.origin
                return clear ? nil : Job(window: window, current: current, target: nil, display: display)
            }
            let new = target(for: start, on: display, from: old?.first { $0.full == display.full })
            if near(new, current) { return nil }
            // At its minimum height and already lifted clear of the Dock.
            if current.height > new.height, abs(current.maxY - new.maxY) <= 1,
               abs(current.minX - new.minX) <= 1, abs(current.width - new.width) <= 1 { return nil }
            return Job(window: window, current: current, target: new, display: display)
        }

        private func run(_ job: Job) {
            let window = job.window
            if let new = job.target {
                let moves = new.origin != job.current.origin
                if !moves || settable(window, kAXPositionAttribute) {
                    // Shrink before moving, so the window never hangs off screen.
                    let small = CGSize(width: min(new.width, job.current.width), height: min(new.height, job.current.height))
                    if moves {
                        if small != job.current.size { resize(window, to: small) }
                        move(window, to: new.origin)
                    }
                    resize(window, to: new.size)
                    if moves, !isAt(new.origin, window) {
                        usleep(300_000)
                        move(window, to: new.origin)
                        usleep(300_000)
                        // Never keep the smaller size without the move, or each
                        // attempt would shrink the window further.
                        if !isAt(new.origin, window) { resize(window, to: job.current.size) }
                    }
                }
            }
            // Fixed-size windows, or ones at their minimum size, may still reach
            // under the Dock. Slide those clear of it.
            if let now = frame(window) {
                let clear = clearOfDock(now, on: job.display)
                if clear != now.origin { move(window, to: clear) }
            }
        }

        private func isAt(_ origin: CGPoint, _ window: AXUIElement) -> Bool {
            guard let now = frame(window) else { return false }
            return abs(now.minX - origin.x) <= 1 && abs(now.minY - origin.y) <= 1
        }
    }

    /// Where to put a window that can't shrink so the Dock doesn't cover it.
    static func clearOfDock(_ window: CGRect, on display: Display) -> CGPoint {
        let usable = display.usable, full = display.full
        var origin = window.origin
        if window.maxY > usable.maxY + 1 { origin.y = max(usable.minY, usable.maxY - window.height) }
        if usable.maxX < full.maxX, window.maxX > usable.maxX + 1 { origin.x = max(usable.minX, usable.maxX - window.width) }
        if usable.minX > full.minX, window.minX < usable.minX - 1 { origin.x = usable.minX }
        return origin
    }

    private static func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 1 && abs(a.minY - b.minY) < 1 && abs(a.width - b.width) < 1 && abs(a.height - b.height) < 1
    }

    private static func settable(_ window: AXUIElement, _ attribute: String) -> Bool {
        var result = DarwinBoolean(false)
        AXUIElementIsAttributeSettable(window, attribute as CFString, &result)
        return result.boolValue
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        AXUIElementCopyAttributeValue(element, attribute as CFString, &result)
        return result
    }

    static func frame(_ window: AXUIElement) -> CGRect? {
        guard let position = value(window, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let extent = value(window, kAXSizeAttribute), CFGetTypeID(extent) == AXValueGetTypeID()
        else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(position as! AXValue, .cgPoint, &origin)
        AXValueGetValue(extent as! AXValue, .cgSize, &size)
        return CGRect(origin: origin, size: size)
    }

    private static func resize(_ window: AXUIElement, to size: CGSize) {
        var size = size
        if let value = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value)
        }
    }

    private static func move(_ window: AXUIElement, to point: CGPoint) {
        var point = point
        if let value = AXValueCreate(.cgPoint, &point) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
        }
    }
}
