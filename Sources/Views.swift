import AppKit
import QuartzCore

// MARK: - Base views & helpers

class LayoutView: NSView {
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }
}

class FlippedView: LayoutView {
    override var isFlipped: Bool { return true }
}

/// Menu item that runs a closure.
final class ActionItem: NSMenuItem {
    private var handler: (() -> Void)?

    convenience init(_ title: String, _ handler: @escaping () -> Void) {
        self.init(title: title, action: #selector(ActionItem.fire), keyEquivalent: "")
        self.handler = handler
        self.target = self
    }

    @objc func fire() { handler?() }
}

/// Horizontal scroller that hands vertical swipes to the page behind it.
final class HScroll: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) {
            nextResponder?.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

func symbolImage(_ name: String, size: CGFloat, weight: NSFont.Weight = .regular) -> NSImage? {
    guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
    return img.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: weight))
}

func makeLabel(_ size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .white,
               align: NSTextAlignment = .left) -> NSTextField {
    let l = NSTextField(labelWithString: "")
    l.font = NSFont.systemFont(ofSize: size, weight: weight)
    l.textColor = color
    l.alignment = align
    l.lineBreakMode = .byTruncatingTail
    l.isBordered = false
    l.drawsBackground = false
    return l
}

/// Shows an image on a plain view, cropped to fill (cheaper and neater than NSImageView for square art).
func setLayerImage(_ v: NSView, _ img: NSImage?, fade: Bool = false) {
    v.wantsLayer = true
    guard let layer = v.layer else { return }
    layer.contentsGravity = .resizeAspectFill
    if fade {
        let tr = CATransition()
        tr.duration = 0.35
        tr.type = .fade
        layer.add(tr, forKey: "fade")
    }
    layer.contents = img?.cgImage(forProposedRect: nil, context: nil, hints: nil)
}

// MARK: - Buttons

final class IconButton: NSButton {
    var symbol: String { didSet { applyImage() } }
    var pointSize: CGFloat { didSet { applyImage() } }
    var circle = false { didSet { needsLayout = true } }
    var tint: NSColor = .white { didSet { contentTintColor = tint } }
    private let weightValue: NSFont.Weight
    private var hovering = false { didSet { updateBackground() } }
    private var area: NSTrackingArea?

    init(symbol: String, size: CGFloat = 18, weight: NSFont.Weight = .semibold) {
        self.symbol = symbol
        self.pointSize = size
        self.weightValue = weight
        super.init(frame: NSRect(x: 0, y: 0, width: 40, height: 40))
        isBordered = false
        setButtonType(.momentaryChange)
        imagePosition = .imageOnly
        imageScaling = .scaleNone
        focusRingType = .none
        title = ""
        wantsLayer = true
        contentTintColor = tint
        applyImage()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var mouseDownCanMoveWindow: Bool { return false }

    private func applyImage() {
        image = symbolImage(symbol, size: pointSize, weight: weightValue)
    }

    private func updateBackground() {
        layer?.backgroundColor = hovering ? NSColor(white: 1, alpha: 0.12).cgColor : NSColor.clear.cgColor
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = circle ? min(bounds.width, bounds.height) / 2 : 8
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let a = area { removeTrackingArea(a) }
        let a = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(a)
        area = a
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
}

final class PillButton: NSButton {
    var onTap: (() -> Void)?
    private var hovering = false {
        didSet { layer?.backgroundColor = NSColor(white: 1, alpha: hovering ? 0.22 : 0.12).cgColor }
    }
    private var area: NSTrackingArea?

    init(title: String, symbol: String? = nil) {
        super.init(frame: NSRect(x: 0, y: 0, width: 90, height: 28))
        isBordered = false
        setButtonType(.momentaryChange)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.backgroundColor = NSColor(white: 1, alpha: 0.12).cgColor
        focusRingType = .none
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.white
        ])
        if let s = symbol {
            image = symbolImage(s, size: 12, weight: .semibold)
            imagePosition = .imageLeading
            contentTintColor = .white
        }
        target = self
        action = #selector(tapped)
        resize()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func tapped() { onTap?() }

    private func resize() {
        sizeToFit()
        var f = frame
        f.size.width = min(f.size.width + 24, 230)
        f.size.height = 28
        frame = f
    }

    func retitle(_ s: String) {
        attributedTitle = NSAttributedString(string: s, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.white
        ])
        resize()
    }

    override var mouseDownCanMoveWindow: Bool { return false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let a = area { removeTrackingArea(a) }
        let a = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(a)
        area = a
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
}

// MARK: - Slider

final class SliderView: LayoutView {
    var value: Double = 0 { didSet { if !dragging { updateLayers() } } }
    var onScrub: ((Double) -> Void)?
    var onCommit: ((Double) -> Void)?
    var trackHeight: CGFloat = 4
    private(set) var dragging = false

    private let trackLayer = CALayer()
    private let fillLayer = CALayer()
    private let knobLayer = CALayer()
    private var hovering = false { didSet { updateLayers() } }
    private var area: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        trackLayer.backgroundColor = NSColor(white: 1, alpha: 0.22).cgColor
        fillLayer.backgroundColor = NSColor.white.cgColor
        knobLayer.backgroundColor = NSColor.white.cgColor
        knobLayer.cornerRadius = 6
        knobLayer.opacity = 0
        layer?.addSublayer(trackLayer)
        layer?.addSublayer(fillLayer)
        layer?.addSublayer(knobLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var mouseDownCanMoveWindow: Bool { return false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { return true }

    override func layout() {
        super.layout()
        updateLayers()
    }

    private func updateLayers() {
        let w = bounds.width, h = bounds.height
        let v = CGFloat(min(max(value, 0), 1))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let ty = (h - trackHeight) / 2
        trackLayer.frame = CGRect(x: 0, y: ty, width: w, height: trackHeight)
        trackLayer.cornerRadius = trackHeight / 2
        fillLayer.frame = CGRect(x: 0, y: ty, width: w * v, height: trackHeight)
        fillLayer.cornerRadius = trackHeight / 2
        let kx = min(max(w * v - 6, 0), max(w - 12, 0))
        knobLayer.frame = CGRect(x: kx, y: (h - 12) / 2, width: 12, height: 12)
        CATransaction.commit()
        knobLayer.opacity = (hovering || dragging) ? 1 : 0
    }

    private func apply(_ e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        value = Double(min(max(p.x / max(bounds.width, 1), 0), 1))
        updateLayers()
        onScrub?(value)
    }

    override func mouseDown(with event: NSEvent) { dragging = true; apply(event) }
    override func mouseDragged(with event: NSEvent) { apply(event) }
    override func mouseUp(with event: NSEvent) {
        apply(event)
        dragging = false
        updateLayers()
        onCommit?(value)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let a = area { removeTrackingArea(a) }
        let a = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(a)
        area = a
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
}

// MARK: - Waveform

final class WaveformView: LayoutView {
    var peaks: [Float] = [] { didSet { rebuild() } }
    var progress: Double = 0 { didSet { updateProgress(animated: !scrubbing) } }
    var onSeek: ((Double) -> Void)?

    private var scrubbing = false
    private let dim = CAShapeLayer()
    private let clip = CALayer()
    private let gradient = CAGradientLayer()
    private let litMask = CAShapeLayer()
    private let barW: CGFloat = 3
    private let gap: CGFloat = 3

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        for s in [dim, litMask] {
            s.fillColor = nil
            s.lineWidth = 3
            s.lineCap = .round
        }
        dim.strokeColor = NSColor(white: 1, alpha: 0.22).cgColor
        litMask.strokeColor = NSColor.black.cgColor
        gradient.colors = [Theme.accentDeep.cgColor, Theme.accent.cgColor, NSColor(white: 1, alpha: 0.95).cgColor]
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        gradient.mask = litMask
        clip.masksToBounds = true
        clip.addSublayer(gradient)
        layer?.addSublayer(dim)
        layer?.addSublayer(clip)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var mouseDownCanMoveWindow: Bool { return false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { return true }

    override func layout() {
        super.layout()
        rebuild()
    }

    private func peakAt(_ i: Int, of n: Int) -> Float {
        let count = peaks.count
        if count == 0 { return 0 }
        let a = min(i * count / n, count - 1)
        let b = min(max(a + 1, (i + 1) * count / n), count)
        var m: Float = 0
        for k in a..<b { m = max(m, peaks[k]) }
        return m
    }

    private func rebuild() {
        let w = bounds.width, h = bounds.height
        guard w > 10, h > 6 else { return }
        let step = barW + gap
        let n = max(Int((w - barW) / step), 1)
        let path = CGMutablePath()
        let cap = barW / 2
        for i in 0..<n {
            let p = CGFloat(peakAt(i, of: n))
            let bh = max(p * (h - 6), 0) + barW
            let x = cap + CGFloat(i) * step
            let y0 = 2 + cap
            path.move(to: CGPoint(x: x, y: y0))
            path.addLine(to: CGPoint(x: x, y: y0 + max(bh - barW, 0.01)))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dim.frame = bounds
        dim.path = path
        litMask.frame = bounds
        litMask.path = path
        gradient.frame = CGRect(x: 0, y: 0, width: w, height: h)
        CATransaction.commit()
        updateProgress(animated: false)
    }

    private func updateProgress(animated: Bool) {
        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(0.12)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .linear))
        } else {
            CATransaction.setDisableActions(true)
        }
        let f = CGFloat(min(max(progress, 0), 1))
        clip.frame = CGRect(x: 0, y: 0, width: bounds.width * f, height: bounds.height)
        CATransaction.commit()
    }

    private func fraction(_ e: NSEvent) -> Double {
        let p = convert(e.locationInWindow, from: nil)
        return Double(min(max(p.x / max(bounds.width, 1), 0), 1))
    }

    override func mouseDown(with event: NSEvent) { scrubbing = true; progress = fraction(event) }
    override func mouseDragged(with event: NSEvent) { progress = fraction(event) }
    override func mouseUp(with event: NSEvent) {
        progress = fraction(event)
        scrubbing = false
        onSeek?(progress)
    }
}

// MARK: - Lyrics

final class LyricsView: LayoutView {
    var fontSize: CGFloat = 26 { didSet { if oldValue != fontSize { reload() } } }
    var centered = true { didSet { if oldValue != centered { reload() } } }
    var focus: CGFloat = 0.5 { didSet { recenter(animated: false) } }
    var spacing: CGFloat = 16
    var sidePadding: CGFloat = 20
    var inactiveScale: CGFloat = 0.9
    var lead: Double = 0.12
    var offset: Double = 0
    var onSeek: ((Double) -> Void)?

    private let host = CALayer()
    private let container = CALayer()
    private let fade = CAGradientLayer()
    private let message = CATextLayer()
    private var lines: [LyricLine] = []
    private var layers: [CATextLayer] = []
    private var tops: [CGFloat] = []
    private var heights: [CGFloat] = []
    private var containerH: CGFloat = 1
    private var plainMode = false
    private var activeIndex = -1
    private var manualUntil = Date.distantPast
    private var stale = true
    private var lastWidth: CGFloat = 0
    private var lastData: LyricsData?
    private var lastMessage = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        container.anchorPoint = CGPoint(x: 0, y: 0)
        host.addSublayer(container)
        fade.colors = [NSColor.clear.cgColor, NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        fade.locations = [0, 0.16, 0.84, 1]
        fade.startPoint = CGPoint(x: 0.5, y: 1)
        fade.endPoint = CGPoint(x: 0.5, y: 0)
        host.mask = fade
        layer?.addSublayer(host)

        message.alignmentMode = .center
        message.isWrapped = true
        message.fontSize = 16
        message.font = NSFont.systemFont(ofSize: 16, weight: .medium)
        message.foregroundColor = NSColor(white: 1, alpha: 0.5).cgColor
        message.contentsScale = 2
        layer?.addSublayer(message)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var mouseDownCanMoveWindow: Bool { return false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { return true }

    private func scale() -> CGFloat {
        return window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let s = scale()
        for l in layers { l.contentsScale = s }
        message.contentsScale = s
    }

    // MARK: content

    private func reload() { setLyrics(lastData, message: lastMessage) }

    private func displayText(_ l: LyricLine) -> String {
        if l.text.isEmpty { return plainMode ? "" : "♪" }
        return l.text
    }

    func setLyrics(_ d: LyricsData?, message msg: String = "") {
        lastData = d
        lastMessage = msg
        for l in layers { l.removeFromSuperlayer() }
        layers = []
        lines = []
        plainMode = false
        activeIndex = -1
        stale = true

        if let d = d, d.isSynced {
            lines = d.synced
        } else if let d = d, d.hasText {
            plainMode = true
            lines = d.plain.components(separatedBy: .newlines).map {
                LyricLine(time: -1, text: $0.trimmingCharacters(in: .whitespaces))
            }
        }
        message.string = lines.isEmpty ? msg : ""
        message.isHidden = !lines.isEmpty

        let sc = scale()
        let font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
        for ln in lines {
            let l = CATextLayer()
            l.contentsScale = sc
            l.isWrapped = true
            l.truncationMode = .none
            l.alignmentMode = centered ? .center : .left
            l.font = font
            l.fontSize = fontSize
            l.foregroundColor = NSColor.white.cgColor
            l.string = displayText(ln)
            l.anchorPoint = CGPoint(x: centered ? 0.5 : 0, y: 0.5)
            container.addSublayer(l)
            layers.append(l)
        }
        rebuildLayout()
        applyStyles(animated: false)
    }

    private func rebuildLayout() {
        guard bounds.width > 10 else {
            tops = []
            heights = []
            return
        }
        let w = max(bounds.width - sidePadding * 2, 40)
        let font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
        tops = []
        heights = []
        var y: CGFloat = 0
        for ln in lines {
            let t = displayText(ln)
            let h: CGFloat
            if t.isEmpty {
                h = fontSize * 0.6
            } else {
                let r = (t as NSString).boundingRect(with: NSSize(width: w, height: 5000),
                                                     options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                     attributes: [.font: font])
                h = ceil(r.height) + 6
            }
            tops.append(y)
            heights.append(h)
            y += h + spacing
        }
        containerH = max(y, 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        container.bounds = CGRect(x: 0, y: 0, width: bounds.width, height: containerH)
        for (i, l) in layers.enumerated() {
            l.bounds = CGRect(x: 0, y: 0, width: w, height: heights[i])
            let px = centered ? bounds.width / 2 : sidePadding
            l.position = CGPoint(x: px, y: containerH - (tops[i] + heights[i] / 2))
        }
        CATransaction.commit()
        recenter(animated: false)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        host.frame = bounds
        fade.frame = bounds
        message.frame = CGRect(x: 24, y: bounds.height * focus - 24, width: max(bounds.width - 48, 10), height: 48)
        CATransaction.commit()
        if abs(bounds.width - lastWidth) > 0.5 || (tops.count != layers.count && bounds.width > 10) {
            lastWidth = bounds.width
            rebuildLayout()
            applyStyles(animated: false)
        } else {
            recenter(animated: false)
        }
    }

    // MARK: styling & scrolling

    private func opacityFor(_ i: Int) -> Float {
        if plainMode { return 0.8 }
        if activeIndex < 0 { return i == 0 ? 0.6 : (i < 3 ? 0.4 : 0.22) }
        switch abs(i - activeIndex) {
        case 0: return 1.0
        case 1: return 0.5
        case 2: return 0.32
        default: return 0.2
        }
    }

    private func targetY() -> CGFloat {
        if plainMode { return bounds.height - containerH - 12 }
        if layers.isEmpty || tops.count != layers.count || heights.count != layers.count { return 0 }
        let i = min(max(activeIndex, 0), layers.count - 1)
        let centerInContainer = containerH - (tops[i] + heights[i] / 2)
        return bounds.height * focus - centerInContainer
    }

    private func applyStyles(animated: Bool) {
        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(0.5)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0))
        } else {
            CATransaction.setDisableActions(true)
        }
        for (i, l) in layers.enumerated() {
            l.opacity = opacityFor(i)
            let s: CGFloat = (plainMode || i == activeIndex) ? 1.0 : inactiveScale
            l.transform = CATransform3DMakeScale(s, s, 1)
        }
        if Date() >= manualUntil && tops.count == layers.count {
            container.position = CGPoint(x: 0, y: targetY())
        }
        CATransaction.commit()
    }

    private func recenter(animated: Bool) {
        if Date() < manualUntil { return }
        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(0.5)
        } else {
            CATransaction.setDisableActions(true)
        }
        container.position = CGPoint(x: 0, y: targetY())
        CATransaction.commit()
    }

    private func indexAt(_ t: Double) -> Int {
        var lo = 0, hi = lines.count - 1, ans = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if lines[mid].time <= t { ans = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return ans
    }

    /// Called ~10x/s. Does real work only when the active line changes.
    func update(time: Double) {
        if lines.isEmpty || plainMode { return }
        if isHiddenOrHasHiddenAncestor || window == nil { stale = true; return }
        let idx = indexAt(time + lead - offset)
        if stale {
            stale = false
            activeIndex = idx
            applyStyles(animated: false)
            return
        }
        if idx != activeIndex {
            activeIndex = idx
            applyStyles(animated: true)
        }
    }

    /// Text of the line that is lit at `time` (nil for plain / missing lyrics). Used by the mini-player.
    func currentLine(time: Double) -> String? {
        if lines.isEmpty || plainMode { return nil }
        let i = indexAt(time + lead - offset)
        if i < 0 || i >= lines.count { return nil }
        let t = lines[i].text
        return t.isEmpty ? nil : t
    }

    // MARK: interaction

    override func scrollWheel(with event: NSEvent) {
        if lines.isEmpty { super.scrollWheel(with: event); return }
        manualUntil = Date().addingTimeInterval(3)
        let dy = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 8)
        let cur = container.presentation()?.position.y ?? container.position.y
        let y = clampf(cur - dy, bounds.height * 0.3 - containerH, bounds.height * 0.7)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        container.position = CGPoint(x: 0, y: y)
        CATransaction.commit()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.1) { [weak self] in
            guard let self = self, Date() >= self.manualUntil else { return }
            self.recenter(animated: true)
        }
    }

    override func mouseDown(with event: NSEvent) {
        if plainMode || lines.isEmpty || tops.count != lines.count { return }
        let p = convert(event.locationInWindow, from: nil)
        let cy = p.y - (container.presentation()?.position.y ?? container.position.y)
        let topDown = containerH - cy
        for i in 0..<lines.count {
            if topDown >= tops[i] - spacing / 2 && topDown <= tops[i] + heights[i] + spacing / 2 {
                manualUntil = Date.distantPast
                onSeek?(max(lines[i].time + offset, 0))
                return
            }
        }
    }
}

// MARK: - Backdrop

final class BackdropView: LayoutView {
    var onDrop: (([URL]) -> Void)?

    private let base = CAGradientLayer()
    private let art = CALayer()
    private let glowA = CAGradientLayer()
    private let glowB = CAGradientLayer()
    private let shade = CAGradientLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        base.colors = [
            NSColor(srgbRed: 0.03, green: 0.04, blue: 0.14, alpha: 1).cgColor,
            NSColor(srgbRed: 0.09, green: 0.10, blue: 0.36, alpha: 1).cgColor,
            NSColor(srgbRed: 0.20, green: 0.16, blue: 0.55, alpha: 1).cgColor
        ]
        base.startPoint = CGPoint(x: 0, y: 1)
        base.endPoint = CGPoint(x: 1, y: 0)
        art.contentsGravity = .resizeAspectFill
        art.magnificationFilter = .linear
        art.opacity = 0.85
        let lav = NSColor(srgbRed: 0.62, green: 0.55, blue: 1, alpha: 0.34).cgColor
        let none = NSColor(srgbRed: 0.62, green: 0.55, blue: 1, alpha: 0).cgColor
        for g in [glowA, glowB] {
            g.type = .radial
            g.colors = [lav, none]
            g.startPoint = CGPoint(x: 0.5, y: 0.5)
            g.endPoint = CGPoint(x: 1, y: 1)
        }
        shade.colors = [NSColor(white: 0, alpha: 0.30).cgColor, NSColor(white: 0, alpha: 0.08).cgColor,
                        NSColor(white: 0, alpha: 0.45).cgColor]
        shade.locations = [0, 0.5, 1]
        for l in [base, art, glowA, glowB, shade] { layer?.addSublayer(l) }
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        base.frame = bounds
        art.frame = bounds.insetBy(dx: -40, dy: -40)
        glowA.frame = CGRect(x: -w * 0.15, y: -h * 0.25, width: w * 0.8, height: h * 0.8)
        glowB.frame = CGRect(x: w * 0.45, y: h * 0.35, width: w * 0.7, height: h * 0.8)
        shade.frame = bounds
        CATransaction.commit()
    }

    func setArt(_ cg: CGImage?) {
        let tr = CATransition()
        tr.duration = 0.7
        tr.type = .fade
        art.add(tr, forKey: "contents")
        art.contents = cg
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { return .copy }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let opts: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: opts) as? [URL],
              !urls.isEmpty else { return false }
        onDrop?(urls)
        return true
    }
}

// MARK: - Tabs

final class TabsView: FlippedView {
    var onSelect: ((Int) -> Void)?
    private(set) var selected = 0
    private var labels: [NSTextField] = []
    private let underline = NSView()

    init(titles: [String]) {
        super.init(frame: .zero)
        for t in titles {
            let l = makeLabel(14, weight: .semibold, color: Theme.dim)
            l.stringValue = t
            addSubview(l)
            labels.append(l)
        }
        underline.wantsLayer = true
        underline.layer?.backgroundColor = NSColor.white.cgColor
        underline.layer?.cornerRadius = 1
        addSubview(underline)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var mouseDownCanMoveWindow: Bool { return false }

    func select(_ i: Int) {
        selected = i
        refresh()
        needsLayout = true
    }

    private func refresh() {
        for (i, l) in labels.enumerated() {
            l.textColor = i == selected ? NSColor.white : Theme.dim
        }
    }

    override func layout() {
        super.layout()
        var x: CGFloat = 4
        for (i, l) in labels.enumerated() {
            l.sizeToFit()
            l.frame = NSRect(x: x, y: 6, width: l.frame.width, height: 20)
            if i == selected {
                underline.frame = NSRect(x: x, y: bounds.height - 4, width: l.frame.width, height: 2)
            }
            x += l.frame.width + 28
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        for (i, l) in labels.enumerated() {
            if p.x >= l.frame.minX - 10 && p.x <= l.frame.maxX + 10 {
                select(i)
                onSelect?(i)
                return
            }
        }
    }
}

// MARK: - Transport & seek bars (shared by the normal and full-screen player)

final class TransportBar: FlippedView {
    let shuffle = IconButton(symbol: "shuffle", size: 15)
    let prev = IconButton(symbol: "backward.fill", size: 20)
    let play = IconButton(symbol: "play.fill", size: 24)
    let next = IconButton(symbol: "forward.fill", size: 20)
    let rep = IconButton(symbol: "repeat", size: 15)
    var onShuffle: (() -> Void)?
    var onPrev: (() -> Void)?
    var onPlay: (() -> Void)?
    var onNext: (() -> Void)?
    var onRepeat: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        play.circle = true
        play.layer?.borderWidth = 1.5
        play.layer?.borderColor = NSColor(white: 1, alpha: 0.35).cgColor
        prev.circle = true
        next.circle = true
        shuffle.tint = NSColor(white: 1, alpha: 0.7)
        rep.tint = NSColor(white: 1, alpha: 0.7)
        let pairs: [(IconButton, Selector)] = [
            (shuffle, #selector(tapShuffle)), (prev, #selector(tapPrev)), (play, #selector(tapPlay)),
            (next, #selector(tapNext)), (rep, #selector(tapRepeat))
        ]
        for (b, s) in pairs {
            b.target = self
            b.action = s
            addSubview(b)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func tapShuffle() { onShuffle?() }
    @objc private func tapPrev() { onPrev?() }
    @objc private func tapPlay() { onPlay?() }
    @objc private func tapNext() { onNext?() }
    @objc private func tapRepeat() { onRepeat?() }

    func setPlaying(_ p: Bool) { play.symbol = p ? "pause.fill" : "play.fill" }
    func setShuffle(_ on: Bool) { shuffle.tint = on ? Theme.accent : NSColor(white: 1, alpha: 0.7) }
    func setRepeat(_ m: RepeatMode) {
        rep.symbol = m == .one ? "repeat.1" : "repeat"
        rep.tint = m == .off ? NSColor(white: 1, alpha: 0.7) : Theme.accent
    }

    override func layout() {
        super.layout()
        let widths: [CGFloat] = [36, 44, 58, 44, 36]
        let gap: CGFloat = 16
        let total = widths.reduce(0, +) + gap * 4
        var x = (bounds.width - total) / 2
        let buttons = [shuffle, prev, play, next, rep]
        for (i, b) in buttons.enumerated() {
            let w = widths[i]
            b.frame = NSRect(x: x, y: (bounds.height - w) / 2, width: w, height: w)
            x += w + gap
        }
    }
}

final class SeekBar: FlippedView {
    let slider = SliderView(frame: .zero)
    private let left = makeLabel(12, weight: .medium, color: Theme.dim)
    private let right = makeLabel(12, weight: .medium, color: Theme.dim, align: .right)
    var onSeek: ((Double) -> Void)?
    private var duration: Double = 0
    private var lastLeft = ""
    private var lastRight = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        left.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        right.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        addSubview(slider)
        addSubview(left)
        addSubview(right)
        slider.onScrub = { [weak self] v in
            guard let self = self else { return }
            self.left.stringValue = fmtTime(v * self.duration)
        }
        slider.onCommit = { [weak self] v in self?.onSeek?(v) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func set(time: Double, duration d: Double) {
        duration = d
        if !slider.dragging { slider.value = d > 0 ? min(max(time / d, 0), 1) : 0 }
        let l = fmtTime(time)
        if l != lastLeft { left.stringValue = l; lastLeft = l }
        let r = d > 0 ? "-" + fmtTime(max(d - time, 0)) : "--:--"
        if r != lastRight { right.stringValue = r; lastRight = r }
    }

    override func layout() {
        super.layout()
        slider.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 20)
        left.frame = NSRect(x: 0, y: 22, width: 80, height: 16)
        right.frame = NSRect(x: bounds.width - 80, y: 22, width: 80, height: 16)
    }
}
