import AppKit
import QuartzCore

// MARK: - Colours taken from the album art

enum ArtPalette {
    /// A few vivid, well-separated colours from the picture (falls back to the app's indigo tones).
    static func colors(from img: NSImage?, count: Int = 4) -> [NSColor] {
        let fallback: [NSColor] = [
            NSColor(srgbRed: 0.55, green: 0.48, blue: 1.0, alpha: 1),
            NSColor(srgbRed: 0.30, green: 0.55, blue: 1.0, alpha: 1),
            NSColor(srgbRed: 0.85, green: 0.45, blue: 0.95, alpha: 1),
            NSColor(srgbRed: 0.40, green: 0.80, blue: 1.0, alpha: 1)
        ]
        guard let img = img, let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return fallback }
        let n = 24
        var data = [UInt8](repeating: 0, count: n * n * 4)
        guard let ctx = CGContext(data: &data, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return fallback }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))

        let buckets = 12
        var weight = [Double](repeating: 0, count: buckets)
        var sr = [Double](repeating: 0, count: buckets)
        var sg = [Double](repeating: 0, count: buckets)
        var sb = [Double](repeating: 0, count: buckets)
        for i in 0..<(n * n) {
            let r = Double(data[i * 4]) / 255, g = Double(data[i * 4 + 1]) / 255, b = Double(data[i * 4 + 2]) / 255
            let c = NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
            var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
            c.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
            if s < 0.22 || v < 0.18 { continue }          // greys and near-blacks make dull light
            let w = Double(s) * Double(s) * (0.4 + Double(v))
            let k = min(Int(h * CGFloat(buckets)), buckets - 1)
            weight[k] += w
            sr[k] += r * w
            sg[k] += g * w
            sb[k] += b * w
        }
        let order = (0..<buckets).filter { weight[$0] > 0.001 }.sorted { weight[$0] > weight[$1] }
        var out: [NSColor] = []
        var used: [Int] = []
        for k in order {
            // keep picks apart on the hue wheel
            if used.contains(where: { min(abs($0 - k), buckets - abs($0 - k)) < 2 }) { continue }
            used.append(k)
            let c = NSColor(srgbRed: sr[k] / weight[k], green: sg[k] / weight[k], blue: sb[k] / weight[k], alpha: 1)
            var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
            c.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
            out.append(NSColor(hue: h, saturation: max(s, 0.6), brightness: max(v, 0.9), alpha: 1))
            if out.count >= count { break }
        }
        if out.isEmpty { return fallback }
        // fewer than `count` distinct hues: borrow neighbours so the light still travels through shades
        var i = 0
        while out.count < count {
            let base = out[i % out.count]
            var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
            base.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
            out.append(NSColor(hue: (h + 0.07 * CGFloat(i + 1)).truncatingRemainder(dividingBy: 1),
                               saturation: s, brightness: v, alpha: 1))
            i += 1
        }
        return out
    }
}

// MARK: - Light around the screen edges
//
// Both styles are one conic gradient (the album colours) behind a static, soft frame-shaped mask:
//   ambient: wide soft light that drifts slowly all the way round
//   trace:   a thin neon rim with one line of light running continuously round the edges, on black
// Only a rasterised layer's rotation and an opacity curve are animated, so nothing is redrawn per frame.

enum GlowStyle: Int {
    case off = 0, ambient = 1, trace = 2

    var title: String {
        switch self {
        case .off: return "Off"
        case .ambient: return "Ambient glow (slow drift)"
        case .trace: return "Edge trace (one neon line, black screen)"
        }
    }
}

final class EdgeGlowView: LayoutView {
    private let container = CALayer()
    private let conic = CAGradientLayer()
    private let ring = CALayer()
    private var maskKey = ""
    private var colors: [NSColor] = ArtPalette.colors(from: nil)
    var style: GlowStyle = .ambient {
        didSet { if style != oldValue { configure() } }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.addSublayer(container)
        container.mask = ring
        ring.contentsGravity = .resize
        conic.type = .conic
        conic.startPoint = CGPoint(x: 0.5, y: 0.5)
        conic.endPoint = CGPoint(x: 0.5, y: 1)
        conic.shouldRasterize = true
        conic.rasterizationScale = 0.5
        container.addSublayer(conic)
        configure()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { return nil }

    func setArt(_ img: NSImage?) {
        colors = ArtPalette.colors(from: img)
        applyColors(animated: true)
    }

    private func configure() {
        conic.removeAllAnimations()
        container.removeAllAnimations()
        container.isHidden = style == .off
        maskKey = ""
        applyColors(animated: false)
        needsLayout = true
        if style == .off { return }

        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = 2 * Double.pi
        spin.repeatCount = .infinity
        spin.isRemovedOnCompletion = false

        if style == .ambient {
            spin.duration = 38
            let breathe = CABasicAnimation(keyPath: "opacity")
            breathe.fromValue = 0.62
            breathe.toValue = 1.0
            breathe.duration = 5
            breathe.autoreverses = true
            breathe.repeatCount = .infinity
            breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            breathe.isRemovedOnCompletion = false
            container.add(breathe, forKey: "breathe")
        } else {
            // one steady lap every 8 seconds, never fading
            spin.duration = 8
        }
        conic.add(spin, forKey: "spin")
    }

    private func applyColors(animated: Bool) {
        var cgs: [CGColor] = []
        var locs: [NSNumber] = []
        let n = colors.count
        if style == .trace {
            // exactly one line of light: a short bright segment with soft ends, black everywhere else
            let hw = 0.07
            let edge = colors[min(1, n - 1)]
            cgs = [edge.withAlphaComponent(0).cgColor, edge.withAlphaComponent(0.55).cgColor,
                   colors[0].withAlphaComponent(1).cgColor,
                   edge.withAlphaComponent(0.55).cgColor, edge.withAlphaComponent(0).cgColor,
                   edge.withAlphaComponent(0).cgColor]
            locs = [0.0, 0.25 * hw, hw, 1.75 * hw, 2 * hw, 1.0].map { NSNumber(value: $0) }
        } else {
            // each colour: a bright lobe followed by a dim valley, so the light visibly travels
            for (i, c) in colors.enumerated() {
                let base = Double(i) / Double(n)
                cgs.append(c.withAlphaComponent(1.0).cgColor)
                locs.append(NSNumber(value: base + 0.02 / Double(n)))
                cgs.append(c.withAlphaComponent(0.18).cgColor)
                locs.append(NSNumber(value: base + 0.65 / Double(n)))
            }
            cgs.append(colors[0].withAlphaComponent(1.0).cgColor)
            locs.append(1.0)
            locs[0] = 0
        }
        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(1.4)
        } else {
            CATransaction.setDisableActions(true)
        }
        conic.colors = cgs
        conic.locations = locs
        CATransaction.commit()
    }

    /// A soft frame built once at low resolution: opaque at the very edge, fading inwards.
    /// `reach` is how deep the light goes (fraction of the shorter side).
    private func makeRing(_ size: CGSize, reach: CGFloat, hot: CGFloat) -> CGImage? {
        let w = max(Int(size.width / 4), 16), h = max(Int(size.height / 4), 16)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let t = CGFloat(min(w, h)) * reach
        let cs = CGColorSpaceCreateDeviceRGB()
        let cols = [CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 0.45), CGColor(gray: 1, alpha: 0)] as CFArray
        guard let g = CGGradient(colorsSpace: cs, colors: cols, locations: [0, hot, 1]) else { return nil }
        let W = CGFloat(w), H = CGFloat(h)
        func edge(_ a: CGRect, from: CGPoint, to: CGPoint) {
            ctx.saveGState()
            ctx.clip(to: a)
            ctx.drawLinearGradient(g, start: from, end: to, options: [])
            ctx.restoreGState()
        }
        edge(CGRect(x: 0, y: 0, width: t, height: H), from: CGPoint(x: 0, y: 0), to: CGPoint(x: t, y: 0))
        edge(CGRect(x: W - t, y: 0, width: t, height: H), from: CGPoint(x: W, y: 0), to: CGPoint(x: W - t, y: 0))
        edge(CGRect(x: 0, y: 0, width: W, height: t), from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: t))
        edge(CGRect(x: 0, y: H - t, width: W, height: t), from: CGPoint(x: 0, y: H), to: CGPoint(x: 0, y: H - t))
        return ctx.makeImage()
    }

    override func layout() {
        super.layout()
        let W = bounds.width, H = bounds.height
        if W < 50 || H < 50 { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        container.frame = bounds
        ring.frame = container.bounds
        let key = "\(Int(W))x\(Int(H))-\(style.rawValue)"
        if key != maskKey {
            maskKey = key
            if style == .trace {
                ring.contents = makeRing(bounds.size, reach: 0.07, hot: 0.14)
            } else {
                ring.contents = makeRing(bounds.size, reach: 0.30, hot: 0.28)
            }
        }
        let d = hypot(W, H) * 1.05
        conic.bounds = CGRect(x: 0, y: 0, width: d, height: d)
        conic.position = CGPoint(x: W / 2, y: H / 2)
        CATransaction.commit()
    }
}
