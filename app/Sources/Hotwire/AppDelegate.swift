import AppKit
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let touchBar = TouchBarController()
    private var statusItem: NSStatusItem?
    private var timer: Timer?
    private var timerMinutes = 0

    private var config = AppConfig.defaults
    private var configError: String?
    private var connections: ConnectionsFile?
    private var connectionsError: String?
    private var available: [SQLQuery] = []          // every .sql file in the folder
    private var tiles: [String: [Tile]] = [:]       // file -> latest tiles
    private var errors: [String: String] = [:]      // file -> last error
    private var lastUpdated: Date?
    private var inFlight = false

    /// Which files are shown on the Touch Bar. Unset (first run) means all of them.
    private static let enabledKey = "enabledQueries"

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ note: Notification) {
        installEditMenu()
        touchBar.onRefresh = { [weak self] in self?.refresh() }
        touchBar.onOpen = { [weak self] file in self?.open(file) }
        touchBar.install()
        installStatusItem()

        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)

        reload()
        Log.write("launch: macOS \(ProcessInfo.processInfo.operatingSystemVersionString), touchbar_api=\(SystemTouchBar.isAvailable), "
            + "sql_dir=\(config.sqlDirectory.path), settings=\(ConfigStore.url.path), refresh=\(refreshMinutes)min, log=\(Log.url.path)")
        if ConnectionStore.createTemplateIfMissing(in: config.sqlDirectory) { editConnections() }
        refresh()
    }

    func applicationWillTerminate(_ note: Notification) {
        touchBar.uninstall()
    }

    // MARK: - Query selection

    private var enabledNames: Set<String>? {
        UserDefaults.standard.stringArray(forKey: Self.enabledKey).map(Set.init)
    }

    private var enabled: [SQLQuery] {
        guard let names = enabledNames else { return available }
        return available.filter { names.contains($0.file) }
    }

    @objc private func toggleQuery(_ sender: NSMenuItem) {
        guard let file = sender.representedObject as? String else { return }
        var names = enabledNames ?? Set(available.map(\.file))
        if names.contains(file) { names.remove(file) } else { names.insert(file) }
        UserDefaults.standard.set(Array(names), forKey: Self.enabledKey)
        render()
        refresh()
    }

    // MARK: - Data

    /// Re-reads config.json, connections.json and the sql folder, so edits apply without a restart.
    private func reload() {
        do {
            config = try ConfigStore.load()
            configError = nil
        } catch {
            configError = error.localizedDescription
            Log.write("config error: \(error.localizedDescription)")
        }
        try? FileManager.default.createDirectory(at: config.sqlDirectory, withIntermediateDirectories: true)
        available = SQLQuery.load(directory: config.sqlDirectory)
        do {
            connections = try ConnectionStore.load(in: config.sqlDirectory)
            connectionsError = nil
        } catch {
            connections = nil
            connectionsError = error.localizedDescription
            Log.write("connections error: \(error.localizedDescription)")
        }
        scheduleTimer(minutes: refreshMinutes)

        let files = Set(available.map(\.file))
        tiles = tiles.filter { files.contains($0.key) }
        errors = errors.filter { files.contains($0.key) }
    }

    @objc func refresh() {
        guard !inFlight else { Log.write("refresh skipped: previous refresh still running"); return }
        reload()
        Log.write("refresh: \(available.count) .sql file(s) \(available.map(\.file)), enabled \(enabled.map(\.file)), "
            + "connections \(connections.map { Array($0.connections.keys.sorted()) } ?? [])")
        guard let connections else { Log.write("refresh skipped: no usable connections.json"); render(); return }
        guard !enabled.isEmpty else {
            Log.write("refresh skipped: no query selected (\(available.count) file(s) in \(config.sqlDirectory.path))")
            render(); return
        }

        let queries = enabled
        let style = config.numberStyle
        inFlight = true
        Task { @MainActor in
            defer { inFlight = false }
            // Each query runs in its own child task. Resolving the connection reads the password from the
            // Keychain, which can block (e.g. on a prompt), so it happens here and never on the main thread.
            // NOTE: collect into a plain struct. A tuple of (String, Result<…>) made withTaskGroup return
            // nothing in optimised (release) builds.
            let outcomes = await withTaskGroup(of: QueryOutcome.self) { group -> [QueryOutcome] in
                for q in queries {
                    group.addTask {
                        let conn: Connection
                        do {
                            let began = Date()
                            conn = try connections.resolve(q.connection)
                            Log.write("[\(q.file)] connection resolved in \(Int(Date().timeIntervalSince(began) * 1000)) ms")
                        } catch {
                            let why = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                            Log.write("[\(q.file)] connection error: \(why)")
                            return QueryOutcome(file: q.file, tiles: nil, error: why)
                        }
                        do {
                            return QueryOutcome(file: q.file, tiles: try await DatabaseClient.run(q, on: conn, style: style), error: nil)
                        } catch {
                            return QueryOutcome(file: q.file, tiles: nil,
                                                error: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
                        }
                    }
                }
                var out: [QueryOutcome] = []
                for await outcome in group { out.append(outcome) }
                return out
            }
            for o in outcomes {
                if let t = o.tiles {
                    tiles[o.file] = t
                    errors[o.file] = nil
                    lastUpdated = Date()
                } else {
                    errors[o.file] = o.error
                }
            }
            Log.write("refresh done: ok=\(tiles.keys.sorted()) errors=\(errors.keys.sorted())")
            render()
        }
    }

    /// Chosen from the "Refresh Every" menu, remembered in UserDefaults. Default 5 minutes.
    private var refreshMinutes: Int {
        let chosen = UserDefaults.standard.integer(forKey: "refreshMinutes")
        return chosen > 0 ? min(chosen, 1440) : 5
    }

    @objc private func setRefreshInterval(_ sender: NSMenuItem) {
        UserDefaults.standard.set(sender.tag, forKey: "refreshMinutes")
        Log.write("refresh interval set to \(refreshMinutes) min")
        scheduleTimer(minutes: refreshMinutes)
    }

    private func scheduleTimer(minutes: Int) {
        guard minutes != timerMinutes else { return }
        timerMinutes = minutes
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: TimeInterval(minutes * 60), repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer?.tolerance = 15
    }

    @objc private func didWake() {
        Log.write("woke from sleep")
        // The network is usually not up the instant we wake.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.refresh() }
    }

    // MARK: - Rendering

    private var shownTiles: [Tile] { enabled.flatMap { tiles[$0.file] ?? [] } }

    /// Tiles for the Control Strip button: each query's `-- strip:` column, else the first tile.
    private var stripTiles: [Tile] {
        var out: [Tile] = []
        for q in enabled {
            guard let column = q.strip,
                  let t = tiles[q.file]?.first(where: { $0.id == "\(q.file).\(TileParser.norm(column))" })
            else { continue }
            out.append(t)
        }
        if out.isEmpty, let first = shownTiles.first { out = [first] }
        return out
    }

    private var currentError: String? {
        if let configError { return configError }
        if let connectionsError { return connectionsError }
        if let q = enabled.first(where: { errors[$0.file] != nil }), let msg = errors[q.file] {
            return "\(q.title): \(msg)"
        }
        if available.isEmpty { return "No .sql files — choose Open SQL Folder" }
        if enabled.isEmpty { return "No query selected — pick one in the menu" }
        return nil
    }

    private var isStale: Bool {
        guard let lastUpdated else { return false }
        return enabled.contains { errors[$0.file] != nil }
            || Date().timeIntervalSince(lastUpdated) > TimeInterval(refreshMinutes * 60 * 3)
    }

    private var lastRenderLog = ""

    private func render() {
        let strip = stripTiles
        let summary = "strip=\(strip.map { "\($0.label)=\($0.formattedValue)" }) tiles=\(shownTiles.count) error=\(currentError ?? "none") stale=\(isStale)"
        if summary != lastRenderLog { lastRenderLog = summary; Log.write("render: " + summary) }
        touchBar.update(tiles: shownTiles, strip: strip, stale: isStale, error: currentError, updated: lastUpdated)
        guard let button = statusItem?.button else { return }
        if strip.isEmpty {
            button.attributedTitle = NSAttributedString(string: currentError == nil ? "Hotwire" : "Hotwire ⚠")
        } else {
            button.attributedTitle = TouchBarController.stripString(strip, stale: isStale, size: 13)
        }
        button.toolTip = currentError
    }

    // MARK: - Menu bar (the app's interface)

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        render()
    }

    /// Rebuilt each time it opens so it always shows the current files and numbers.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        available = SQLQuery.load(directory: config.sqlDirectory) // pick up files saved a moment ago

        if let err = currentError { menu.addItem(withTitle: "⚠ \(err)", action: nil, keyEquivalent: "") }

        // Current values, grouped by query.
        for q in enabled {
            guard let t = tiles[q.file], !t.isEmpty else { continue }
            menu.addItem(.separator())
            menu.addItem(withTitle: q.title, action: nil, keyEquivalent: "")
            for tile in t {
                let delta = tile.formattedDelta.map { "  \($0)" } ?? ""
                let line = menu.addItem(withTitle: "\(tile.label):  \(tile.formattedValue)\(delta)", action: nil, keyEquivalent: "")
                line.indentationLevel = 1
            }
        }
        if let lastUpdated {
            menu.addItem(.separator())
            menu.addItem(withTitle: "Updated \(TouchBarController.timeFormatter.string(from: lastUpdated))", action: nil, keyEquivalent: "")
        }

        // The chooser: every .sql file, ticked = shown on the Touch Bar.
        menu.addItem(.separator())
        menu.addItem(withTitle: "Show on Touch Bar", action: nil, keyEquivalent: "")
        let names = enabledNames
        for q in available {
            let item = menu.addItem(withTitle: q.title, action: #selector(toggleQuery(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = q.file
            item.state = (names == nil || names!.contains(q.file)) ? .on : .off
            item.toolTip = q.file
            item.indentationLevel = 1
        }
        add(menu, "Open SQL Folder", #selector(openSQLFolder), "")

        menu.addItem(.separator())
        add(menu, "Refresh Now", #selector(refresh), "r")
        add(menu, "Edit Connections…", #selector(editConnections), ",")
        if let names = connections?.connections.keys.sorted(), !names.isEmpty {
            let sub = NSMenu()
            for name in names {
                let saved = Keychain.has(ConnectionStore.account(name))
                let item = sub.addItem(withTitle: name + (saved ? "   ✓ saved" : ""), action: #selector(setPassword(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = name
            }
            let parent = NSMenuItem(title: "Set Password", action: nil, keyEquivalent: "")
            parent.submenu = sub
            menu.addItem(parent)
        }
        let every = NSMenu()
        for m in [1, 2, 5, 10, 15, 30, 60] {
            let item = every.addItem(withTitle: m == 60 ? "1 hour" : m == 1 ? "1 minute" : "\(m) minutes" + (m == 5 ? " (default)" : ""),
                                     action: #selector(setRefreshInterval(_:)), keyEquivalent: "")
            item.target = self; item.tag = m
            item.state = refreshMinutes == m ? .on : .off
        }
        let everyParent = NSMenuItem(title: "Refresh Every (\(refreshMinutes) min)", action: nil, keyEquivalent: "")
        everyParent.submenu = every
        menu.addItem(everyParent)
        add(menu, "Edit Settings…", #selector(editConfig), "")
        add(menu, "Open Log", #selector(openLog), "")
        let login = add(menu, "Launch at Login", #selector(toggleLaunchAtLogin), "")
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(.separator())
        add(menu, "Quit Hotwire", #selector(NSApplication.terminate(_:)), "q").target = NSApp
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    // MARK: - Actions

    /// Tapping a tile opens its `-- url:` if the query set one.
    private func open(_ file: String?) {
        if let url = available.first(where: { $0.file == file })?.url { NSWorkspace.shared.open(url) }
    }

    @objc private func openSQLFolder() {
        try? FileManager.default.createDirectory(at: config.sqlDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(config.sqlDirectory)
    }

    @objc private func editConnections() {
        ConnectionStore.createTemplateIfMissing(in: config.sqlDirectory)
        NSWorkspace.shared.open(ConnectionStore.url(in: config.sqlDirectory))
    }

    @objc private func setPassword(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Password for “\(name)”"
        alert.informativeText = "Saved in your macOS Keychain, not in connections.json. Leave it empty to remove the saved password."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if field.stringValue.isEmpty {
            Keychain.delete(ConnectionStore.account(name))
        } else {
            Keychain.set(ConnectionStore.account(name), field.stringValue)
        }
        refresh()
    }

    @objc private func openLog() {
        Log.write("log opened from menu")
        Log.flush()
        NSWorkspace.shared.open(Log.url)
    }

    @objc private func editConfig() {
        ConfigStore.createTemplateIfMissing()
        NSWorkspace.shared.open(ConfigStore.url)
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert(error: error)
            alert.informativeText = "Move Hotwire to /Applications and try again."
            alert.runModal()
        }
    }

    /// Menu-bar-only apps have no main menu, so ⌘V/⌘C don't work in text fields.
    private func installEditMenu() {
        let main = NSMenu()
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }
}

/// One query's result. A plain struct on purpose: see the note in `refresh()`.
private struct QueryOutcome: Sendable {
    let file: String
    let tiles: [Tile]?
    let error: String?
}
