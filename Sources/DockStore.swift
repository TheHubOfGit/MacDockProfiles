import AppKit

/// The parts of the Dock's preferences that make up a profile.
struct DockState {
    /// Dock settings saved with each profile, and what macOS assumes when one
    /// is unset ("" where that isn't a fixed value).
    static let settings: KeyValuePairs = [
        "orientation": "bottom",            // position on screen
        "tilesize": "48",                   // size
        "magnification": "0",
        "largesize": "",                    // magnified size
        "mineffect": "genie",
        "minimize-to-application": "0",
        "autohide": "0",
        "autohide-delay": "",
        "autohide-time-modifier": "",
        "launchanim": "1",
        "no-bouncing": "0",
        "show-process-indicators": "1",
        "show-recents": "1",
        "showhidden": "0",
        "static-only": "0",
        "scroll-to-open": "0",
        "mouse-over-hilite-stack": "0",
    ]
    static let keys = ["persistent-apps", "persistent-others"] + settings.map(\.key)
    private static var domain: CFString { "com.apple.dock" as CFString }

    /// Raw preference values. They are kept untouched so aliases, spacers and
    /// folder view options survive a round trip.
    let values: [String: Any]

    var apps: [[String: Any]] { values["persistent-apps"] as? [[String: Any]] ?? [] }
    var others: [[String: Any]] { values["persistent-others"] as? [[String: Any]] ?? [] }

    static func current() throws -> DockState {
        CFPreferencesAppSynchronize(domain)
        let copied = CFPreferencesCopyMultiple(
            keys as CFArray, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        guard let values = copied as? [String: Any], values["persistent-apps"] is [Any] else {
            throw DockError("The Dock's current layout couldn't be read.")
        }
        return DockState(values: values)
    }

    /// Writes this layout and restarts the Dock, which only reads it at launch.
    /// Cancelling before the restart leaves the layout unwritten.
    @MainActor func apply() async throws {
        if (values["autohide"] as? NSNumber)?.boolValue == true { await Self.hideRunningDock() }
        try Task.checkCancellation()
        let missing = Self.keys.filter { values[$0] == nil }
        CFPreferencesSetMultiple(
            values as CFDictionary, missing as CFArray,
            Self.domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        guard CFPreferencesAppSynchronize(Self.domain) else {
            throw DockError("The Dock's layout couldn't be written.")
        }
        for dock in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock") {
            kill(dock.processIdentifier, SIGTERM)
        }
    }

    /// A Dock that starts up hidden can leave its predecessor's screen space
    /// reserved for many seconds, which stops windows from growing into it.
    /// Hiding the running Dock first releases the space at once. This is a
    /// private system function; without it, that space is just freed later.
    @MainActor private static func hideRunningDock() async {
        let everyImage = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        guard let symbol = dlsym(everyImage, "CoreDockSetAutoHideEnabled") else { return }
        let setAutoHide = unsafeBitCast(symbol, to: (@convention(c) (UInt8) -> Void).self)
        // Restarting before the Dock has acted on this would undo the effect.
        // Asked again every 0.1 s, as a Dock that is still starting misses it.
        for attempt in 0..<100 where dockTakesSpace && !Task.isCancelled {
            if attempt % 10 == 0 { setAutoHide(1) }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @MainActor private static var dockTakesSpace: Bool {
        NSScreen.screens.contains {
            $0.visibleFrame.minY > $0.frame.minY || $0.visibleFrame.minX > $0.frame.minX
                || $0.visibleFrame.maxX < $0.frame.maxX
        }
    }

    /// True when both look the same to the user. The Dock rewrites bookkeeping
    /// fields (dates, bookmarks) by itself, so raw values can't be compared.
    func matches(_ other: DockState) -> Bool { signature == other.signature }

    private var signature: [String] {
        Self.settings.map { key, fallback in
            switch values[key] {
            case let number as NSNumber: String(format: "%g", number.doubleValue)
            case let text as String: text
            default: fallback
            }
        } + apps.map(Self.describe) + ["|"] + others.map(Self.describe)
    }

    private static func describe(_ tile: [String: Any]) -> String {
        let type = tile["tile-type"] as? String ?? ""
        let data = tile["tile-data"] as? [String: Any] ?? [:]
        let file = (data["file-data"] ?? data["url"]) as? [String: Any]
        let location = file?["_CFURLString"] as? String ?? ""
        let path = URL(string: location).map { $0.isFileURL ? $0.path : $0.absoluteString } ?? location
        let view = ["arrangement", "displayas", "showas"].map { "\(data[$0] as? Int ?? 0)" }
        let label = path.isEmpty ? data["file-label"] as? String ?? "" : ""
        return ([type, path, label] + view).joined(separator: "\t")
    }

    var summary: String {
        let appCount = apps.filter { ($0["tile-type"] as? String)?.contains("spacer") != true }.count
        let otherCount = others.filter { ($0["tile-type"] as? String)?.contains("spacer") != true }.count
        return "\(appCount) app\(appCount == 1 ? "" : "s"), \(otherCount) folder\(otherCount == 1 ? "" : "s") or files"
    }
}

struct DockError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct Profile {
    let id: String
    var name: String
    let created: Date
    var state: DockState
}

/// Profiles on disk, one property list each.
final class ProfileStore {
    let folder: URL
    private let defaults: UserDefaults
    private(set) var profiles: [Profile] = []

    var activeID: String? {
        get { defaults.string(forKey: "activeProfile") }
        set { defaults.set(newValue, forKey: "activeProfile") }
    }
    var active: Profile? { profiles.first { $0.id == activeID } }

    init(folder: URL, defaults: UserDefaults) throws {
        self.folder = folder
        self.defaults = defaults
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        profiles = files.filter { $0.pathExtension == "plist" }.compactMap(Self.load)
            .sorted { $0.created < $1.created }
        // First launch: whatever the Dock looks like now is the default.
        if !files.contains(where: { $0.pathExtension == "plist" }) {
            activeID = try add(name: "Default", state: .current()).id
        }
    }

    func named(_ name: String) -> Profile? {
        profiles.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
    }

    @discardableResult
    func add(name: String, state: DockState) throws -> Profile {
        let profile = Profile(id: UUID().uuidString, name: name, created: Date(), state: state)
        try write(profile)
        profiles.append(profile)
        return profile
    }

    func update(_ id: String, name: String? = nil, state: DockState? = nil) throws {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        var profile = profiles[index]
        if let name { profile.name = name }
        if let state { profile.state = state }
        try write(profile)
        profiles[index] = profile
    }

    func trash(_ id: String) throws {
        try FileManager.default.trashItem(at: url(id), resultingItemURL: nil)
        profiles.removeAll { $0.id == id }
        if activeID == id { activeID = nil }
    }

    private func url(_ id: String) -> URL { folder.appendingPathComponent("\(id).plist") }

    private func write(_ profile: Profile) throws {
        let plist: [String: Any] = [
            "name": profile.name, "created": profile.created, "dock": profile.state.values,
        ]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
            .write(to: url(profile.id), options: .atomic)
    }

    private static func load(_ file: URL) -> Profile? {
        guard let data = try? Data(contentsOf: file),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let name = plist["name"] as? String,
              let created = plist["created"] as? Date,
              let dock = plist["dock"] as? [String: Any], dock["persistent-apps"] is [Any]
        else {
            NSLog("Skipping unreadable profile %@", file.lastPathComponent)
            return nil
        }
        return Profile(id: file.deletingPathExtension().lastPathComponent,
                       name: name, created: created, state: DockState(values: dock))
    }
}
