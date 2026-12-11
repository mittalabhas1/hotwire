import AppKit

/// Owns the Control Strip button (e.g. "$12.4K ▲8%") and the full-width panel it opens
/// (one tile per column of every selected query, plus a refresh button).
@MainActor
final class TouchBarController: NSObject, NSTouchBarDelegate {
    static let trayID = NSTouchBarItem.Identifier("dev.hotwire.app.tray")
    private static let refreshID = NSTouchBarItem.Identifier("dev.hotwire.app.refresh")
    private static let closeID = NSTouchBarItem.Identifier("dev.hotwire.app.close")
    private static let updatedID = NSTouchBarItem.Identifier("dev.hotwire.app.updated")
    private static let tilePrefix = "dev.hotwire.app.tile."

    var onRefresh: (() -> Void)?
    /// Called with the .sql file whose tile was tapped.
    var onOpen: ((String?) -> Void)?

    private let trayButton = NSButton(title: "Hotwire", target: nil, action: nil)
    private var trayItem: NSCustomTouchBarItem?
    private var panel: NSTouchBar?
    private var tileButtons: [String: NSButton] = [:]
    private let updatedLabel = NSTextField(labelWithString: "")
    private var tiles: [Tile] = []

    // MARK: - Control Strip

    func install() {
        guard SystemTouchBar.isAvailable else { return } // no Touch Bar / API gone: menu bar only
        trayButton.target = self
        trayButton.action = #selector(expand)
        trayButton.bezelColor = NSColor(white: 0.18, alpha: 1)
        let item = NSCustomTouchBarItem(identifier: Self.trayID)
        item.view = trayButton
        trayItem = item
        SystemTouchBar.addSystemTrayItem(item)
        SystemTouchBar.showsCloseBoxWhenFrontMost(true)
        reassertPresence()
    }

    /// Other apps (or a Touch Bar restart) can knock us out of the Control Strip; cheap to repeat.
    func reassertPresence() {
        guard trayItem != nil else { return }
        SystemTouchBar.setControlStripPresence(Self.trayID, true)
    }

    func uninstall() {
        if let trayItem {
            SystemTouchBar.setControlStripPresence(Self.trayID, false)
            SystemTouchBar.removeSystemTrayItem(trayItem)
        }
    }

    // MARK: - Updates

    func update(tiles: [Tile], strip: [Tile], stale: Bool, error: String?, updated: Date?) {
        self.tiles = tiles

        // Control Strip button
        if strip.isEmpty {
            trayButton.attributedTitle = NSAttributedString(
                string: error == nil ? "Hotwire …" : "Hotwire ⚠",
                attributes: [.foregroundColor: error == nil ? NSColor.secondaryLabelColor : NSColor.systemOrange])
        } else {
            trayButton.attributedTitle = Self.stripString(strip, stale: stale, size: 14)
        }

        // Panel tiles
        let live = Set(tiles.map(\.id))
        tileButtons = tileButtons.filter { live.contains($0.key) }
        for t in tiles {
            let b = tileButtons[t.id] ?? makeTileButton()
            tileButtons[t.id] = b
            b.identifier = NSUserInterfaceItemIdentifier(t.source)
            let title = NSMutableAttributedString(string: t.label + "  ", attributes: [
                .foregroundColor: NSColor.secondaryLabelColor, .font: NSFont.systemFont(ofSize: 13),
            ])
            title.append(Self.styled(t, stale: stale, size: 15))
            b.attributedTitle = title
        }

        var status = updated.map { "Updated " + Self.timeFormatter.string(from: $0) } ?? ""
        if let error { status = "⚠ " + error }
        updatedLabel.stringValue = status
        updatedLabel.textColor = error == nil ? .secondaryLabelColor : .systemOrange

        panel?.defaultItemIdentifiers = panelIdentifiers()
        reassertPresence()
    }

    // MARK: - Panel

    @objc private func expand() {
        let bar: NSTouchBar
        if let panel {
            bar = panel
        } else {
            bar = NSTouchBar()
            bar.delegate = self
            panel = bar
        }
        bar.defaultItemIdentifiers = panelIdentifiers()
        SystemTouchBar.present(bar, from: Self.trayID)
    }

    private func panelIdentifiers() -> [NSTouchBarItem.Identifier] {
        [Self.closeID, Self.refreshID, .fixedSpaceSmall]
            + tiles.map { NSTouchBarItem.Identifier(Self.tilePrefix + $0.id) }
            + [.flexibleSpace, Self.updatedID]
    }

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier id: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        let item = NSCustomTouchBarItem(identifier: id)
        switch id {
        case Self.closeID:
            // Always-visible way back to the normal Touch Bar (the system close box is unreliable).
            item.view = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close")!,
                                 target: self, action: #selector(closeTapped))
        case Self.refreshID:
            item.view = NSButton(image: NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Refresh")!,
                                 target: self, action: #selector(refreshTapped))
        case Self.updatedID:
            updatedLabel.font = .systemFont(ofSize: 12)
            item.view = updatedLabel
        default:
            let tileID = String(id.rawValue.dropFirst(Self.tilePrefix.count))
            guard let b = tileButtons[tileID] else { return nil }
            item.view = b
        }
        return item
    }

    @objc private func closeTapped() { collapse() }

    /// Close the panel, then put our Control Strip button back (closing can drop it from the strip).
    private func collapse() {
        if let panel { SystemTouchBar.minimize(panel) }
        for delay in [0.15, 0.6, 1.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.restoreTray() }
        }
    }

    private func restoreTray() {
        guard let trayItem else { return }
        SystemTouchBar.addSystemTrayItem(trayItem)
        SystemTouchBar.setControlStripPresence(Self.trayID, true)
    }

    @objc private func refreshTapped() { onRefresh?() }

    @objc private func openTapped(_ sender: NSButton) {
        collapse()
        onOpen?(sender.identifier?.rawValue)
    }

    private func makeTileButton() -> NSButton {
        let b = NSButton(title: "", target: self, action: #selector(openTapped(_:)))
        b.bezelColor = NSColor(white: 0.15, alpha: 1)
        return b
    }

    // MARK: - Styling

    /// "$12.4K ▲8%": the value, then a green/red delta when the query supplied a `__prev` column.
    static func styled(_ tile: Tile, stale: Bool, size: CGFloat) -> NSAttributedString {
        let s = NSMutableAttributedString(string: tile.formattedValue, attributes: [
            .foregroundColor: stale ? NSColor.secondaryLabelColor : NSColor.labelColor,
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold),
        ])
        if let delta = tile.formattedDelta {
            let up = (tile.deltaPct ?? 0) >= 0
            s.append(NSAttributedString(string: " " + delta, attributes: [
                .foregroundColor: stale ? NSColor.secondaryLabelColor : (up ? NSColor.systemGreen : NSColor.systemRed),
                .font: NSFont.monospacedDigitSystemFont(ofSize: size - 2, weight: .medium),
            ]))
        }
        if stale {
            s.append(NSAttributedString(string: " ⚠", attributes: [.foregroundColor: NSColor.systemOrange]))
        }
        return s
    }

    /// Several tiles on one line, separated by a dot.
    static func stripString(_ tiles: [Tile], stale: Bool, size: CGFloat) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for (i, t) in tiles.enumerated() {
            if i > 0 {
                out.append(NSAttributedString(string: "  ·  ", attributes: [.foregroundColor: NSColor.secondaryLabelColor]))
            }
            out.append(styled(t, stale: stale, size: size))
        }
        return out
    }

    static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "h:mm a"
        return f
    }()
}
