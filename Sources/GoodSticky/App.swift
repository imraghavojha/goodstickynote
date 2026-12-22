import AppKit
import Carbon.HIToolbox
import ServiceManagement

final class HotKeyManager {
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var localMonitor: Any?
    private var currentPreferences: Preferences?
    private var suspended = false
    private(set) var isRegistered = false
    init() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { AppDelegate.shared.createNote() }
            return noErr
        }, 1, &eventType, nil, &handler)
        // App-local events also cover nonactivating panels and direct accessibility input.
        // Carbon consumes matching physical global events before they reach this monitor.
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, !self.suspended, let preferences = self.currentPreferences,
                  UInt32(event.keyCode) == preferences.keyCode,
                  Self.carbonFlags(event.modifierFlags) == preferences.modifiers else { return event }
            if !event.isARepeat { DispatchQueue.main.async { AppDelegate.shared.createNote() } }
            return nil
        }
    }
    func suspend() {
        suspended = true
        if let hotKey { UnregisterEventHotKey(hotKey); self.hotKey = nil }
    }
    @discardableResult func register(_ preferences: Preferences) -> Bool {
        if let hotKey { UnregisterEventHotKey(hotKey); self.hotKey = nil }
        currentPreferences = preferences; suspended = false
        let id = EventHotKeyID(signature: OSType(0x4753544B), id: 1)
        isRegistered = RegisterEventHotKey(preferences.keyCode, preferences.modifiers, id, GetApplicationEventTarget(), 0, &hotKey) == noErr
        return isRegistered
    }
    static func carbonFlags(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var result: UInt32 = 0
        if flags.contains(.control) { result |= UInt32(controlKey) }
        if flags.contains(.option) { result |= UInt32(optionKey) }
        if flags.contains(.command) { result |= UInt32(cmdKey) }
        if flags.contains(.shift) { result |= UInt32(shiftKey) }
        return result
    }
    static func display(_ preferences: Preferences) -> String {
        var prefix = ""
        if preferences.modifiers & UInt32(controlKey) != 0 { prefix += "⌃" }
        if preferences.modifiers & UInt32(optionKey) != 0 { prefix += "⌥" }
        if preferences.modifiers & UInt32(shiftKey) != 0 { prefix += "⇧" }
        if preferences.modifiers & UInt32(cmdKey) != 0 { prefix += "⌘" }
        let keys: [UInt32: String] = [0:"A",1:"S",2:"D",3:"F",4:"H",5:"G",6:"Z",7:"X",8:"C",9:"V",11:"B",12:"Q",13:"W",14:"E",15:"R",16:"Y",17:"T",18:"1",19:"2",20:"3",21:"4",22:"6",23:"5",24:"=",25:"9",26:"7",27:"−",28:"8",29:"0",30:"]",31:"O",32:"U",33:"[",34:"I",35:"P",36:"↩",37:"L",38:"J",39:"'",40:"K",41:";",42:"\\",43:",",44:"/",45:"N",46:"M",47:".",48:"⇥",49:"Space",50:"`",51:"⌫",123:"←",124:"→",125:"↓",126:"↑"]
        return prefix + (keys[preferences.keyCode] ?? "Key \(preferences.keyCode)")
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    static var shared: AppDelegate!
    let store = NoteStore.shared
    let hotKey = HotKeyManager()
    var statusItem: NSStatusItem!
    var library: LibraryController?
    /// When the list last closed: the click on the icon that closed it must not open it again.
    var libraryClosed = Date.distantPast
    var preferences: PreferencesController?
    var widgets: [String: WidgetController] = [:]
    private var refreshing = false
    var waitingToQuit = false
    private var outsideClickMonitor: Any?
    private var snoozeTimer: Timer?
    private var scheduledWake: Date?
    var quitProgress: ImportWaitController?
    var replyToTermination: (Bool) -> Void = { NSApp.reply(toApplicationShouldTerminate: $0) }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        NSApp.setActivationPolicy(.accessory)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(showNotesRequested), name: Notification.Name("app.goodsticky.showNotes"), object: store.directory.path)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = Self.statusIcon
        statusItem.button?.toolTip = "GoodSticky — click for notes, right-click for more"
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusClicked(_:))
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        store.onImportsFinished = { [weak self] in
            guard let self, self.waitingToQuit else { return }
            self.waitingToQuit = false
            self.quitProgress?.close(); self.quitProgress = nil
            self.replyToTermination(self.saveBeforeQuit())
        }
        store.onError = { message in
            let alert = NSAlert(); alert.messageText = "Your notes need attention"; alert.informativeText = message; alert.runModal()
        }
        if CommandLine.arguments.contains("--enable-login") {
            do {
                if SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval { try SMAppService.mainApp.unregister() }
                try SMAppService.mainApp.register()
                if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            } catch { store.onError?("Couldn’t enable Open at login: \(error.localizedDescription)") }
        }
        if !hotKey.register(store.preferences) { NSLog("GoodSticky: global shortcut unavailable") }
        let firstLaunch = !FileManager.default.fileExists(atPath: store.directory.appendingPathComponent("notes.json").path) && !store.loadFailed
        #if GOODSTICKY_TESTING
        if CommandLine.arguments.contains("--smoke-test") { seedWelcomeNotes() }
        else if firstLaunch { store.add() }
        #else
        if firstLaunch { store.add() }
        #endif
        if store.preferences.desktopLayoutVersion != 2 {
            for id in store.notes.filter({ $0.width == 310 && $0.height == 320 }).map(\.id) {
                store.update(id, notify: false) { $0.width = 220; $0.height = 180 }
            }
            store.preferences.desktopLayoutVersion = 2; store.save()
        }
        // Blank notes hidden by an earlier version are cleared before anything is shown.
        if store.discardBlankHidden() { store.save() }
        // Snoozes that ended while GoodSticky wasn't running come back at launch.
        store.wakeSnoozed()
        store.onChange = { [weak self] in self?.synchronize(); self?.scheduleSnoozeWake() }
        synchronize()
        scheduleSnoozeWake()
        // A sleeping Mac delays timers, and clock changes move wall-clock deadlines.
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(snoozeClockChanged), name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(snoozeClockChanged), name: .NSSystemClockDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        if store.loadFailed || CommandLine.arguments.contains("--show-library") { showLibrary() }
        if CommandLine.arguments.contains("--show-preferences") { showPreferences() }
        if store.loadFailed {
            let alert = NSAlert(); alert.messageText = "Your library couldn’t be opened"; alert.informativeText = "Your original notes have been left untouched at \(store.directory.path). Quit GoodSticky and restore notes.json from a backup before adding notes."; alert.runModal()
        }
        #if GOODSTICKY_TESTING
        if CommandLine.arguments.contains("--smoke-test") {
            showLibrary()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.runSmokeTest() }
        }
        #endif
    }
    /// A drawn template icon (a note with lines). An SF Symbol here loads and keeps
    /// the CoreSVG parse tree resident for the life of the app.
    static let statusIcon: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.set()
            let page = NSBezierPath(roundedRect: NSRect(x: 2.75, y: 2.75, width: 12.5, height: 12.5), xRadius: 2.6, yRadius: 2.6)
            page.lineWidth = 1.5; page.stroke()
            for (y, width) in [(11.0, 7.0), (8.25, 7.0), (5.5, 4.5)] {
                let line = NSBezierPath(); line.lineWidth = 1.4; line.lineCapStyle = .round
                line.move(to: NSPoint(x: 5.5, y: y)); line.line(to: NSPoint(x: 5.5 + width, y: y)); line.stroke()
            }
            return true
        }
        image.isTemplate = true; image.accessibilityDescription = "GoodSticky"
        return image
    }()
    @objc func showNotesRequested() { showLibrary() }
    /// Built on demand so it always reflects the current shortcut and note counts.
    func makeStatusMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ symbolName: String, enabled: Bool = true, _ action: @escaping () -> Void) -> NSMenuItem {
            let item = ClosureMenuItem(title, action: action); item.image = symbol(symbolName, size: 13, weight: .regular)
            item.isEnabled = enabled; if !enabled { item.target = nil; item.action = nil }
            menu.addItem(item); return item
        }
        let new = add("New Note", "square.and.pencil") { [weak self] in self?.createNote() }
        let shortcut = HotKeyManager.display(store.preferences)
        let attributed = NSMutableAttributedString(string: "New Note")
        attributed.append(NSAttributedString(string: "   " + shortcut, attributes: [.foregroundColor: NSColor.tertiaryLabelColor, .font: NSFont.menuFont(ofSize: 0)]))
        new.attributedTitle = attributed
        _ = add("All Notes…", "list.bullet.rectangle") { [weak self] in self?.showLibrary() }
        menu.addItem(.separator())
        let visible = store.notes.filter { !$0.hidden }.count, hidden = store.notes.count - visible
        _ = add("Bring Notes Forward", "square.stack.3d.up", enabled: visible > 0) { [weak self] in self?.bringAllForward() }
        _ = add(hidden > 0 ? "Show All Notes (\(hidden) hidden)" : "Show All Notes", "eye", enabled: hidden > 0) { [weak self] in
            guard let self else { return }
            self.store.updateMany(self.store.notes.map(\.id)) { $0.hidden = false }
        }
        _ = add("Hide All Notes", "eye.slash", enabled: visible > 0) { [weak self] in
            guard let self else { return }
            self.store.updateMany(self.store.notes.map(\.id)) { $0.hidden = true }
        }
        menu.addItem(.separator())
        let settings = add("Settings…", "gearshape") { [weak self] in self?.showPreferences() }; settings.keyEquivalent = ","
        menu.addItem(.separator())
        let quit = add("Quit GoodSticky", "power") { NSApp.terminate(nil) }; quit.keyEquivalent = "q"
        return menu
    }
    @objc func statusClicked(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.option) == true {
            makeStatusMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY - 4), in: sender)
        } else if library?.window?.isVisible == true { library?.close() }
        else if Date().timeIntervalSince(libraryClosed) > 0.4 { showLibrary() }
    }
    func synchronize() {
        guard !refreshing else { return }; refreshing = true
        defer { refreshing = false }
        let groups = Dictionary(grouping: store.notes.filter { !$0.hidden }) { $0.stackID?.uuidString ?? $0.id.uuidString }
        var available = widgets
        var next: [String: WidgetController] = [:]
        let activeOwners = Dictionary(widgets.map { ($0.value.activeID, $0.key) }, uniquingKeysWith: { first, _ in first })
        let activeIDs = Set(activeOwners.keys)
        let ordered = groups.sorted { lhs, rhs in
            let left = Set(lhs.value.map(\.id)), right = Set(rhs.value.map(\.id))
            let leftOwnsActive = !left.isDisjoint(with: activeIDs)
            let rightOwnsActive = !right.isDisjoint(with: activeIDs)
            return leftOwnsActive != rightOwnsActive ? leftOwnsActive : lhs.key < rhs.key
        }
        for (key, notes) in ordered {
            let ids = notes.map(\.id)
            let reusableKey = available[key] != nil ? key : ids.compactMap { activeOwners[$0] }.first(where: { available[$0] != nil })
            if let reusableKey, let existing = available.removeValue(forKey: reusableKey) {
                if existing.ids != ids { existing.updateMembers(ids) }
                existing.refresh(using: notes.first { $0.id == existing.activeID }); next[key] = existing
            } else {
                let widget = WidgetController(ids: ids); next[key] = widget; widget.show()
            }
        }
        widgets = next
        for obsolete in available.values { obsolete.dismiss() }
        if library?.window?.isVisible == true { library?.refresh() }
    }
    func closeFrontmost() {
        if let widget = widgets.values.first(where: { $0.window === NSApp.keyWindow }) {
            store.update(widget.activeID) { $0.hidden = true }
        } else { NSApp.keyWindow?.performClose(nil) }
    }
    func createNote() {
        guard !store.loadFailed else { return }
        library?.close()
        let note = store.add()
        widgets[note.id.uuidString]?.show(focus: true)
    }
    func reveal(_ id: UUID) {
        guard let note = store.note(id) else { return }
        store.update(id) { $0.hidden = false }
        let key = note.stackID?.uuidString ?? id.uuidString
        if let widget = widgets[key] { widget.activeID = id; widget.refresh(); widget.show(focus: true) }
    }
    func bringAllForward() { bringForward(Array(widgets.values)) }
    /// Raises notes above other apps until the next click elsewhere.
    func bringForward(_ targets: [WidgetController]) {
        if outsideClickMonitor == nil {
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.returnNotesToDesktop() }
        }
        for widget in targets { widget.bringForward() }
    }
    /// One timer, armed for the earliest snooze only. Woken notes come forward so they are seen.
    func scheduleSnoozeWake() {
        let woken = store.wakeSnoozed()
        if !woken.isEmpty {
            let targets = widgets.values.filter { widget in
                guard let id = widget.ids.first(where: woken.contains) else { return false }
                if widget.activeID != id { widget.activeID = id; widget.refresh() }
                return true
            }
            bringForward(targets)
        }
        let next = store.nextSnoozeWake
        guard next != scheduledWake else { return }
        snoozeTimer?.invalidate(); snoozeTimer = nil; scheduledWake = next
        guard let next else { return }
        let timer = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in self?.scheduledWake = nil; self?.scheduleSnoozeWake() }
        timer.tolerance = 2
        RunLoop.main.add(timer, forMode: .common); snoozeTimer = timer
    }
    @objc func snoozeClockChanged() { scheduledWake = nil; scheduleSnoozeWake() }
    @objc func screensChanged() { widgets.values.forEach { $0.screensChanged() } }
    /// Swiping past the last note: a fresh page joins the stack (or starts one) and takes focus.
    func appendNote(to widget: WidgetController) {
        guard !store.loadFailed, let current = widget.note else { return }
        let stackID = current.stackID ?? UUID()
        if current.stackID == nil { store.updateMany(widget.ids, notify: false) { $0.stackID = stackID } }
        var note = StickyNote()
        note.themeID = current.themeID; note.opacity = current.opacity; note.pinned = current.pinned; note.dock = current.dock
        note.x = current.x; note.y = current.y; note.width = current.width; note.height = current.height
        note.stackID = stackID
        store.insert(note)
        synchronize()
        guard let stack = widgets[stackID.uuidString] else { return }
        stack.select(note.id, direction: 1)
        stack.show(focus: true)
    }
    func returnNotesToDesktop() {
        if let monitor = outsideClickMonitor { NSEvent.removeMonitor(monitor); outsideClickMonitor = nil }
        for widget in widgets.values { widget.returnToDesktop() }
    }
    func showLibrary() {
        returnNotesToDesktop()
        if library == nil { library = LibraryController() }
        library?.present(under: statusItem.button.flatMap { button in button.window?.convertToScreen(button.convert(button.bounds, to: nil)) })
    }
    func showPreferences() {
        returnNotesToDesktop()
        if preferences == nil { preferences = PreferencesController() }
        preferences?.window?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }
    func stack(_ id: UUID, with otherID: UUID) {
        guard let note = store.note(id), let other = store.note(otherID) else { return }
        let stackID = other.stackID ?? UUID()
        let ids = store.notes.filter { $0.id == id || $0.id == otherID || (note.stackID != nil && $0.stackID == note.stackID) || (other.stackID != nil && $0.stackID == other.stackID) }.map(\.id)
        store.updateMany(ids, notify: false) { $0.stackID = stackID; $0.x = other.x; $0.y = other.y; $0.width = other.width; $0.height = other.height; $0.pinned = other.pinned; $0.dock = other.dock }
        synchronize()
        widgets[stackID.uuidString]?.activeID = id; widgets[stackID.uuidString]?.refresh()
        widgets[stackID.uuidString]?.show(focus: true)
    }
    func setPinned(_ id: UUID, pinned: Bool) {
        guard let note = store.note(id) else { return }
        let ids = store.notes.filter { $0.id == id || (note.stackID != nil && $0.stackID == note.stackID) }.map(\.id)
        store.updateMany(ids) { $0.pinned = pinned }
    }
    func unstack(_ id: UUID) {
        guard let note = store.note(id) else { return }
        // A note taken out of a side-note stack lands on the desktop beside the edge.
        store.update(id, notify: false) { $0.stackID = nil; $0.x += note.dockEdge == .right ? -$0.width - 24 : note.dockEdge == .left ? $0.width + 24 : 24; $0.y -= 24; $0.dock = nil }
        if let stack = note.stackID {
            let remaining = store.notes.filter { $0.stackID == stack }
            if remaining.count == 1 { store.update(remaining[0].id, notify: false) { $0.stackID = nil } }
        }
        synchronize(); widgets[id.uuidString]?.show(focus: true)
    }
    /// Hidden and blank notes delete immediately; only a visible note with content asks first.
    func confirmDelete(_ id: UUID) {
        guard let note = store.note(id) else { return }
        if note.hidden || note.isBlank { store.delete(id); return }
        let alert = NSAlert(); alert.messageText = "Delete “\(String(note.title.prefix(45)))”?"
        alert.informativeText = "This permanently removes the note and its local attachments. You can hide a note to keep it for later."
        alert.addButton(withTitle: "Keep note"); alert.addButton(withTitle: "Delete")
        if alert.runModal() == .alertSecondButtonReturn { store.delete(id) }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { showLibrary(); return true }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if store.pendingImports > 0 {
            waitingToQuit = true
            if quitProgress == nil { quitProgress = ImportWaitController { [weak self] in self?.cancelPendingQuit() } }
            quitProgress?.showWindow(nil); quitProgress?.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return .terminateLater
        }
        return saveBeforeQuit() ? .terminateNow : .terminateCancel
    }
    func cancelPendingQuit() {
        guard waitingToQuit else { return }
        waitingToQuit = false; quitProgress?.close(); quitProgress = nil
        replyToTermination(false)
    }
    func saveBeforeQuit() -> Bool {
        do { try store.flush(); return true }
        catch {
            let alert = NSAlert()
            alert.messageText = "Couldn’t save notes"
            alert.informativeText = "Your changes are still open. Check the disk space and permissions for \(store.directory.path), then try quitting again.\n\n\(error.localizedDescription)"
            alert.addButton(withTitle: "Keep open")
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            return false
        }
    }
    func applicationDidResignActive(_ notification: Notification) { returnNotesToDesktop() }
    #if GOODSTICKY_TESTING
    func applicationWillTerminate(_ notification: Notification) {
        if CommandLine.arguments.contains("--smoke-test") { try? FileManager.default.removeItem(at: store.directory) }
    }
    #endif
}
