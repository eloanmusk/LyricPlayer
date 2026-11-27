import AppKit
import QuartzCore

// MARK: - Right panel (Up Next / Lyrics / History)

final class RightPanel: FlippedView {
    let tabs = TabsView(titles: ["Up Next", "Lyrics", "History"])
    let queue = TrackListView(frame: .zero)
    let history = TrackListView(frame: .zero)
    let lyrics = LyricsView(frame: .zero)
    let earlier = IconButton(symbol: "minus", size: 11)
    let later = IconButton(symbol: "plus", size: 11)
    let find = IconButton(symbol: "magnifyingglass", size: 13)

    // queue toolbar
    let queueBtn = PillButton(title: "Main ▾")
    let shuffleUp = IconButton(symbol: "shuffle", size: 13)
    let clearUp = IconButton(symbol: "xmark.circle", size: 14)
    private let infoL = makeLabel(11, color: Theme.dim)
    private let queueBar = FlippedView()

    private let offsetL = makeLabel(11, weight: .medium, color: Theme.dim, align: .center)
    private let sourceL = makeLabel(11, color: Theme.dim)
    private let tools = FlippedView()
    private(set) var tab = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = Theme.card.cgColor
        layer?.cornerRadius = 18
        layer?.borderWidth = 1
        layer?.borderColor = Theme.stroke.cgColor

        queue.rowHeight = 56
        queue.emptyMessage = "Nothing queued yet.\nRight-click a song → Add to Queue."
        queue.reorderable = true
        queue.acceptsDrops = true
        queue.allowsMultiple = true
        queue.removeTitle = "Remove"
        history.rowHeight = 56
        history.emptyMessage = "Songs you have played in this queue show up here."

        lyrics.centered = true
        lyrics.fontSize = 20
        lyrics.focus = 0.55
        lyrics.spacing = 12
        lyrics.isHidden = true
        history.isHidden = true
        earlier.toolTip = "Show lyrics earlier  ( [ )"
        later.toolTip = "Show lyrics later  ( ] )"
        find.toolTip = "Search lyrics on LRCLIB"
        shuffleUp.toolTip = "Shuffle what's coming up (history stays put)"
        clearUp.toolTip = "Clear upcoming"
        shuffleUp.circle = true
        clearUp.circle = true
        tools.isHidden = true
        for v in [offsetL, sourceL, earlier, later, find] as [NSView] { tools.addSubview(v) }
        for v in [queueBtn, shuffleUp, clearUp, infoL] as [NSView] { queueBar.addSubview(v) }
        tabs.onSelect = { [weak self] i in self?.select(i) }
        for v in [tabs, queueBar, queue, history, lyrics, tools] as [NSView] { addSubview(v) }
        setOffset(0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func select(_ i: Int) {
        tab = i
        tabs.select(i)
        queueBar.isHidden = i != 0
        queue.isHidden = i != 0
        lyrics.isHidden = i != 1
        tools.isHidden = i != 1
        history.isHidden = i != 2
    }

    func setOffset(_ s: Double) {
        offsetL.stringValue = s == 0 ? "sync 0.0s" : String(format: "sync %+.2fs", s)
    }

    func setSource(_ s: String) { sourceL.stringValue = s }

    func setQueueInfo(name: String, info: String) {
        queueBtn.retitle(name + " ▾")
        infoL.stringValue = info
        queueBar.needsLayout = true
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        tabs.frame = NSRect(x: 14, y: 12, width: w - 28, height: 34)

        queueBar.frame = NSRect(x: 12, y: 50, width: w - 24, height: 52)
        let bw = queueBar.bounds.width
        queueBtn.frame.origin = NSPoint(x: 0, y: 2)
        clearUp.frame = NSRect(x: bw - 34, y: 0, width: 32, height: 32)
        shuffleUp.frame = NSRect(x: bw - 70, y: 0, width: 32, height: 32)
        infoL.frame = NSRect(x: 4, y: 34, width: bw - 8, height: 16)

        let toolsH: CGFloat = 40
        queue.frame = NSRect(x: 6, y: 106, width: w - 12, height: max(h - 112, 10))
        history.frame = NSRect(x: 6, y: 54, width: w - 12, height: max(h - 60, 10))
        lyrics.frame = NSRect(x: 6, y: 54, width: w - 12, height: max(h - 54 - toolsH - 8, 10))
        tools.frame = NSRect(x: 12, y: h - toolsH - 6, width: w - 24, height: toolsH)
        let tw = tools.bounds.width
        sourceL.frame = NSRect(x: 4, y: 12, width: max(tw - 190, 20), height: 16)
        find.frame = NSRect(x: tw - 34, y: 4, width: 32, height: 32)
        later.frame = NSRect(x: tw - 34 - 34, y: 4, width: 32, height: 32)
        offsetL.frame = NSRect(x: tw - 34 - 34 - 74, y: 12, width: 74, height: 16)
        earlier.frame = NSRect(x: tw - 34 - 34 - 74 - 34, y: 4, width: 32, height: 32)
    }
}

// MARK: - Main container (manual layout)

final class MainContainer: FlippedView {
    var sidebar: NSView?
    var pages: [NSView] = []
    var right: NSView?
    var mini: NSView?
    var searchBar: NSView?
    var searchPanel: SearchResultsView?
    var showRight = true {
        didSet {
            right?.isHidden = !showRight
            needsLayout = true
        }
    }
    var showMini = false {
        didSet {
            mini?.isHidden = !showMini
            needsLayout = true
        }
    }

    let sidebarW: CGFloat = 244
    let rightW: CGFloat = 340
    let miniH: CGFloat = 80

    override func layout() {
        super.layout()
        let W = bounds.width, H = bounds.height
        sidebar?.frame = NSRect(x: 0, y: 0, width: sidebarW, height: H)
        right?.frame = NSRect(x: W - rightW - 14, y: 14, width: rightW, height: max(H - 28, 10))
        let cw = showRight ? max(W - sidebarW - rightW - 28, 100) : max(W - sidebarW, 100)
        let bottom: CGFloat = showMini ? miniH + 24 : 0
        for p in pages { p.frame = NSRect(x: sidebarW, y: 0, width: cw, height: max(H - bottom, 10)) }
        mini?.frame = NSRect(x: sidebarW + 14, y: H - miniH - 14, width: max(cw - 28, 100), height: miniH)
        if let b = searchBar {
            let bw = max(min(cw - 28 - 84, 560), 220)
            b.frame = NSRect(x: sidebarW + 28, y: 8, width: bw, height: 38)
            if let sp = searchPanel {
                let pw = min(max(bw, 500), max(cw - 56, 260))
                sp.maxHeight = max(min(520, H - 80), 160)
                sp.setFrameOrigin(NSPoint(x: b.frame.minX, y: b.frame.maxY + 8))
                sp.setFrameSize(NSSize(width: pw, height: sp.frame.height))
            }
        }
    }
}
