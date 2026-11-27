import AppKit
import QuartzCore

// MARK: - One search for everything: your library first, then YouTube albums and songs

enum SearchRow {
    case header(String)
    case status(String)
    case track(Track, String)            // track, "Library" / "YouTube"
    case album(YouTube.AlbumResult)
    case link(String)
}

private final class ResultRowView: FlippedView {
    var onClick: (() -> Void)?
    private let art = NSView()
    private let titleL = makeLabel(13.5, weight: .semibold)
    private let subL = makeLabel(12, color: Theme.dim)
    private let badge = makeLabel(10.5, weight: .bold, color: Theme.accent, align: .right)
    private var rep = ""
    var highlighted = false { didSet { style() } }
    private var hover = false { didSet { style() } }

    init(title: String, subtitle: String, badge b: String, art track: Track?, symbol: String?) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        art.wantsLayer = true
        art.layer?.cornerRadius = 7
        art.layer?.masksToBounds = true
        art.layer?.backgroundColor = Theme.accentDeep.withAlphaComponent(0.35).cgColor
        titleL.stringValue = title.isEmpty ? "Untitled" : title
        subL.stringValue = subtitle
        badge.stringValue = b
        for v in [art, titleL, subL, badge] as [NSView] { addSubview(v) }
        if let t = track {
            rep = t.id
            if let img = ThumbCache.shared.cached(t) {
                setLayerImage(art, img)
            } else {
                ThumbCache.shared.load(t) { [weak self] img in
                    guard let self = self, self.rep == t.id else { return }
                    setLayerImage(self.art, img, fade: true)
                }
            }
        } else if let s = symbol, let img = symbolImage(s, size: 16, weight: .semibold) {
            let iv = NSImageView(image: img)
            iv.contentTintColor = .white
            iv.frame = NSRect(x: 8, y: 8, width: 20, height: 20)
            art.addSubview(iv)
        }
        let ta = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                owner: self, userInfo: nil)
        addTrackingArea(ta)
        style()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func style() {
        layer?.backgroundColor = NSColor(white: 1, alpha: highlighted ? 0.16 : (hover ? 0.09 : 0)).cgColor
    }

    override func mouseEntered(with event: NSEvent) { hover = true }
    override func mouseExited(with event: NSEvent) { hover = false }
    override var mouseDownCanMoveWindow: Bool { return false }
    override func mouseDown(with event: NSEvent) { onClick?() }

    override func layout() {
        super.layout()
        let h = bounds.height, w = bounds.width
        art.frame = NSRect(x: 8, y: (h - 36) / 2, width: 36, height: 36)
        let bw: CGFloat = badge.stringValue.isEmpty ? 0 : 64
        badge.frame = NSRect(x: w - bw - 10, y: (h - 14) / 2, width: bw, height: 14)
        let x: CGFloat = 54
        titleL.frame = NSRect(x: x, y: h / 2 - 18, width: max(w - x - bw - 18, 20), height: 18)
        subL.frame = NSRect(x: x, y: h / 2 + 1, width: max(w - x - bw - 18, 20), height: 16)
    }
}

/// The drop-down that shows the results.
final class SearchResultsView: FlippedView {
    var onSelect: ((SearchRow) -> Void)?
    var maxHeight: CGFloat = 520
    private let scroll = NSScrollView()
    private let doc = FlippedView()
    private var rows: [SearchRow] = []
    private var rowViews: [ResultRowView?] = []
    private var selectable: [Int] = []
    private var sel = -1
    private var contentH: CGFloat = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 0.07, green: 0.07, blue: 0.19, alpha: 0.97).cgColor
        layer?.cornerRadius = 18
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(white: 1, alpha: 0.16).cgColor
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.5
        layer?.shadowRadius = 24
        layer?.shadowOffset = CGSize(width: 0, height: -10)
        scroll.documentView = doc
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.scrollerKnobStyle = .light
        addSubview(scroll)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var isOpen: Bool { return !isHidden }
    func hide() { isHidden = true }

    func setRows(_ new: [SearchRow]) {
        for v in doc.subviews { v.removeFromSuperview() }
        rows = new
        rowViews = []
        selectable = []
        sel = -1
        for (i, r) in new.enumerated() {
            var v: ResultRowView? = nil
            switch r {
            case .track(let t, let src):
                v = ResultRowView(title: t.title, subtitle: t.artist.isEmpty ? t.album : t.artist,
                                  badge: src == "Library" ? "" : "YouTube", art: t, symbol: nil)
            case .album(let a):
                let pseudo = Track(id: "album:" + a.url, kind: .youtube, title: a.title, artist: a.artist, album: "",
                                   duration: 0, artURL: a.thumb)
                let sub = a.count > 0 ? "\(a.artist.isEmpty ? "Album" : a.artist) · \(a.count) songs" : (a.artist.isEmpty ? "Album" : a.artist)
                v = ResultRowView(title: a.title, subtitle: sub, badge: "ALBUM", art: a.thumb == nil ? nil : pseudo,
                                  symbol: "square.stack.fill")
            case .link(let u):
                v = ResultRowView(title: "Play this YouTube link", subtitle: u, badge: "", art: nil, symbol: "link")
            case .header, .status:
                break
            }
            if let v = v {
                v.onClick = { [weak self] in self?.onSelect?(r) }
                doc.addSubview(v)
                selectable.append(i)
            }
            rowViews.append(v)
        }
        // headers and status lines are plain labels
        for (i, r) in new.enumerated() {
            switch r {
            case .header(let t):
                let l = makeLabel(11, weight: .bold, color: Theme.dim)
                l.stringValue = t.uppercased()
                l.tag = i
                doc.addSubview(l)
            case .status(let t):
                let l = makeLabel(12.5, weight: .medium, color: Theme.dim)
                l.stringValue = t
                l.tag = i
                doc.addSubview(l)
            default:
                break
            }
        }
        relayout()
        isHidden = new.isEmpty
        if let first = selectable.first, case .track = new[first] { /* nothing selected until arrows are used */ }
    }

    func move(_ d: Int) {
        if selectable.isEmpty { return }
        if sel >= 0, let v = rowViews[selectable[sel]] { v.highlighted = false }
        sel = sel < 0 ? (d > 0 ? 0 : selectable.count - 1) : (sel + d + selectable.count) % selectable.count
        if let v = rowViews[selectable[sel]] {
            v.highlighted = true
            doc.scrollToVisible(v.frame.insetBy(dx: 0, dy: -30))
        }
    }

    /// Returns true when something was highlighted and has been chosen.
    func activateSelection() -> Bool {
        if sel < 0 || sel >= selectable.count { return false }
        onSelect?(rows[selectable[sel]])
        return true
    }

    private var targetWidth: CGFloat { return bounds.width }

    private func relayout() {
        let w = bounds.width
        var y: CGFloat = 8
        for (i, r) in rows.enumerated() {
            switch r {
            case .header:
                y += i == 0 ? 2 : 8
                if let l = doc.subviews.first(where: { $0 is NSTextField && ($0 as? NSTextField)?.tag == i }) {
                    l.frame = NSRect(x: 16, y: y, width: max(w - 32, 20), height: 16)
                }
                y += 20
            case .status:
                if let l = doc.subviews.first(where: { $0 is NSTextField && ($0 as? NSTextField)?.tag == i }) {
                    l.frame = NSRect(x: 16, y: y + 4, width: max(w - 32, 20), height: 18)
                }
                y += 30
            default:
                rowViews[i]?.frame = NSRect(x: 6, y: y, width: max(w - 12, 20), height: 48)
                y += 50
            }
        }
        contentH = y + 8
        doc.frame = NSRect(x: 0, y: 0, width: w, height: contentH)
        let h = min(contentH, maxHeight)
        if abs(frame.height - h) > 0.5 { setFrameSize(NSSize(width: w, height: h)) }
        scroll.frame = bounds
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        scroll.frame = bounds
    }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        if abs(doc.frame.width - bounds.width) > 0.5 {
            relayout()
        }
    }
}

/// Connects a search bar to a results drop-down and does the actual searching.
final class SearchSession {
    let bar: SearchBar
    let panel: SearchResultsView
    var library: () -> [Track] = { [] }
    var onTrack: ((Track, [Track], String) -> Void)?
    var onAlbum: ((YouTube.AlbumResult) -> Void)?
    var onLink: ((String) -> Void)?
    var onYouTubeSongs: (([Track], String) -> Void)?

    private var token = 0
    private var libHits: [Track] = []
    private var songs: [Track] = []
    private var albums: [YouTube.AlbumResult] = []
    private var status = ""
    private var query = ""
    private var debounce: DispatchWorkItem?

    init(bar: SearchBar, panel: SearchResultsView) {
        self.bar = bar
        self.panel = panel
        bar.onChange = { [weak self] t in self?.textChanged(t) }
        bar.onSubmit = { [weak self] t in self?.submitted(t) }
        bar.onNavigate = { [weak panel] d in panel?.move(d) }
        bar.onEscape = { [weak self] in self?.close(clear: false) }
        panel.onSelect = { [weak self] row in self?.choose(row) }
    }

    func close(clear: Bool) {
        debounce?.cancel()
        token += 1
        panel.hide()
        if clear { bar.stringValue = "" }
        bar.blur()
    }

    private func isLink(_ q: String) -> Bool {
        return YouTube.videoID(from: q) != nil || q.lowercased().hasPrefix("http")
    }

    private func textChanged(_ text: String) {
        let q = text.trimmed
        debounce?.cancel()
        token += 1
        query = q
        songs = []
        albums = []
        status = ""
        if q.isEmpty {
            panel.hide()
            return
        }
        if isLink(q) {
            panel.setRows([.link(q)])
            return
        }
        libHits = SearchSession.match(q, in: library(), limit: 12)
        if q.count >= 2 {
            status = "Searching YouTube…"
            let tok = token
            let w = DispatchWorkItem { [weak self] in self?.runYouTube(q, tok) }
            debounce = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: w)
        }
        render()
    }

    private func submitted(_ text: String) {
        if panel.activateSelection() { return }
        let q = text.trimmed
        if q.isEmpty { return }
        if isLink(q) { onLink?(q); close(clear: true); return }
        debounce?.cancel()
        token += 1
        query = q
        status = "Searching YouTube…"
        render()
        runYouTube(q, token)
    }

    private func runYouTube(_ q: String, _ tok: Int) {
        if tok != token { return }
        YouTube.search(q, limit: 15) { [weak self] result in
            guard let self = self, tok == self.token else { return }
            switch result {
            case .success(let ts):
                self.songs = ts
                self.onYouTubeSongs?(ts, q)
            case .failure(let e):
                self.songs = []
                self.status = e.message
            }
            if case .success = result { self.status = "Looking for albums…" }
            self.render()
            YouTube.searchAlbums(q) { [weak self] albums in
                guard let self = self, tok == self.token else { return }
                self.albums = albums
                if !self.songs.isEmpty || !albums.isEmpty { self.status = "" }
                self.render()
            }
        }
    }

    private func render() {
        var rows: [SearchRow] = []
        if !libHits.isEmpty {
            rows.append(.header("In your library"))
            for t in libHits { rows.append(.track(t, "Library")) }
        }
        if !albums.isEmpty {
            rows.append(.header("Albums on YouTube"))
            for a in albums { rows.append(.album(a)) }
        }
        if !songs.isEmpty {
            rows.append(.header("Songs on YouTube"))
            for t in songs { rows.append(.track(t, "YouTube")) }
        }
        if !status.isEmpty {
            rows.append(.status(status))
        } else if rows.isEmpty {
            rows.append(.status("No results for “" + query + "”"))
        }
        panel.setRows(rows)
    }

    private func choose(_ row: SearchRow) {
        switch row {
        case .track(let t, let src):
            onTrack?(t, src == "Library" ? libHits : songs, src)
        case .album(let a):
            onAlbum?(a)
        case .link(let u):
            onLink?(u)
        default:
            return
        }
        close(clear: true)
    }

    /// Every word must appear in title / artist / album; title and artist starts rank first.
    static func match(_ q: String, in tracks: [Track], limit: Int) -> [Track] {
        let words = q.lowercased().split(separator: " ").map(String.init)
        if words.isEmpty { return [] }
        var scored: [(Int, Track)] = []
        for t in tracks {
            let title = t.title.lowercased(), artist = t.artist.lowercased(), album = t.album.lowercased()
            var score = 0
            var ok = true
            for w in words {
                if title.hasPrefix(w) { score += 4 }
                else if title.contains(w) { score += 3 }
                else if artist.hasPrefix(w) { score += 3 }
                else if artist.contains(w) { score += 2 }
                else if album.contains(w) { score += 1 }
                else { ok = false; break }
            }
            if ok { scored.append((score, t)) }
        }
        scored.sort { $0.0 > $1.0 }
        return scored.prefix(limit).map { $0.1 }
    }
}
