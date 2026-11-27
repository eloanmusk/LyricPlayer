import AppKit

enum Page: Equatable {
    case home
    case nowPlaying
    case library
    case online
    case liked
    case recent
    case playlist(String)
}

final class NavItem: FlippedView {
    var onClick: (() -> Void)?
    var onDrop: (([Track]) -> Void)?
    var menuProvider: (() -> NSMenu?)?
    var selected = false { didSet { refresh() } }
    private let icon = NSImageView()
    private let label = makeLabel(14, weight: .medium)
    private var dropHighlight = false { didSet { refresh() } }

    init(symbol: String, title: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 9
        icon.image = symbolImage(symbol, size: 15, weight: .medium)
        icon.contentTintColor = .white
        label.stringValue = title
        addSubview(icon)
        addSubview(label)
        registerForDraggedTypes([.lpTrack])
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var mouseDownCanMoveWindow: Bool { return false }

    func set(title: String, symbol: String) {
        label.stringValue = title
        icon.image = symbolImage(symbol, size: 15, weight: .medium)
    }

    private func refresh() {
        let on = selected || dropHighlight
        layer?.backgroundColor = on ? NSColor(white: 1, alpha: dropHighlight ? 0.24 : 0.14).cgColor : NSColor.clear.cgColor
        label.textColor = on ? .white : Theme.soft
        icon.contentTintColor = on ? Theme.accent : Theme.soft
    }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 12, y: (bounds.height - 20) / 2, width: 22, height: 20)
        label.frame = NSRect(x: 44, y: (bounds.height - 18) / 2, width: max(bounds.width - 52, 10), height: 18)
    }

    override func mouseDown(with event: NSEvent) { onClick?() }

    override func menu(for event: NSEvent) -> NSMenu? { return menuProvider?() }

    // dropping songs onto a playlist row adds them
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if onDrop == nil { return [] }
        dropHighlight = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { dropHighlight = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropHighlight = false
        var ts: [Track] = []
        for it in sender.draggingPasteboard.pasteboardItems ?? [] {
            if let d = it.data(forType: .lpTrack), let t = try? JSONDecoder().decode(Track.self, from: d) { ts.append(t) }
        }
        if ts.isEmpty { return false }
        onDrop?(ts)
        return true
    }
}

final class SidebarView: FlippedView {
    var onNavigate: ((Page) -> Void)?
    var onAddPlaylist: ((NSView) -> Void)?
    var onDropTracks: (([Track], String) -> Void)?
    var playlistMenu: ((String) -> NSMenu?)?

    private var items: [(Page, NavItem)] = []
    private let playlistsL = makeLabel(12, weight: .semibold, color: Theme.dim)
    private let addBtn = IconButton(symbol: "plus", size: 12)
    private let plScroll = NSScrollView()
    private let plDoc = FlippedView()
    private var plRows: [(String, NavItem)] = []
    private var selectedPage: Page = .home

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0, alpha: 0.30).cgColor

        let defs: [(Page, String, String)] = [
            (.home, "house.fill", "Home"),
            (.nowPlaying, "waveform", "Now Playing"),
            (.library, "music.note.list", "Library"),
            (.online, "play.rectangle.fill", "YouTube"),
            (.liked, "heart.fill", "Liked Songs"),
            (.recent, "clock", "Recently Played")
        ]
        for (p, sym, title) in defs {
            let it = NavItem(symbol: sym, title: title)
            it.onClick = { [weak self] in self?.onNavigate?(p) }
            addSubview(it)
            items.append((p, it))
        }

        playlistsL.stringValue = "Playlists"
        addSubview(playlistsL)
        addBtn.circle = true
        addBtn.toolTip = "New playlist, smart playlist or import"
        addBtn.target = self
        addBtn.action = #selector(tapAdd)
        addSubview(addBtn)

        plScroll.documentView = plDoc
        plScroll.drawsBackground = false
        plScroll.hasVerticalScroller = true
        plScroll.autohidesScrollers = true
        plScroll.scrollerStyle = .overlay
        plScroll.scrollerKnobStyle = .light
        addSubview(plScroll)
        select(.home)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func tapAdd() { onAddPlaylist?(addBtn) }

    func select(_ p: Page) {
        selectedPage = p
        for (pg, it) in items { it.selected = (pg == p) }
        for (id, row) in plRows {
            if case .playlist(let sel) = p { row.selected = (sel == id) } else { row.selected = false }
        }
    }

    func setPlaylists(_ lists: [Playlist]) {
        for (_, r) in plRows { r.removeFromSuperview() }
        plRows = []
        for pl in lists {
            let id = pl.id
            let row = NavItem(symbol: pl.smart ? "gearshape.fill" : "music.note.list", title: pl.name)
            row.onClick = { [weak self] in self?.onNavigate?(.playlist(id)) }
            if !pl.smart {
                row.onDrop = { [weak self] ts in self?.onDropTracks?(ts, id) }
            }
            row.menuProvider = { [weak self] in self?.playlistMenu?(id) }
            plDoc.addSubview(row)
            plRows.append((id, row))
        }
        select(selectedPage)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        var y: CGFloat = 56
        for pair in items {
            pair.1.frame = NSRect(x: 10, y: y, width: w - 20, height: 34)
            y += 36
        }
        y += 14
        playlistsL.frame = NSRect(x: 24, y: y + 6, width: w - 80, height: 16)
        addBtn.frame = NSRect(x: w - 44, y: y, width: 28, height: 28)
        y += 34
        let listH = max(h - y - 10, 40)
        plScroll.frame = NSRect(x: 0, y: y, width: w, height: listH)
        let rowH: CGFloat = 32
        plDoc.frame = NSRect(x: 0, y: 0, width: w, height: max(CGFloat(plRows.count) * (rowH + 2) + 4, listH))
        for (i, pair) in plRows.enumerated() {
            pair.1.frame = NSRect(x: 10, y: 2 + CGFloat(i) * (rowH + 2), width: w - 20, height: rowH)
        }
    }
}
