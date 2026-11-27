import AppKit
import AVFoundation
import MediaToolbox
import AudioToolbox
import QuartzCore

// MARK: - Live audio levels (tapped from the player only while the visualizer is on)

final class AudioLevels {
    static let shared = AudioLevels()
    var low: Float = 0          // bass energy (below ~150 Hz)
    var full: Float = 0         // overall loudness
    var stamp: Double = 0       // when the last audio block arrived
    var sampleRate: Double = 44100
    var isFloat = true
    private var lpState: Float = 0
    private var alpha: Float = 0.02

    func prepare(_ asbd: AudioStreamBasicDescription) {
        sampleRate = asbd.mSampleRate
        isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        alpha = 1 - exp(-2 * Float.pi * 150 / Float(max(asbd.mSampleRate, 8000)))
        lpState = 0
    }

    /// Runs on the audio thread: a few multiplications per sample of one channel, nothing allocated.
    func ingest(_ abl: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        guard isFloat, frames > 0 else { return }
        let list = UnsafeMutableAudioBufferListPointer(abl)
        guard let buf = list.first, let data = buf.mData?.assumingMemoryBound(to: Float.self) else { return }
        let n = Int(buf.mDataByteSize) / MemoryLayout<Float>.size
        let step = max(Int(buf.mNumberChannels), 1)
        var y = lpState
        var lowE: Float = 0, fullE: Float = 0
        var count = 0
        var i = 0
        while i < n {
            let x = data[i]
            y += alpha * (x - y)
            lowE += y * y
            fullE += x * x
            count += 1
            i += step
        }
        lpState = y
        if count > 0 {
            low = sqrt(lowE / Float(count))
            full = sqrt(fullE / Float(count))
            stamp = CACurrentMediaTime()
        }
    }
}

enum AudioTap {
    static func makeTap() -> MTAudioProcessingTap? {
        var cb = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: nil,
            init: { _, clientInfo, storageOut in storageOut.pointee = clientInfo },
            finalize: { _ in },
            prepare: { _, _, fmt in AudioLevels.shared.prepare(fmt.pointee) },
            unprepare: { _ in },
            process: { tap, frames, _, bufs, framesOut, flagsOut in
                if MTAudioProcessingTapGetSourceAudio(tap, frames, bufs, flagsOut, nil, framesOut) == noErr {
                    AudioLevels.shared.ingest(bufs, frames: Int(framesOut.pointee))
                }
            })
        var tap: MTAudioProcessingTap?
        let st = MTAudioProcessingTapCreate(kCFAllocatorDefault, &cb, kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        if st != noErr { return nil }
        return tap
    }

    static func install(on item: AVPlayerItem) {
        let asset = item.asset
        asset.loadValuesAsynchronously(forKeys: ["tracks"]) { [weak item] in
            guard let item = item,
                  asset.statusOfValue(forKey: "tracks", error: nil) == .loaded,
                  let track = asset.tracks(withMediaType: .audio).first,
                  let tap = makeTap() else { return }
            let p = AVMutableAudioMixInputParameters(track: track)
            p.audioTapProcessor = tap
            let mix = AVMutableAudioMix()
            mix.inputParameters = [p]
            DispatchQueue.main.async { item.audioMix = mix }
        }
    }

    static func remove(from item: AVPlayerItem?) { item?.audioMix = nil }
}

// MARK: - Beat / drop detection

struct BeatTracker {
    struct Result {
        var level: Float = 0     // 0...1, bass relative to this song's own peaks
        var beat = false
        var drop = false
    }

    private var lowFast: Float = 0
    private var lowSlow: Float = 0.0001
    private var peak: Float = 0.0001
    private var fullShort: Float = 0
    private var fullLong: Float = 0.0001
    private var lastBeat = -10.0
    private var lastDrop = -30.0
    private var lullSince = -1.0
    private var lullLevel: Float = 0
    private var inLull = false

    mutating func reset() { self = BeatTracker() }

    mutating func update(low: Float, full: Float, t: Double, dt: Double) -> Result {
        var r = Result()
        let d = Float(dt)
        peak = max(low, peak * exp(-d / 25))
        peak = max(peak, 0.002)
        r.level = min(low / peak, 1)

        lowFast += (low - lowFast) * min(1, d / 0.08)
        let thresholdBase = lowSlow
        lowSlow += (low - lowSlow) * min(1, d / 1.0)
        if low > thresholdBase * 1.35 && r.level > 0.38 && t - lastBeat > 0.22 {
            r.beat = true
            lastBeat = t
        }

        fullShort += (full - fullShort) * min(1, d / 0.25)
        fullLong += (full - fullLong) * min(1, d / 7.0)

        // a breakdown (clearly quieter than usual) followed by a sudden, much louder bass = the drop
        if fullShort < fullLong * 0.55 {
            if !inLull { inLull = true; lullSince = t; lullLevel = fullShort }
            lullLevel = min(lullLevel, fullShort)
        } else if inLull && fullShort > fullLong * 0.8 {
            inLull = false
        }
        if inLull && t - lullSince > 0.8 && fullShort > lullLevel * 2.4 && r.level > 0.55 && t - lastDrop > 10 {
            r.drop = true
            lastDrop = t
            inLull = false
        } else if r.beat && r.level > 0.92 && lowFast > lowSlow * 1.9 && t - lastDrop > 16 && fullShort > fullLong * 1.25 {
            // songs without a quiet break still get a chaos burst on their biggest hits
            r.drop = true
            lastDrop = t
        }
        return r
    }
}

// MARK: - The visualizer

/// String-art visualizer: a mandala of crossing thin lines that slowly breathes and turns, a ring of coloured
/// needles turning the other way, and faint hatched triangles drifting behind. Colours come from the album art.
/// It is not tied to the music: every shape is built once and then kept moving by Core Animation (seamless loops),
/// so it costs almost no CPU while it runs.
final class VisualizerView: LayoutView {
    var bpmHint: Double = 0          // kept for the app's API; the visualizer no longer follows the beat
    var playing = false

    private let base = CALayer()
    private let web = CAShapeLayer()
    private var tris: [(host: CALayer, fill: CAShapeLayer, hatch: CAShapeLayer, mark: CAShapeLayer)] = []
    private let group = CALayer()
    private let mandalaA = CAShapeLayer()
    private let mandalaB = CAShapeLayer()
    private let needlesA = CAShapeLayer()
    private let needlesB = CAShapeLayer()
    private let hole = CAShapeLayer()
    private var hostA = CALayer(), hostB = CALayer(), hostN = CALayer()
    private var palette: [NSColor] = ArtPalette.colors(from: nil)
    private var running = false
    private var built = CGSize.zero
    private let bgColor = NSColor(srgbRed: 0.082, green: 0.039, blue: 0.239, alpha: 1)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        base.backgroundColor = bgColor.cgColor
        layer?.addSublayer(base)

        for l in [web, mandalaA, mandalaB, needlesA, needlesB] {
            l.fillColor = nil
            l.lineWidth = 1
        }
        web.lineWidth = 1
        layer?.addSublayer(web)
        for _ in 0..<3 {
            let host = CALayer()
            let fill = CAShapeLayer(), hatch = CAShapeLayer(), mark = CAShapeLayer()
            hatch.fillColor = nil
            hatch.lineWidth = 1
            host.addSublayer(fill)
            host.addSublayer(hatch)
            host.addSublayer(mark)
            layer?.addSublayer(host)
            tris.append((host, fill, hatch, mark))
        }
        layer?.addSublayer(group)
        for (h, parts) in [(hostN, [needlesA, needlesB]), (hostA, [mandalaA]), (hostB, [mandalaB])] {
            for p in parts { h.addSublayer(p) }
            group.addSublayer(h)
        }
        hole.fillColor = bgColor.cgColor
        group.addSublayer(hole)
        applyPalette()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { return nil }

    func setArt(_ img: NSImage?) {
        palette = ArtPalette.colors(from: img)
        applyPalette()
    }

    func trackChanged() {}

    private func neon(_ c: NSColor) -> NSColor {
        let s = c.usingColorSpace(.sRGB) ?? c
        var h: CGFloat = 0, sat: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        s.getHue(&h, saturation: &sat, brightness: &b, alpha: &a)
        return NSColor(hue: h, saturation: min(1, sat * 0.9 + 0.2), brightness: 1, alpha: 1)
    }

    private func applyPalette() {
        let n = max(palette.count, 1)
        let c0 = neon(palette[0 % n]), c1 = neon(palette[1 % n]), c2 = neon(palette[2 % n]), c3 = neon(palette[3 % n])
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mandalaA.strokeColor = c0.withAlphaComponent(0.62).cgColor
        mandalaB.strokeColor = c0.withAlphaComponent(0.30).cgColor
        needlesA.strokeColor = c1.withAlphaComponent(0.85).cgColor
        needlesB.strokeColor = c2.withAlphaComponent(0.85).cgColor
        web.strokeColor = c0.withAlphaComponent(0.09).cgColor
        for t in tris {
            t.fill.fillColor = c3.withAlphaComponent(0.07).cgColor
            t.hatch.strokeColor = c3.withAlphaComponent(0.32).cgColor
            t.mark.fillColor = c0.withAlphaComponent(0.85).cgColor
        }
        CATransaction.commit()
    }

    // MARK: geometry

    private func chords(center c: CGPoint, r: CGFloat, n: Int, span: CGFloat) -> CGPath {
        let p = CGMutablePath()
        for k in 0..<n {
            let a = CGFloat(k) * 2 * .pi / CGFloat(n)
            let b = a + span
            p.move(to: CGPoint(x: c.x + r * cos(a), y: c.y + r * sin(a)))
            p.addLine(to: CGPoint(x: c.x + r * cos(b), y: c.y + r * sin(b)))
        }
        return p
    }

    private func spin(_ l: CALayer, seconds: Double, clockwise: Bool) {
        let a = CABasicAnimation(keyPath: "transform.rotation.z")
        a.fromValue = 0
        a.toValue = (clockwise ? -2.0 : 2.0) * Double.pi
        a.duration = seconds
        a.repeatCount = .infinity
        a.timingFunction = CAMediaTimingFunction(name: .linear)
        a.isRemovedOnCompletion = false
        l.add(a, forKey: "spin")
    }

    private func breathe(_ l: CAShapeLayer, from: CGPath, to: CGPath, seconds: Double) {
        let a = CABasicAnimation(keyPath: "path")
        a.fromValue = from
        a.toValue = to
        a.duration = seconds
        a.autoreverses = true
        a.repeatCount = .infinity
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        a.isRemovedOnCompletion = false
        l.add(a, forKey: "breathe")
    }

    private func build() {
        let W = bounds.width, H = bounds.height
        if W < 50 || H < 50 { return }
        built = bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        base.frame = bounds

        // faint web
        let wr = H * 0.62
        web.bounds = CGRect(x: 0, y: 0, width: wr * 2, height: wr * 2)
        web.position = CGPoint(x: W * 0.30, y: H * 0.5)
        web.path = chords(center: CGPoint(x: wr, y: wr), r: wr, n: 40, span: 2.0)
        web.shouldRasterize = true
        web.rasterizationScale = 2

        // hatched triangles
        let specs: [(CGFloat, CGFloat, CGFloat, CGFloat, Double, Bool)] = [
            (0.10, 0.84, 0.50, 0.4, 150, true),
            (0.04, 0.38, 0.46, 1.7, 190, false),
            (0.30, 0.98, 0.42, 2.6, 210, true)
        ]
        for (i, sp) in specs.enumerated() {
            let t = tris[i]
            let S = H * sp.2
            let pts = (0..<3).map { k -> CGPoint in
                let a = sp.3 + CGFloat(k) * 2 * .pi / 3
                return CGPoint(x: S + S * cos(a), y: S + S * sin(a))
            }
            let outline = CGMutablePath()
            outline.addLines(between: pts)
            outline.closeSubpath()
            let hatch = CGMutablePath()
            let m = 26
            for j in 0...m {
                let f = CGFloat(j) / CGFloat(m)
                hatch.move(to: CGPoint(x: pts[0].x + (pts[1].x - pts[0].x) * f, y: pts[0].y + (pts[1].y - pts[0].y) * f))
                hatch.addLine(to: CGPoint(x: pts[0].x + (pts[2].x - pts[0].x) * f, y: pts[0].y + (pts[2].y - pts[0].y) * f))
            }
            let mark = CGMutablePath()
            let d: CGFloat = 8
            mark.addLines(between: [CGPoint(x: pts[0].x + d * cos(sp.3), y: pts[0].y + d * sin(sp.3)),
                                    CGPoint(x: pts[0].x + d * cos(sp.3 + 2.4), y: pts[0].y + d * sin(sp.3 + 2.4)),
                                    CGPoint(x: pts[0].x + d * cos(sp.3 - 2.4), y: pts[0].y + d * sin(sp.3 - 2.4))])
            mark.closeSubpath()
            t.host.bounds = CGRect(x: 0, y: 0, width: S * 2, height: S * 2)
            t.host.position = CGPoint(x: W * sp.0, y: H * sp.1)
            for l in [t.fill, t.hatch, t.mark] { l.frame = t.host.bounds }
            t.fill.path = outline
            t.hatch.path = hatch
            t.mark.path = mark
            t.host.shouldRasterize = true
            t.host.rasterizationScale = 2
        }

        // mandala, needles and the hole, as one group that drifts slowly
        let R = H * 0.6
        let side = R * 2.8
        group.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        group.position = CGPoint(x: W * 0.68, y: H * 0.46)
        let mid = CGPoint(x: side / 2, y: side / 2)
        for h in [hostA, hostB, hostN] {
            h.bounds = group.bounds
            h.position = mid
        }
        for l in [mandalaA, mandalaB, needlesA, needlesB] { l.frame = group.bounds }
        mandalaA.path = chords(center: mid, r: R, n: 56, span: 2.2)
        mandalaB.path = chords(center: mid, r: R * 0.8, n: 40, span: 2.0)

        let na = CGMutablePath(), nb = CGMutablePath()
        let count = 76
        for k in 0..<count {
            let a = CGFloat(k) * 2 * .pi / CGFloat(count)
            let wob = 0.5 + 0.5 * sin(CGFloat(k) * 0.5)
            let r1 = R * 1.02, r2 = R * (1.08 + 0.2 * wob)
            let p = k % 2 == 0 ? na : nb
            p.move(to: CGPoint(x: mid.x + r1 * cos(a), y: mid.y + r1 * sin(a)))
            p.addLine(to: CGPoint(x: mid.x + r2 * cos(a + 0.26), y: mid.y + r2 * sin(a + 0.26)))
        }
        needlesA.path = na
        needlesB.path = nb
        needlesA.lineWidth = 1.3
        needlesB.lineWidth = 1.3
        hostN.shouldRasterize = true
        hostN.rasterizationScale = 2

        let hr = R * 0.14
        hole.frame = group.bounds
        hole.path = CGPath(ellipseIn: CGRect(x: mid.x - hr, y: mid.y - hr, width: hr * 2, height: hr * 2), transform: nil)
        CATransaction.commit()
        if running { addAnimations() }
    }

    private func addAnimations() {
        removeAnimations()
        let W = bounds.width, H = bounds.height
        if W < 50 || H < 50 { return }
        let R = H * 0.6
        let side = R * 2.8
        let mid = CGPoint(x: side / 2, y: side / 2)
        spin(web, seconds: 210, clockwise: true)
        for (i, t) in tris.enumerated() {
            spin(t.host, seconds: [150, 190, 210][i], clockwise: i % 2 == 0)
        }
        spin(hostA, seconds: 48, clockwise: true)
        spin(hostB, seconds: 36, clockwise: false)
        spin(hostN, seconds: 70, clockwise: false)
        breathe(mandalaA, from: chords(center: mid, r: R, n: 56, span: 2.2),
                to: chords(center: mid, r: R, n: 56, span: 2.8), seconds: 11)
        breathe(mandalaB, from: chords(center: mid, r: R * 0.8, n: 40, span: 2.0),
                to: chords(center: mid, r: R * 0.8, n: 40, span: 2.45), seconds: 15)

        // slow wander of the whole mandala
        let rad = W * 0.03
        let c = CGPoint(x: W * 0.68, y: H * 0.46)
        let orbit = CGPath(ellipseIn: CGRect(x: c.x - rad, y: c.y - rad, width: rad * 2, height: rad * 2), transform: nil)
        let drift = CAKeyframeAnimation(keyPath: "position")
        drift.path = orbit
        drift.duration = 70
        drift.repeatCount = .infinity
        drift.calculationMode = .paced
        drift.isRemovedOnCompletion = false
        group.add(drift, forKey: "drift")
    }

    private func removeAnimations() {
        for l in [web, group, hostA, hostB, hostN, mandalaA, mandalaB] { l.removeAllAnimations() }
        for t in tris { t.host.removeAllAnimations() }
    }

    // MARK: lifecycle

    func start() {
        running = true
        if built != bounds.size { build() }
        addAnimations()
    }

    func stop() {
        running = false
        removeAnimations()
    }

    override func layout() {
        super.layout()
        if built != bounds.size { build() }
    }
}
