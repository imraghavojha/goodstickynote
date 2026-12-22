import AppKit

enum AttachmentImportError: LocalizedError {
    case notRegularFile
    var errorDescription: String? { "Choose a regular file instead of a folder or Finder alias." }
}

final class NoteStore {
    static let shared = NoteStore()
    var notes: [StickyNote] = []
    var preferences = Preferences()
    var onChange: (() -> Void)?
    var onImportsFinished: (() -> Void)?
    private(set) var pendingImports = 0
    var onError: ((String) -> Void)?
    let directory: URL
    private var histories: [UUID: NoteHistory] = [:]
    private var saveTimer: Timer?
    private var firstUnsaved = Date.distantFuture, lastUnsaved = Date.distantPast
    private var pendingFileDeletions = Set<String>()
    private let importer = DispatchQueue(label: "app.goodsticky.attachments", qos: .utility)
    /// Saves are tiny but they are someone's words: a busy Mac must not put them off.
    private let writer = DispatchQueue(label: "app.goodsticky.persistence", qos: .userInitiated)
    /// Each note as last written. Only the writer queue touches it.
    private var written: [UUID: (note: StickyNote, json: Data)] = [:]
    private(set) var loadFailed = false

    init(directory: URL? = nil) {
        self.directory = directory ?? LibraryLocation.directory
        do {
            try FileManager.default.createDirectory(at: self.directory.appendingPathComponent("Attachments"), withIntermediateDirectories: true)
            let file = self.directory.appendingPathComponent("notes.json")
            if FileManager.default.fileExists(atPath: file.path) {
                let state = try JSONDecoder().decode(SavedState.self, from: Data(contentsOf: file))
                notes = state.notes
                preferences = state.preferences
                pendingFileDeletions = Set(state.pendingFileDeletions ?? [])
            }
        } catch {
            loadFailed = true
            // Never overwrite an unreadable library with an empty one.
            NSLog("GoodSticky: Could not load library: %@", error.localizedDescription)
        }
    }

    func note(_ id: UUID) -> StickyNote? { notes.first { $0.id == id } }
    func update(_ id: UUID, notify: Bool = true, _ body: (inout StickyNote) -> Void) {
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return }
        body(&notes[index])
        notes[index].modified = Date()
        if !notes[index].hidden { notes[index].snoozedUntil = nil }
        let removed = notes[index].hidden && notes[index].isBlank
        if removed { remove(id) }
        save()
        if notify || removed { onChange?() }
    }
    func updateMany(_ ids: [UUID], notify: Bool = true, _ body: (inout StickyNote) -> Void) {
        let selected = Set(ids)
        let now = Date()
        var changed = false
        for index in notes.indices where selected.contains(notes[index].id) {
            body(&notes[index]); notes[index].modified = now; changed = true
            // A note shown by any route is no longer snoozed.
            if !notes[index].hidden { notes[index].snoozedUntil = nil }
        }
        guard changed else { return }
        let removed = discardBlankHidden(selected)
        save()
        if notify || removed { onChange?() }
    }
    /// Blank notes are deleted as soon as they are hidden; there is nothing to keep.
    @discardableResult func discardBlankHidden(_ ids: Set<UUID>? = nil) -> Bool {
        let doomed = notes.filter { $0.hidden && $0.isBlank && ids?.contains($0.id) != false }.map(\.id)
        doomed.forEach(remove)
        return !doomed.isEmpty
    }
    @discardableResult func add(text: String = "", theme: String? = nil) -> StickyNote {
        var note = StickyNote()
        note.text = text
        note.themeID = theme ?? preferences.defaultTheme
        note.opacity = preferences.defaultOpacity
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            let frame = screen.visibleFrame
            let offset = CGFloat(notes.filter { !$0.hidden }.count % 6) * 24
            note.x = frame.midX - 110 + offset
            note.y = frame.midY - 90 - offset
        }
        notes.append(note)
        save()
        onChange?()
        return note
    }
    /// Adds a fully configured note without notifying; the caller synchronizes the desktop.
    func insert(_ note: StickyNote) {
        guard !loadFailed else { return }
        notes.append(note)
        save()
    }
    /// Hidden notes whose snooze has ended return to the desktop. Returns the woken notes.
    @discardableResult func wakeSnoozed(at now: Date = Date()) -> [UUID] {
        let due = notes.filter { $0.hidden && ($0.snoozedUntil.map { $0 <= now } ?? false) }.map(\.id)
        if !due.isEmpty { updateMany(due) { $0.hidden = false } }
        return due
    }
    /// The earliest pending snooze among hidden notes.
    var nextSnoozeWake: Date? { notes.compactMap { $0.hidden ? $0.snoozedUntil : nil }.min() }
    func undoManager(for id: UUID) -> UndoManager? { histories[id]?.manager }
    func history(for id: UUID) -> NoteHistory {
        if let history = histories[id] { return history }
        let history = NoteHistory()
        history.text = { [weak self] in self?.note(id)?.text }
        history.apply = { [weak self] text in self?.update(id) { $0.text = text } }
        histories[id] = history
        return history
    }
    func delete(_ id: UUID) {
        guard note(id) != nil else { return }
        remove(id)
        save()
        onChange?()
    }
    private func remove(_ id: UUID) {
        guard let note = note(id) else { return }
        histories.removeValue(forKey: id)
        notes.removeAll { $0.id == id }
        if let stack = note.stackID {
            let remaining = notes.indices.filter { notes[$0].stackID == stack }
            if remaining.count == 1 { notes[remaining[0]].stackID = nil }
        }
        pendingFileDeletions.formUnion(note.attachments.map(\.storedName))
    }
    func attachmentURL(_ attachment: Attachment) -> URL {
        directory.appendingPathComponent("Attachments").appendingPathComponent(attachment.storedName)
    }
    func attach(_ urls: [URL], to id: UUID, completion: (() -> Void)? = nil) {
        guard note(id) != nil, !loadFailed else { completion?(); return }
        pendingImports += 1
        let destination = directory.appendingPathComponent("Attachments")
        importer.async { [weak self] in
            var copied: [Attachment] = []
            var errors: [String] = []
            for url in urls {
                do {
                    let source = url.resolvingSymlinksInPath()
                    let info = try source.resourceValues(forKeys: [.isRegularFileKey, .isAliasFileKey])
                    guard source.isFileURL, info.isRegularFile == true, info.isAliasFile != true else { throw AttachmentImportError.notRegularFile }
                    let name = UUID().uuidString + "-" + url.lastPathComponent
                    let attachment = Attachment(name: url.lastPathComponent, storedName: name)
                    try FileManager.default.copyItem(at: source, to: destination.appendingPathComponent(name))
                    copied.append(attachment)
                } catch { errors.append("Couldn’t attach \(url.lastPathComponent): \(error.localizedDescription)") }
            }
            DispatchQueue.main.async {
                guard let self else { completion?(); return }
                if self.note(id) != nil && !copied.isEmpty {
                    self.update(id) { $0.attachments.append(contentsOf: copied) }
                } else {
                    for attachment in copied { try? FileManager.default.removeItem(at: self.attachmentURL(attachment)) }
                }
                if !errors.isEmpty { self.onError?(errors.joined(separator: "\n")) }
                completion?()
                self.pendingImports -= 1
                if self.pendingImports == 0 { self.onImportsFinished?() }
            }
        }
    }
    func removeAttachment(_ attachment: Attachment, from id: UUID) {
        guard note(id)?.attachments.contains(where: { $0.id == attachment.id }) == true else { return }
        pendingFileDeletions.insert(attachment.storedName)
        update(id) { $0.attachments.removeAll { $0.id == attachment.id } }
    }
    private func snapshot() -> SavedState {
        SavedState(notes: notes, preferences: preferences, pendingFileDeletions: Array(pendingFileDeletions))
    }
    /// The whole library as JSON. A note that has not changed since the last save is copied, not encoded again.
    private func encode(_ state: SavedState) throws -> Data {
        let encoder = JSONEncoder()
        var next: [UUID: (note: StickyNote, json: Data)] = [:]
        next.reserveCapacity(state.notes.count)
        var data = Data(#"{"notes":["#.utf8)
        for (index, note) in state.notes.enumerated() {
            let entry: (note: StickyNote, json: Data)
            if let old = written[note.id], old.note == note { entry = old } else { entry = (note, try encoder.encode(note)) }
            next[note.id] = entry
            if index > 0 { data.append(UInt8(ascii: ",")) }
            data.append(entry.json)
        }
        data.append(contentsOf: #"],"preferences":"#.utf8); data.append(try encoder.encode(state.preferences))
        data.append(contentsOf: #","pendingFileDeletions":"#.utf8); data.append(try encoder.encode(state.pendingFileDeletions ?? []))
        data.append(UInt8(ascii: "}"))
        written = next
        return data
    }
    // The atomic library commit always precedes file cleanup. Persisted tombstones
    // let a later save retry cleanup if the process exits between these operations.
    private func commit(_ state: SavedState) throws -> Set<String> {
        try encode(state).write(to: directory.appendingPathComponent("notes.json"), options: .atomic)
        guard let doomed = state.pendingFileDeletions, !doomed.isEmpty else { return [] }
        let referenced = Set(state.notes.flatMap { $0.attachments.map(\.storedName) })
        var removed = Set<String>()
        for name in doomed where !referenced.contains(name) {
            // Tombstones only name files in this library, never an arbitrary path.
            guard !name.isEmpty, name != ".", name != "..", URL(fileURLWithPath: name).lastPathComponent == name else { continue }
            let file = directory.appendingPathComponent("Attachments").appendingPathComponent(name)
            do {
                if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
                removed.insert(name)
            } catch { /* Keep the tombstone for the next commit. */ }
        }
        return removed
    }
    private static let saveDelay: TimeInterval = 0.35, longestUnsaved: TimeInterval = 3
    /// Saves once typing pauses, and at least every few seconds while it does not. An edit
    /// only notes the time: copying the notes here would make every keystroke copy them all.
    func save() {
        guard !loadFailed else { return }
        let now = Date()
        lastUnsaved = now
        if firstUnsaved == .distantFuture { firstUnsaved = now }
        if saveTimer == nil { armSave(at: now + Self.saveDelay) }
    }
    private func armSave(at date: Date) {
        let timer = Timer(fire: date, interval: 0, repeats: false) { [weak self] _ in self?.saveIfQuiet() }
        RunLoop.main.add(timer, forMode: .common); saveTimer = timer
    }
    private func saveIfQuiet() {
        let due = min(lastUnsaved + Self.saveDelay, firstUnsaved + Self.longestUnsaved)
        guard Date() >= due else { armSave(at: due); return }
        settleSave()
        // The editor hands over a bridged string that is slow to walk. Convert it once, after typing.
        for index in notes.indices where !notes[index].text.isContiguousUTF8 { notes[index].text.makeContiguousUTF8() }
        let state = snapshot()
        writer.async { [weak self] in
            guard let self else { return }
            do {
                let removed = try self.commit(state)
                if !removed.isEmpty { DispatchQueue.main.async { self.pendingFileDeletions.subtract(removed) } }
            } catch {
                DispatchQueue.main.async { self.onError?("Couldn’t save your notes: \(error.localizedDescription)") }
            }
        }
    }
    private func settleSave() { saveTimer?.invalidate(); saveTimer = nil; firstUnsaved = .distantFuture }
    func flush() throws {
        guard !loadFailed else { return }
        settleSave()
        let state = snapshot()
        let removed = try writer.sync { try commit(state) }
        pendingFileDeletions.subtract(removed)
    }
}
