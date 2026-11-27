import AppKit
import QuartzCore

// MARK: - Resume card

final class ResumeCard: FlippedView {
    var onClick: (() -> Void)?
    private let art = NSView()
    private let kickerL = makeLabel(12, weight: .semibold, color: Theme.accent)
    private let titleL = makeLabel(19, weight: .bold)
    private let detailL = makeLabel(12.5, color: Theme.dim)
    private let playBtn = NSView()
    private let playIcon = NSImageView()
    private var representedID = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 20
        layer?.backgroundColor = NSColor(white: 1, alpha: 0.09).cgColor
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(white: 1, alpha: 0.14).cgColor
        art.wantsLayer = true
        art.layer?.cornerRadius = 12
        art.layer?.masksToBounds = true
        art.layer?.backgroundColor = Theme.accentDeep.withAlphaComponent(0.35).cgColor
        playBtn.wantsLayer = true
        playBtn.layer?.backgroundColor = NSColor.white.cgColor
        playBtn.layer?.cornerRadius = 25
        playIcon.image = symbolImage("play.fill", size: 18, weight: .bold)
        playIcon.contentTintColor = NSColor(srgbRed: 0.12, green: 0.10, blue: 0.40, alpha: 1)
        playBtn.addSubview(playIcon)
        kickerL.stringValue = "Resume last session"
        for v in [art, kickerL, titleL, detailL, playBtn] as [NSView] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var mouseDownCanMoveWindow: Bool { return false }
    override func mouseDown(with event: NSEvent) { onClick?() }

    func set(kicker: String, title: String, detail: String, track: Track?) {
        kickerL.stringValue = kicker
        titleL.stringValue = title
        detailL.stringValue = detail
        guard let t = track else {
            representedID = ""
            setLayerImage(art, nil)
            return
        }
        if representedID == t.id { return }
        representedID = t.id
        if let img = ThumbCache.shared.cached(t) {
            setLayerImage(art, img)
        } else {
            setLayerImage(art, nil)
            ThumbCache.shared.load(t) { [weak self] img in
                guard let self = self, self.representedID == t.id else { return }
                setLayerImage(self.art, img, fade: true)
            }
        }
    }

    override func layout() {
        super.layout()
        let h = bounds.height, w = bounds.width
        let a = h - 24
        art.frame = NSRect(x: 12, y: 12, width: a, height: a)
        let tx = 12 + a + 16
        let tw = max(w - tx - 90, 40)
        kickerL.frame = NSRect(x: tx, y: 16, width: tw, height: 16)
        titleL.frame = NSRect(x: tx, y: 34, width: tw, height: 24)
        detailL.frame = NSRect(x: tx, y: 62, width: tw, height: 18)
        playBtn.frame = NSRect(x: w - 74, y: (h - 50) / 2, width: 50, height: 50)
        playIcon.frame = NSRect(x: 13, y: 13, width: 24, height: 24)
    }
}

// MARK: - Mood tile

final class MoodTile: FlippedView {
    var onClick: (() -> Void)?
    private let grad = CAGradientLayer()
    private let icon = NSImageView()
    private let titleL = makeLabel(15, weight: .bold)
    private let subL = makeLabel(11, color: NSColor(white: 1, alpha: 0.82))

    init(mood: Mood, suggested: Bool) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.masksToBounds = true
        let pair = MoodTile.colors(mood)
        grad.colors = [pair.0.cgColor, pair.1.cgColor]
        grad.startPoint = CGPoint(x: 0, y: 0)
        grad.endPoint = CGPoint(x: 1, y: 1)
        layer?.addSublayer(grad)
        icon.image = symbolImage(mood.symbol, size: 18, weight: .semibold)
        icon.contentTintColor = .white
        titleL.stringValue = mood.title
        subL.stringValue = suggested ? "Suggested now" : MoodTile.blurb(mood)
        for v in [icon, titleL, subL] as [NSView] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    static func colors(_ m: Mood) -> (NSColor, NSColor) {
        switch m {
        case .taste:
            return (NSColor(srgbRed: 0.40, green: 0.34, blue: 0.93, alpha: 1), NSColor(srgbRed: 0.70, green: 0.46, blue: 0.98, alpha: 1))
        case .chill:
            return (NSColor(srgbRed: 0.10, green: 0.50, blue: 0.72, alpha: 1), NSColor(srgbRed: 0.30, green: 0.78, blue: 0.82, alpha: 1))
        case .energize:
            return (NSColor(srgbRed: 0.95, green: 0.45, blue: 0.22, alpha: 1), NSColor(srgbRed: 0.93, green: 0.28, blue: 0.52, alpha: 1))
        case .lateNight:
            return (NSColor(srgbRed: 0.08, green: 0.09, blue: 0.33, alpha: 1), NSColor(srgbRed: 0.36, green: 0.20, blue: 0.62, alpha: 1))
        case .discover:
            return (NSColor(srgbRed: 0.10, green: 0.58, blue: 0.44, alpha: 1), NSColor(srgbRed: 0.26, green: 0.76, blue: 0.62, alpha: 1))
        }
    }

    static func blurb(_ m: Mood) -> String {
        switch m {
        case .taste: return "Picked for you"
        case .chill: return "Slow & soft"
        case .energize: return "Up-tempo"
        case .lateNight: return "Quiet hours"
        case .discover: return "Not played yet"
        }
    }

    override var mouseDownCanMoveWindow: Bool { return false }
    override func mouseDown(with event: NSEvent) { onClick?() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        grad.frame = bounds
        CATransaction.commit()
        icon.frame = NSRect(x: 14, y: 12, width: 24, height: 22)
        titleL.frame = NSRect(x: 14, y: bounds.height - 44, width: max(bounds.width - 24, 10), height: 20)
        subL.frame = NSRect(x: 14, y: bounds.height - 25, width: max(bounds.width - 24, 10), height: 15)
    }
}

// MARK: - Shelf card + shelf row

final class ShelfCard: FlippedView {
    var onClick: (() -> Void)?
    private let art = NSView()
    private let titleL = makeLabel(13, weight: .semibold)
    private let subL = makeLabel(12, color: Theme.dim)
    private let reasonL = makeLabel(11, color: Theme.accent)
    private var rep = ""

    init(card: Card) {
        super.init(frame: .zero)
        art.wantsLayer = true
        art.layer?.cornerRadius = 12
        art.layer?.masksToBounds = true
        art.layer?.backgroundColor = NSColor(white: 1, alpha: 0.08).cgColor
        titleL.stringValue = card.title.isEmpty ? "Untitled" : card.title
        subL.stringValue = card.subtitle
        reasonL.stringValue = card.reason
        reasonL.maximumNumberOfLines = 2
        reasonL.lineBreakMode = .byWordWrapping
        reasonL.alphaValue = 0.9
        for v in [art, titleL, subL, reasonL] as [NSView] { addSubview(v) }
        let t = card.track
        rep = t.id
        if let img = ThumbCache.shared.cached(t) {
            setLayerImage(art, img)
        } else {
            ThumbCache.shared.load(t) { [weak self] img in
                guard let self = self, self.rep == t.id else { return }
                setLayerImage(self.art, img, fade: true)
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var mouseDownCanMoveWindow: Bool { return false }
    override func mouseDown(with event: NSEvent) { onClick?() }

    override func layout() {
        super.layout()
        let w = bounds.width
        art.frame = NSRect(x: 0, y: 0, width: w, height: w)
        titleL.frame = NSRect(x: 2, y: w + 8, width: w - 4, height: 17)
        subL.frame = NSRect(x: 2, y: w + 26, width: w - 4, height: 15)
        reasonL.frame = NSRect(x: 2, y: w + 44, width: w - 4, height: 30)
    }
}

final class ShelfView: FlippedView {
    static let cardW: CGFloat = 150
    static let gap: CGFloat = 14
    static let height: CGFloat = 276

    var onCard: ((Int) -> Void)?
    var onPlayAll: (() -> Void)?
    private let titleL = makeLabel(20, weight: .bold)
    private let playAll = PillButton(title: "Play All", symbol: "play.fill")
    private let hscroll = HScroll()
    private let doc = FlippedView()
    private var cards: [ShelfCard] = []

    init(shelf: Shelf) {
        super.init(frame: .zero)
        titleL.stringValue = shelf.title
        playAll.onTap = { [weak self] in self?.onPlayAll?() }
        hscroll.documentView = doc
        hscroll.drawsBackground = false
        hscroll.hasHorizontalScroller = true
        hscroll.hasVerticalScroller = false
        hscroll.autohidesScrollers = true
        hscroll.scrollerStyle = .overlay
        hscroll.scrollerKnobStyle = .light
        for (i, c) in shelf.cards.enumerated() {
            let v = ShelfCard(card: c)
            v.onClick = { [weak self] in self?.onCard?(i) }
            doc.addSubview(v)
            cards.append(v)
        }
        for v in [titleL, playAll, hscroll] as [NSView] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let pad: CGFloat = 28
        titleL.frame = NSRect(x: pad, y: 2, width: max(bounds.width - pad * 2 - 110, 40), height: 26)
        playAll.frame.origin = NSPoint(x: bounds.width - pad - playAll.frame.width, y: 2)
        let rowH = ShelfView.height - 40
        hscroll.frame = NSRect(x: 0, y: 40, width: bounds.width, height: rowH)
        let step = ShelfView.cardW + ShelfView.gap
        doc.frame = NSRect(x: 0, y: 0, width: pad * 2 + CGFloat(cards.count) * step, height: rowH - 14)
        for (i, c) in cards.enumerated() {
            c.frame = NSRect(x: pad + CGFloat(i) * step, y: 0, width: ShelfView.cardW, height: rowH - 18)
        }
    }
}

// MARK: - Home page

final class HomePage: FlippedView {
    var onResume: (() -> Void)?
    var onMood: ((Mood) -> Void)?
    var onCard: ((Shelf, Int) -> Void)?
    var onPlayAll: ((Shelf) -> Void)?

    private let scroll = NSScrollView()
    private let content = FlippedView()
    private let greetL = makeLabel(30, weight: .bold)
    private let subL = makeLabel(13, color: Theme.dim)
    private let resume = ResumeCard(frame: .zero)
    private let emptyL = makeLabel(14, weight: .medium, color: Theme.dim)
    private var tiles: [MoodTile] = []
    private var shelfViews: [ShelfView] = []
    private let moods: [Mood] = [.taste, .chill, .energize, .lateNight, .discover]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scroll.documentView = content
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.scrollerKnobStyle = .light
        addSubview(scroll)
        resume.onClick = { [weak self] in self?.onResume?() }
        emptyL.alignment = .left
        emptyL.stringValue = "Your shelves fill up as you listen. Add music from the Library page to get started."
        for v in [greetL, subL, resume, emptyL] as [NSView] { content.addSubview(v) }
        rebuildTiles()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setGreeting(_ g: String, sub: String) {
        greetL.stringValue = g
        subL.stringValue = sub
    }

    /// Re-marks which mood tile is "suggested" for the current time of day.
    func refreshTiles() { rebuildTiles() }

    func setResume(kicker: String, title: String, detail: String, track: Track?) {
        resume.set(kicker: kicker, title: title, detail: detail, track: track)
    }

    private func rebuildTiles() {
        for t in tiles { t.removeFromSuperview() }
        tiles = []
        let auto = Mood.auto(bucket: DayPart.bucket())
        for m in moods {
            let tile = MoodTile(mood: m, suggested: m == auto && m != .taste)
            tile.onClick = { [weak self] in self?.onMood?(m) }
            content.addSubview(tile)
            tiles.append(tile)
        }
        needsLayout = true
    }

    func setShelves(_ shelves: [Shelf]) {
        for v in shelfViews { v.removeFromSuperview() }
        shelfViews = []
        for sh in shelves {
            let v = ShelfView(shelf: sh)
            v.onCard = { [weak self] i in self?.onCard?(sh, i) }
            v.onPlayAll = { [weak self] in self?.onPlayAll?(sh) }
            content.addSubview(v)
            shelfViews.append(v)
        }
        emptyL.isHidden = !shelves.isEmpty
        needsLayout = true
    }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        let W = bounds.width
        let pad: CGFloat = 28
        greetL.frame = NSRect(x: pad, y: 52, width: max(W - pad * 2, 100), height: 38)
        subL.frame = NSRect(x: pad, y: 92, width: max(W - pad * 2, 100), height: 18)
        resume.frame = NSRect(x: pad, y: 124, width: max(W - pad * 2, 100), height: 96)

        let count = max(tiles.count, 1)
        let gap: CGFloat = 10
        let tw = max((W - pad * 2 - gap * CGFloat(count - 1)) / CGFloat(count), 60)
        for (i, t) in tiles.enumerated() {
            t.frame = NSRect(x: pad + CGFloat(i) * (tw + gap), y: 232, width: tw, height: 84)
        }
        var y: CGFloat = 340
        if shelfViews.isEmpty {
            emptyL.frame = NSRect(x: pad, y: y, width: max(W - pad * 2, 100), height: 20)
            y += 60
        }
        for v in shelfViews {
            v.frame = NSRect(x: 0, y: y, width: W, height: ShelfView.height)
            y += ShelfView.height + 10
        }
        content.frame = NSRect(x: 0, y: 0, width: W, height: max(y + 100, bounds.height))
    }
}

// MARK: - Mini player (always visible outside the Now Playing page)

final class MiniPlayer: FlippedView, PlayerSurface {
    var onOpen: (() -> Void)?
    var onPlay: (() -> Void)?
    var onNext: (() -> Void)?
    var onPrev: (() -> Void)?
    var onQueue: (() -> Void)?
    var onSeek: ((Double) -> Void)?

    private let art = NSView()
    private let titleL = makeLabel(14, weight: .semibold)
    private let artistL = makeLabel(12, color: Theme.dim)
    private let chipL = makeLabel(11, weight: .medium, color: Theme.dim)
    private let queueL = makeLabel(11, color: Theme.dim, align: .right)
    private let prev = IconButton(symbol: "backward.fill", size: 14)
    private let play = IconButton(symbol: "play.fill", size: 17)
    private let next = IconButton(symbol: "forward.fill", size: 14)
    private let queueBtn = IconButton(symbol: "list.bullet", size: 14)
    private let slider = SliderView(frame: .zero)
    private var lyricState: LyricState = .none
    private var line: String?
    private var textW: CGFloat = 200

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 18
        layer?.backgroundColor = NSColor(srgbRed: 0.06, green: 0.07, blue: 0.20, alpha: 0.80).cgColor
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(white: 1, alpha: 0.14).cgColor
        art.wantsLayer = true
        art.layer?.cornerRadius = 9
        art.layer?.masksToBounds = true
        art.layer?.backgroundColor = NSColor(white: 1, alpha: 0.10).cgColor
        play.circle = true
        prev.circle = true
        next.circle = true
        queueBtn.circle = true
        queueBtn.toolTip = "Show Up Next"
        slider.trackHeight = 3
        slider.onCommit = { [weak self] v in self?.onSeek?(v) }
        prev.target = self
        prev.action = #selector(tapPrev)
        play.target = self
        play.action = #selector(tapPlay)
        next.target = self
        next.action = #selector(tapNext)
        queueBtn.target = self
        queueBtn.action = #selector(tapQueue)
        titleL.stringValue = "Nothing playing"
        for v in [art, titleL, artistL, chipL, queueL, prev, play, next, queueBtn, slider] as [NSView] { addSubview(v) }
        refreshChip()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func tapPrev() { onPrev?() }
    @objc private func tapPlay() { onPlay?() }
    @objc private func tapNext() { onNext?() }
    @objc private func tapQueue() { onQueue?() }

    override var mouseDownCanMoveWindow: Bool { return false }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if p.x < 72 + textW && p.y < 60 { onOpen?() }
    }

    // PlayerSurface
    func showTrack(_ t: Track?) {
        guard let t = t else {
            titleL.stringValue = "Nothing playing"
            artistL.stringValue = ""
            return
        }
        titleL.stringValue = t.title.isEmpty ? "Loading…" : t.title
        artistL.stringValue = t.subtitle
        line = nil
        refreshChip()
    }

    func showArt(_ img: NSImage?) { setLayerImage(art, img, fade: true) }

    func showTime(_ t: Double, _ d: Double) {
        if !slider.dragging { slider.value = d > 0 ? min(max(t / d, 0), 1) : 0 }
    }

    func showPlaying(_ p: Bool) { play.symbol = p ? "pause.fill" : "play.fill" }

    func showLyricState(_ s: LyricState) {
        lyricState = s
        if s != .synced { line = nil }
        refreshChip()
    }

    func showQueueInfo(_ s: String) { queueL.stringValue = s }

    /// Current lyric line (synced lyrics only); called from the 10 Hz tick, so only touch the label on change.
    func setLine(_ s: String?) {
        if s == line { return }
        line = s
        refreshChip()
    }

    private func refreshChip() {
        switch lyricState {
        case .synced:
            if let l = line, !l.isEmpty {
                chipL.stringValue = "♪ " + l
            } else {
                chipL.stringValue = "♪ Synced lyrics"
            }
            chipL.textColor = Theme.accent
        case .plain:
            chipL.stringValue = "Lyrics (not synced)"
            chipL.textColor = Theme.dim
        case .searching:
            chipL.stringValue = "Searching lyrics…"
            chipL.textColor = Theme.dim
        case .none:
            chipL.stringValue = "No lyrics"
            chipL.textColor = Theme.dim
        }
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        art.frame = NSRect(x: 12, y: 10, width: 52, height: 52)
        textW = max(w * 0.36, 150)
        titleL.frame = NSRect(x: 74, y: 10, width: textW, height: 18)
        artistL.frame = NSRect(x: 74, y: 28, width: textW, height: 16)
        chipL.frame = NSRect(x: 74, y: 46, width: textW, height: 15)

        let cx = 74 + textW + 14
        prev.frame = NSRect(x: cx, y: 16, width: 34, height: 34)
        play.frame = NSRect(x: cx + 38, y: 12, width: 42, height: 42)
        next.frame = NSRect(x: cx + 84, y: 16, width: 34, height: 34)

        queueBtn.frame = NSRect(x: w - 44, y: 17, width: 32, height: 32)
        let qx = cx + 124
        queueL.frame = NSRect(x: qx, y: 25, width: max(w - 52 - qx, 20), height: 16)
        slider.frame = NSRect(x: 74, y: 62, width: max(w - 74 - 16, 20), height: 14)
    }
}
