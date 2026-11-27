import AppKit

extension NSPasteboard.PasteboardType {
    static let lpTrack = NSPasteboard.PasteboardType("com.lyricplayer.track")
    static let lpRow = NSPasteboard.PasteboardType("com.lyricplayer.row")
}

enum ListRow {
    case header(String)
    case track(Track, Int)          // track + a tag the owner understands (array index, queue slot, …)
}

final class KeyTable: NSTableView {
    var onDelete: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if (event.keyCode == 51 || event.keyCode == 117) && onDelete != nil {
            onDelete?()
            return
        }
        super.keyDown(with: event)
    }
}

final class GlassRowView: NSTableRowView {
    var isPlayingRow = false

    override var isEmphasized: Bool {
        get { return false }
        set {}
    }

    override func drawBackground(in dirtyRect: NSRect) {
        if isPlayingRow {
            NSColor(white: 1, alpha: 0.11).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 1), xRadius: 10, yRadius: 10).fill()
        }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        NSColor(white: 1, alpha: 0.14).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 1), xRadius: 10, yRadius: 10).fill()
    }
}

final class SectionHeaderCell: NSView {
    private let label = makeLabel(12, weight: .semibold, color: Theme.dim)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func set(_ s: String) { label.stringValue = s }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: 14, y: 4, width: max(bounds.width - 28, 10), height: 16)
    }
}

final class TrackCell: NSTableCellView {
    private let artView = NSView()
    private let shade = NSView()
    private let eq = NSImageView()
    private let titleL = makeLabel(13.5, weight: .semibold)
    private let subL = makeLabel(12, color: Theme.dim)
    private let durL = makeLabel(12, color: Theme.dim, align: .right)
    var representedID = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        artView.wantsLayer = true
        artView.layer?.cornerRadius = 7
        artView.layer?.masksToBounds = true
        artView.layer?.backgroundColor = NSColor(white: 1, alpha: 0.08).cgColor
        shade.wantsLayer = true
        shade.layer?.backgroundColor = NSColor(white: 0, alpha: 0.5).cgColor
        shade.layer?.cornerRadius = 7
        eq.image = symbolImage("waveform", size: 14, weight: .bold)
        eq.contentTintColor = .white
        durL.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        for v in [artView, shade, eq, titleL, subL, durL] as [NSView] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    /// `note` is a short "why this is here" line (recommendation reasons).
    func configure(_ t: Track, playing: Bool, note: String?) {
        representedID = t.id
        titleL.stringValue = t.title.isEmpty ? "Loading…" : t.title
        if let n = note, !n.isEmpty {
            subL.stringValue = t.artist.isEmpty ? n : t.artist + " · " + n
        } else {
            subL.stringValue = t.subtitle
        }
        durL.stringValue = t.duration > 0 ? fmtTime(t.duration) : ""
        shade.isHidden = !playing
        eq.isHidden = !playing
        if let img = ThumbCache.shared.cached(t) {
            setLayerImage(artView, img)
        } else {
            setLayerImage(artView, nil)
            ThumbCache.shared.load(t) { [weak self] img in
                guard let self = self, self.representedID == t.id else { return }
                setLayerImage(self.artView, img, fade: true)
            }
        }
    }

    override func layout() {
        super.layout()
        let h = bounds.height, w = bounds.width
        let a = h - 14
        artView.frame = NSRect(x: 10, y: 7, width: a, height: a)
        shade.frame = artView.frame
        eq.frame = NSRect(x: artView.frame.midX - 9, y: artView.frame.midY - 9, width: 18, height: 18)
        let tx = 10 + a + 12
        let dw: CGFloat = 48
        durL.frame = NSRect(x: w - dw - 12, y: (h - 16) / 2, width: dw, height: 16)
        let tw = max(w - tx - dw - 20, 20)
        titleL.frame = NSRect(x: tx, y: h / 2 + 1, width: tw, height: 18)
        subL.frame = NSRect(x: tx, y: h / 2 - 18, width: tw, height: 16)
    }
}

final class TrackListView: LayoutView, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    private(set) var rows: [ListRow] = []
    private var flat: [Track] = []

    /// Plain list of tracks (tag = index). Use `setRows` for lists with section headers.
    var tracks: [Track] {
        get { return flat }
        set {
            var r: [ListRow] = []
            for (i, t) in newValue.enumerated() { r.append(.track(t, i)) }
            setRows(r)
        }
    }

    var playingID: String? {
        didSet {
            if oldValue != playingID { table.reloadData() }
        }
    }
    var emptyMessage = "" { didSet { updateEmpty() } }
    var rowHeight: CGFloat = 60 { didSet { table.rowHeight = rowHeight } }

    // behaviour switches
    var reorderable = false
    var acceptsDrops = false
    var allowsMultiple = false { didSet { table.allowsMultipleSelection = allowsMultiple } }
    var removeTitle: String? = nil
    var canDuplicate = false
    var noteFor: ((Track) -> String?)?

    // callbacks
    var onPlay: ((Track, [Track]) -> Void)?
    var onActivate: ((Int) -> Void)?
    var onPlayNext: (([Track]) -> Void)?
    var onAddToQueue: (([Track]) -> Void)?
    var onLike: ((Track) -> Void)?
    var isLiked: ((Track) -> Bool)?
    var playlistsProvider: (() -> [(String, String)])?
    var onAddToPlaylist: (([Track], String?) -> Void)?
    var onMove: (([Int], Int) -> Void)?
    var onInsert: (([Track], Int) -> Void)?
    var onRemove: (([Int]) -> Void)?
    var onDuplicate: (([Int]) -> Void)?

    private let scroll = NSScrollView()
    private let table = KeyTable()
    private let emptyLabel = makeLabel(14, weight: .medium, color: Theme.dim, align: .center)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.headerView = nil
        table.backgroundColor = .clear
        table.rowHeight = rowHeight
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.style = .plain
        table.allowsEmptySelection = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        table.registerForDraggedTypes([.lpTrack])
        table.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.draggingDestinationFeedbackStyle = .gap
        table.onDelete = { [weak self] in self?.deleteSelected() }
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu

        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.scrollerKnobStyle = .light
        addSubview(scroll)

        emptyLabel.maximumNumberOfLines = 3
        emptyLabel.lineBreakMode = .byWordWrapping
        addSubview(emptyLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setRows(_ r: [ListRow]) {
        rows = r
        var f: [Track] = []
        for x in r {
            if case .track(let t, _) = x { f.append(t) }
        }
        flat = f
        table.reloadData()
        updateEmpty()
    }

    func selectedTracks() -> [Track] {
        var out: [Track] = []
        for i in table.selectedRowIndexes where i < rows.count {
            if case .track(let t, _) = rows[i] { out.append(t) }
        }
        return out
    }

    func selectedTags() -> [Int] {
        var out: [Int] = []
        for i in table.selectedRowIndexes where i < rows.count {
            if case .track(_, let tag) = rows[i], tag >= 0 { out.append(tag) }
        }
        return out
    }

    private func updateEmpty() {
        emptyLabel.stringValue = emptyMessage
        emptyLabel.isHidden = !flat.isEmpty || emptyMessage.isEmpty
    }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        table.sizeLastColumnToFit()
        emptyLabel.frame = NSRect(x: 24, y: bounds.height / 2 - 30, width: max(bounds.width - 48, 10), height: 60)
    }

    private func deleteSelected() {
        if removeTitle == nil { return }
        let tags = selectedTags()
        if !tags.isEmpty { onRemove?(tags) }
    }

    // MARK: data source / delegate

    func numberOfRows(in tableView: NSTableView) -> Int { return rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if row < rows.count, case .header = rows[row] { return 28 }
        return rowHeight
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if row < rows.count, case .track = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < rows.count else { return nil }
        switch rows[row] {
        case .header(let title):
            let hid = NSUserInterfaceItemIdentifier("header")
            let cell: SectionHeaderCell
            if let c = tableView.makeView(withIdentifier: hid, owner: self) as? SectionHeaderCell {
                cell = c
            } else {
                cell = SectionHeaderCell(frame: NSRect(x: 0, y: 0, width: 300, height: 28))
                cell.identifier = hid
            }
            cell.set(title)
            return cell
        case .track(let t, _):
            let id = NSUserInterfaceItemIdentifier("cell")
            let cell: TrackCell
            if let c = tableView.makeView(withIdentifier: id, owner: self) as? TrackCell {
                cell = c
            } else {
                cell = TrackCell(frame: NSRect(x: 0, y: 0, width: 300, height: rowHeight))
                cell.identifier = id
            }
            cell.configure(t, playing: t.id == playingID, note: noteFor?(t))
            return cell
        }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rv = GlassRowView()
        if row < rows.count, case .track(let t, _) = rows[row] {
            rv.isPlayingRow = (t.id == playingID)
        }
        return rv
    }

    @objc private func doubleClicked() {
        let r = table.clickedRow
        guard r >= 0 && r < rows.count, case .track(let t, let tag) = rows[r] else { return }
        if let a = onActivate {
            a(tag)
        } else {
            onPlay?(t, flat)
        }
    }

    // MARK: swipe to remove

    func tableView(_ tableView: NSTableView, rowActionsForRow row: Int, edge: NSTableView.RowActionEdge) -> [NSTableViewRowAction] {
        guard edge == .trailing, let title = removeTitle, row < rows.count, case .track(_, let tag) = rows[row], tag >= 0 else {
            return []
        }
        let action = NSTableViewRowAction(style: .destructive, title: title) { [weak self] _, _ in
            self?.onRemove?([tag])
        }
        return [action]
    }

    // MARK: drag & drop

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard row < rows.count, case .track(let t, let tag) = rows[row], tag >= 0 else { return nil }
        let item = NSPasteboardItem()
        if let d = try? JSONEncoder().encode(t) { item.setData(d, forType: .lpTrack) }
        item.setString(String(tag), forType: .lpRow)
        return item
    }

    private func destTag(forRow r: Int) -> Int {
        var i = max(r, 0)
        while i < rows.count {
            if case .track(_, let tag) = rows[i] { return tag }
            i += 1
        }
        var last = -1
        for rw in rows {
            if case .track(_, let tag) = rw { last = max(last, tag) }
        }
        return last + 1
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        let isLocal = (info.draggingSource as? NSTableView) === table
        if isLocal && !reorderable { return [] }
        if !isLocal && !acceptsDrops { return [] }
        if dropOperation == .on { tableView.setDropRow(row, dropOperation: .above) }
        return isLocal ? .move : .copy
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        let items = info.draggingPasteboard.pasteboardItems ?? []
        let dest = destTag(forRow: row)
        if (info.draggingSource as? NSTableView) === table {
            if !reorderable { return false }
            var tags: [Int] = []
            for it in items {
                if let s = it.string(forType: .lpRow), let n = Int(s) { tags.append(n) }
            }
            if tags.isEmpty { return false }
            onMove?(tags, dest)
            return true
        }
        if !acceptsDrops { return false }
        var ts: [Track] = []
        for it in items {
            if let d = it.data(forType: .lpTrack), let t = try? JSONDecoder().decode(Track.self, from: d) { ts.append(t) }
        }
        if ts.isEmpty { return false }
        onInsert?(ts, dest)
        return true
    }

    // MARK: context menu (acts on the whole selection when the clicked row is part of it)

    private func menuRows() -> [Int] {
        let c = table.clickedRow
        if c < 0 { return [] }
        if table.selectedRowIndexes.contains(c) { return Array(table.selectedRowIndexes) }
        return [c]
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        var tags: [Int] = []
        var tr: [Track] = []
        for r in menuRows() where r >= 0 && r < rows.count {
            if case .track(let t, let tag) = rows[r] {
                tr.append(t)
                tags.append(tag)
            }
        }
        if tr.isEmpty { return }
        let first = tr[0]
        let firstTag = tags[0]
        let tagsCopy = tags
        let tracksCopy = tr

        menu.addItem(ActionItem("Play") { [weak self] in
            guard let self = self else { return }
            if let a = self.onActivate {
                a(firstTag)
            } else {
                self.onPlay?(first, self.flat)
            }
        })
        menu.addItem(ActionItem("Play Next") { [weak self] in self?.onPlayNext?(tracksCopy) })
        menu.addItem(ActionItem("Add to Queue") { [weak self] in self?.onAddToQueue?(tracksCopy) })

        if let prov = playlistsProvider, onAddToPlaylist != nil {
            let sub = NSMenu()
            sub.addItem(ActionItem("New Playlist…") { [weak self] in self?.onAddToPlaylist?(tracksCopy, nil) })
            let pls = prov()
            if !pls.isEmpty { sub.addItem(NSMenuItem.separator()) }
            for p in pls {
                let pid = p.0
                sub.addItem(ActionItem(p.1) { [weak self] in self?.onAddToPlaylist?(tracksCopy, pid) })
            }
            let it = NSMenuItem(title: "Add to Playlist", action: nil, keyEquivalent: "")
            it.submenu = sub
            menu.addItem(it)
        }

        if let liked = isLiked, let like = onLike {
            let title = liked(first) ? "Remove from Liked Songs" : "Add to Liked Songs"
            menu.addItem(ActionItem(title) { like(first) })
        }

        if let rt = removeTitle {
            menu.addItem(NSMenuItem.separator())
            let realTags = tagsCopy.filter { $0 >= 0 }
            if canDuplicate {
                menu.addItem(ActionItem("Duplicate") { [weak self] in self?.onDuplicate?(realTags) })
            }
            menu.addItem(ActionItem(rt) { [weak self] in self?.onRemove?(realTags) })
        }
    }
}

// MARK: - List page (Library / YouTube / Liked / Recent / Playlists)

final class ListPage: FlippedView {
    let search = SearchBar(placeholder: "Search")
    var onSearchSubmit: ((String) -> Void)?
    var onSearchChange: ((String) -> Void)?
    private(set) var hasSearch = false
    let titleL = makeLabel(30, weight: .bold)
    let statusL = makeLabel(13, color: Theme.dim)
    let list = TrackListView(frame: .zero)
    private(set) var actions: [NSButton] = []

    init(title: String) {
        super.init(frame: .zero)
        titleL.stringValue = title
        addSubview(titleL)
        addSubview(statusL)
        addSubview(list)
        search.onSubmit = { [weak self] t in self?.onSearchSubmit?(t) }
        search.onChange = { [weak self] t in self?.onSearchChange?(t) }
        search.isHidden = true
        addSubview(search)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Gives this page its own search box (Library: live filter, YouTube: press Return).
    func enableSearch(placeholder: String) {
        hasSearch = true
        search.placeholder = placeholder
        search.isHidden = false
        needsLayout = true
    }

    func focusSearch() { search.focus() }

    func setActions(_ new: [NSButton]) {
        for a in actions { a.removeFromSuperview() }
        actions = new
        for a in new { addSubview(a) }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let pad: CGFloat = 28
        titleL.frame = NSRect(x: pad, y: 52, width: max(bounds.width - pad * 2, 100), height: 38)
        statusL.frame = NSRect(x: pad, y: 92, width: max(bounds.width - pad * 2, 100), height: 18)
        if hasSearch {
            let sw = min(max(bounds.width * 0.6, 300), 620)
            search.frame = NSRect(x: pad, y: 122, width: sw, height: 40)
        }
        var x = pad
        let ay: CGFloat = hasSearch ? 174 : 122
        for a in actions {
            a.frame.origin = NSPoint(x: x, y: ay)
            x += a.frame.width + 8
        }
        var top: CGFloat = actions.isEmpty ? 122 : 160
        if hasSearch { top = actions.isEmpty ? 174 : 212 }
        list.frame = NSRect(x: 16, y: top, width: max(bounds.width - 32, 10), height: max(bounds.height - top, 10))
    }
}
