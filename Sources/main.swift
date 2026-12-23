import AppKit
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var store: ProfileStore!
    private var fitting = WindowFitter.Session()
    private var pendingSwitch: Task<Void, Error>?
    private let menu = NSMenu()
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

    private static let autoFitKey = "fitWindowsAfterSwitching"
    private static let askedKey = "askedForAccessibility"

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: [Self.autoFitKey: true])
        do {
            let support = URL.applicationSupportDirectory.appendingPathComponent("Dock Profiles")
            store = try ProfileStore(folder: support, defaults: .standard)
        } catch {
            show(error)
            NSApp.terminate(nil)
            return
        }
        statusItem.button?.image = NSImage(
            systemSymbolName: "dock.rectangle", accessibilityDescription: "Dock Profiles")
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        installEditMenu()
    }

    /// Opening the app again (Spotlight, Finder, Dock) shows the menu at the
    /// pointer, in case the menu bar icon is hidden behind the notch.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        return false
    }

    // MARK: Menu, rebuilt each time it opens

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let current = try? DockState.current()
        let active = store.active
        let edited = if let active, let current { !active.state.matches(current) } else { false }

        menu.addItem(.sectionHeader(title: "Switch To"))
        for (index, profile) in store.profiles.enumerated() {
            let isActive = profile.id == active?.id
            let item = add(isActive && edited ? "\(profile.name) (changed)" : profile.name,
                           #selector(switchProfile), to: menu, id: profile.id,
                           key: index < 9 ? "\(index + 1)" : "")
            item.subtitle = profile.state.summary
            item.state = isActive ? (edited ? .mixed : .on) : .off
        }

        menu.addItem(.sectionHeader(title: "Save Current Dock"))
        if let active {
            add(edited ? "Update “\(active.name)”" : "“\(active.name)” Is Up to Date",
                #selector(updateActive), to: menu, key: "s").isEnabled = edited
        }
        add("Save as New Profile…", #selector(saveNew), to: menu, key: "n")
        let others = store.profiles.filter { $0.id != active?.id }
        if !others.isEmpty { addSubmenu("Overwrite", others, #selector(overwrite)) }

        menu.addItem(.separator())
        add("Fit Windows to Dock", #selector(fitWindows), to: menu, key: "f")
        let autoFit = add("Fit Windows After Switching", #selector(toggleAutoFit), to: menu)
        autoFit.state = UserDefaults.standard.bool(forKey: Self.autoFitKey) ? .on : .off
        if autoFit.state == .on, !WindowFitter.hasPermission(prompt: false) {
            autoFit.subtitle = "Needs Accessibility permission"
        }

        menu.addItem(.separator())
        if !store.profiles.isEmpty {
            addSubmenu("Rename", store.profiles, #selector(rename))
            addSubmenu("Delete", store.profiles, #selector(remove))
        }
        add("Open at Login", #selector(toggleLogin), to: menu).state =
            SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Dock Profiles", action: #selector(NSApplication.terminate), keyEquivalent: "q")
    }

    @discardableResult
    private func add(_ title: String, _ action: Selector, to menu: NSMenu,
                     id: String? = nil, key: String = "") -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        item.target = self
        item.representedObject = id
        return item
    }

    private func addSubmenu(_ title: String, _ profiles: [Profile], _ action: Selector) {
        let submenu = NSMenu()
        for profile in profiles { add("\(profile.name)…", action, to: submenu, id: profile.id) }
        menu.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = submenu
    }

    private func profile(for item: NSMenuItem) -> Profile? {
        store.profiles.first { $0.id == item.representedObject as? String }
    }

    // MARK: Actions

    @objc private func switchProfile(_ item: NSMenuItem) {
        guard let target = profile(for: item) else { return }
        attempt {
            let current = try DockState.current()
            if target.state.matches(current) {
                store.activeID = target.id
                return
            }
            guard try keepChanges(current, switchingTo: target) else { return }
            let displays = WindowFitter.displays()
            if let active = store.active, active.state.matches(current), pendingSwitch == nil {
                knownLayouts[active.id] = displays
            }
            // Switching again before the last switch settled continues its session,
            // because the windows and Dock may be halfway.
            if pendingSwitch == nil { fitting = WindowFitter.Session(from: displays) }
            pendingSwitch?.cancel()
            pendingSwitch = Task {
                do {
                    try await target.state.apply()
                    store.activeID = target.id
                    try await fitAfterSwitch(to: target.id)
                    pendingSwitch = nil
                } catch is CancellationError {
                    // A newer switch took over.
                } catch {
                    pendingSwitch = nil
                    show(error)
                }
            }
        }
    }

    /// Makes sure switching never silently loses an unsaved arrangement.
    /// Returns false if the user cancelled.
    private func keepChanges(_ current: DockState, switchingTo target: Profile) throws -> Bool {
        if store.profiles.contains(where: { $0.state.matches(current) }) { return true }

        if let active = store.active, active.id == target.id {
            return ask("Go back to the saved “\(target.name)” Dock?",
                       "Changes made since you last saved it will be lost.",
                       ["Go Back", "Cancel"]) == 0
        }
        if let active = store.active {
            switch ask("Save changes to “\(active.name)” before switching?",
                       "The Dock has changed since this profile was last saved.",
                       ["Save and Switch", "Cancel", "Switch Without Saving"]) {
            case 0: try store.update(active.id, state: current); return true
            case 2: return true
            default: return false
            }
        }
        switch ask("Save the current Dock before switching?",
                   "It isn't saved in any profile.",
                   ["Save as New…", "Cancel", "Switch Without Saving"]) {
        case 0: return try saveAsNew(current)
        case 2: return true
        default: return false
        }
    }

    @objc private func updateActive() {
        guard let active = store.active else { return }
        attempt { try store.update(active.id, state: .current()) }
    }

    @objc private func saveNew() {
        attempt { _ = try saveAsNew(.current()) }
    }

    private func saveAsNew(_ state: DockState) throws -> Bool {
        guard let name = askName("Save the current Dock as a new profile", button: "Save") else { return false }
        if let existing = store.named(name) {
            guard confirmOverwrite(existing) else { return false }
            try store.update(existing.id, state: state)
            store.activeID = existing.id
        } else {
            store.activeID = try store.add(name: name, state: state).id
        }
        return true
    }

    @objc private func overwrite(_ item: NSMenuItem) {
        guard let target = profile(for: item), confirmOverwrite(target) else { return }
        attempt {
            try store.update(target.id, state: .current())
            store.activeID = target.id
        }
    }

    private func confirmOverwrite(_ profile: Profile) -> Bool {
        ask("Overwrite “\(profile.name)” with the current Dock?",
            "The layout saved in this profile will be replaced.", ["Overwrite", "Cancel"]) == 0
    }

    @objc private func rename(_ item: NSMenuItem) {
        guard let target = profile(for: item),
              let name = askName("Rename “\(target.name)”", button: "Rename", initial: target.name) else { return }
        attempt {
            if let existing = store.named(name), existing.id != target.id {
                throw DockError("There is already a profile named “\(existing.name)”.")
            }
            try store.update(target.id, name: name)
        }
    }

    @objc private func remove(_ item: NSMenuItem) {
        guard let target = profile(for: item),
              ask("Delete “\(target.name)”?", "The profile moves to the Trash. Your Dock stays as it is.",
                  ["Delete", "Cancel"]) == 0 else { return }
        attempt { try store.trash(target.id) }
    }

    @objc private func fitWindows() {
        guard WindowFitter.hasPermission(prompt: true) else { return } // macOS shows its own prompt
        WindowFitter.Session().fit(WindowFitter.openApps(), to: WindowFitter.displays())
    }

    /// The space each profile's Dock took last time, by profile ID.
    private var knownLayouts: [String: [WindowFitter.Display]] {
        get {
            UserDefaults.standard.data(forKey: "knownLayouts")
                .flatMap { try? JSONDecoder().decode([String: [WindowFitter.Display]].self, from: $0) } ?? [:]
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "knownLayouts") }
    }

    private func fitAfterSwitch(to id: String) async throws {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: Self.autoFitKey) else { return }
        // Prompt on the first switch only. After that the menu shows a note.
        let prompt = !defaults.bool(forKey: Self.askedKey)
        defaults.set(true, forKey: Self.askedKey)
        guard WindowFitter.hasPermission(prompt: prompt) else { return }
        let guess = knownLayouts[id]
        let final = try await fitting.follow(WindowFitter.openApps(), guess: guess)
        if final != guess { knownLayouts[id] = final }
    }

    @objc private func toggleAutoFit() {
        let on = !UserDefaults.standard.bool(forKey: Self.autoFitKey)
        UserDefaults.standard.set(on, forKey: Self.autoFitKey)
        if on { _ = WindowFitter.hasPermission(prompt: true) }
    }

    @objc private func toggleLogin() {
        attempt {
            let service = SMAppService.mainApp
            if service.status == .enabled { try service.unregister() } else { try service.register() }
            if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        }
    }

    // MARK: Dialogs

    private func attempt(_ work: () throws -> Void) {
        do { try work() } catch { show(error) }
    }

    private func show(_ error: Error) {
        NSApp.activate(ignoringOtherApps: true)
        NSAlert(error: error).runModal()
    }

    /// Returns the index of the clicked button.
    private func ask(_ title: String, _ detail: String, _ buttons: [String], accessory: NSView? = nil) -> Int {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        buttons.forEach { alert.addButton(withTitle: $0) }
        alert.accessoryView = accessory
        alert.window.initialFirstResponder = accessory
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }

    private func askName(_ title: String, button: String, initial: String = "") -> String? {
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 230, height: 24))
        field.stringValue = initial
        field.placeholderString = "Profile name"
        while ask(title, "", [button, "Cancel"], accessory: field) == 0 {
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { return name }
            NSSound.beep()
        }
        return nil
    }

    /// Without this, copy and paste shortcuts don't work in the name field.
    private func installEditMenu() {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll), keyEquivalent: "a")
        let main = NSMenu()
        main.addItem(NSMenuItem())
        main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
        NSApp.mainMenu = main
    }
}

let delegate = AppDelegate()
NSApplication.shared.delegate = delegate
NSApplication.shared.setActivationPolicy(.accessory)
NSApplication.shared.run()
