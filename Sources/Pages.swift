import AppKit
import QuartzCore

// MARK: - Surfaces that mirror playback state

protocol PlayerSurface: AnyObject {
    func showTrack(_ t: Track?)
    func showArt(_ img: NSImage?)
    func showTime(_ t: Double, _ d: Double)
    func showPlaying(_ p: Bool)
    func showShuffle(_ on: Bool)
    func showRepeat(_ m: RepeatMode)
    func showLiked(_ on: Bool)
    func showMessage(_ s: String?)
    func showWaveform(_ peaks: [Float])
    func showLyricState(_ s: LyricState)
    func showQueueInfo(_ s: String)
}

extension PlayerSurface {
    func showTrack(_ t: Track?) {}
    func showArt(_ img: NSImage?) {}
    func showTime(_ t: Double, _ d: Double) {}
    func showPlaying(_ p: Bool) {}
    func showShuffle(_ on: Bool) {}
    func showRepeat(_ m: RepeatMode) {}
    func showLiked(_ on: Bool) {}
    func showMessage(_ s: String?) {}
    func showWaveform(_ peaks: [Float]) {}
    func showLyricState(_ s: LyricState) {}
    func showQueueInfo(_ s: String) {}
}

// MARK: - Now Playing page

final class NowPlayingView: FlippedView, PlayerSurface {
    var onLike: (() -> Void)?
    var onFullscreen: (() -> Void)?
    var onVolume: ((Float) -> Void)?

    let seek = SeekBar(frame: .zero)
    let transport = TransportBar(frame: .zero)
    let lyrics = LyricsView(frame: .zero)
    let wave = WaveformView(frame: .zero)

    private let artHost = NSView()
    private let artView = NSView()
    private let placeholder = NSImageView()
    private let titleL = makeLabel(30, weight: .bold)
    private let artistL = makeLabel(18, weight: .medium, color: Theme.soft)
    private let metaL = makeLabel(13, color: Theme.dim)
    private let status = makeLabel(12, weight: .medium, color: NSColor(srgbRed: 1, green: 0.78, blue: 0.42, alpha: 1))
    private let chipL = makeLabel(12, weight: .medium, color: Theme.dim)
    private var lyricText = ""
    private var queueText = ""
    private let likeBtn = IconButton(symbol: "heart", size: 18)
    private let fsBtn = IconButton(symbol: "arrow.up.left.and.arrow.down.right", size: 14)
    private let muteBtn = IconButton(symbol: "speaker.wave.2.fill", size: 13)
    private let volume = SliderView(frame: .zero)
    private var lastVolume: Double = 0.8

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        artHost.wantsLayer = true
        artHost.layer?.shadowColor = NSColor.black.cgColor
        artHost.layer?.shadowOpacity = 0.55
        artHost.layer?.shadowRadius = 28
        artHost.layer?.shadowOffset = CGSize(width: 0, height: -14)
        artView.wantsLayer = true
        artView.layer?.cornerRadius = 18
        artView.layer?.masksToBounds = true
        artView.layer?.borderWidth = 1
        artView.layer?.borderColor = NSColor(white: 1, alpha: 0.18).cgColor
        artView.layer?.backgroundColor = Theme.accentDeep.withAlphaComponent(0.3).cgColor
        placeholder.image = symbolImage("music.note", size: 64, weight: .light)
        placeholder.contentTintColor = NSColor(white: 1, alpha: 0.45)
        artHost.addSubview(artView)
        artHost.addSubview(placeholder)

        titleL.stringValue = "Nothing playing"
        artistL.stringValue = "Pick a song, drop files, or search YouTube"
        volume.value = 0.8
        volume.trackHeight = 4
        volume.onScrub = { [weak self] v in self?.setVolume(v) }
        muteBtn.target = self
        muteBtn.action = #selector(toggleMute)
        likeBtn.target = self
        likeBtn.action = #selector(tapLike)
        fsBtn.target = self
        fsBtn.action = #selector(tapFullscreen)
        fsBtn.toolTip = "Full screen (F)"
        lyrics.centered = true
        lyrics.fontSize = 24
        lyrics.focus = 0.62
        lyrics.spacing = 14

        for v in [artHost, titleL, artistL, metaL, chipL, status, likeBtn, fsBtn, seek, transport, muteBtn, volume, lyrics, wave] as [NSView] {
            addSubview(v)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func tapLike() { onLike?() }
    @objc private func tapFullscreen() { onFullscreen?() }

    private func setVolume(_ v: Double) {
        onVolume?(Float(v))
        muteBtn.symbol = v <= 0.001 ? "speaker.slash.fill" : (v < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.2.fill")
    }

    @objc private func toggleMute() {
        if volume.value > 0.001 {
            lastVolume = volume.value
            volume.value = 0
        } else {
            volume.value = lastVolume
        }
        setVolume(volume.value)
    }

    func setInitialVolume(_ v: Double) {
        volume.value = v
        setVolume(v)
    }

    // PlayerSurface
    func showTrack(_ t: Track?) {
        guard let t = t else {
            titleL.stringValue = "Nothing playing"
            artistL.stringValue = ""
            metaL.stringValue = ""
            return
        }
        titleL.stringValue = t.title.isEmpty ? "Loading…" : t.title
        artistL.stringValue = t.artist
        metaL.stringValue = t.kind == .youtube ? "Streaming from YouTube" : t.album
        status.stringValue = ""
    }

    func showArt(_ img: NSImage?) {
        setLayerImage(artView, img, fade: true)
        placeholder.isHidden = img != nil
    }
    func showTime(_ t: Double, _ d: Double) {
        seek.set(time: t, duration: d)
        wave.progress = d > 0 ? min(max(t / d, 0), 1) : 0
    }
    func showPlaying(_ p: Bool) { transport.setPlaying(p) }
    func showShuffle(_ on: Bool) { transport.setShuffle(on) }
    func showRepeat(_ m: RepeatMode) { transport.setRepeat(m) }
    func showLiked(_ on: Bool) {
        likeBtn.symbol = on ? "heart.fill" : "heart"
        likeBtn.tint = on ? Theme.accent : .white
    }
    func showMessage(_ s: String?) {
        status.stringValue = s ?? ""
        chipL.isHidden = !(s ?? "").isEmpty
    }
    func showWaveform(_ peaks: [Float]) { wave.peaks = peaks }

    func showLyricState(_ s: LyricState) {
        switch s {
        case .synced: lyricText = "♪ Synced lyrics"
        case .plain: lyricText = "Lyrics (not synced)"
        case .searching: lyricText = "Searching lyrics…"
        case .none: lyricText = "No lyrics"
        }
        refreshChip()
    }

    func showQueueInfo(_ s: String) {
        queueText = s
        refreshChip()
    }

    private func refreshChip() {
        chipL.stringValue = queueText.isEmpty ? lyricText : lyricText + "   ·   " + queueText
    }

    override func layout() {
        super.layout()
        let W = bounds.width, H = bounds.height
        let pad: CGFloat = 32
        let topY: CGFloat = 54
        let artSize = min(max(W * 0.36, 180), 300)
        let blockH = max(artSize, 248)
        let artY = topY + (blockH - artSize) / 2
        artHost.frame = NSRect(x: pad, y: artY, width: artSize, height: artSize)
        artView.frame = artHost.bounds
        artHost.layer?.shadowPath = CGPath(roundedRect: artHost.bounds, cornerWidth: 18, cornerHeight: 18, transform: nil)
        placeholder.frame = NSRect(x: artSize / 2 - 40, y: artSize / 2 - 40, width: 80, height: 80)

        let colX = pad + artSize + 28
        let colW = max(W - colX - pad, 160)
        titleL.frame = NSRect(x: colX, y: topY - 2, width: colW - 44, height: 38)
        likeBtn.frame = NSRect(x: colX + colW - 38, y: topY, width: 36, height: 36)
        artistL.frame = NSRect(x: colX, y: topY + 38, width: colW, height: 24)
        metaL.frame = NSRect(x: colX, y: topY + 64, width: colW, height: 18)
        chipL.frame = NSRect(x: colX, y: topY + 86, width: colW, height: 16)
        status.frame = NSRect(x: colX, y: topY + 86, width: colW, height: 16)
        fsBtn.frame = NSRect(x: W - pad - 34, y: 12, width: 34, height: 34)

        let bottom = topY + blockH
        muteBtn.frame = NSRect(x: colX, y: bottom - 28, width: 28, height: 28)
        volume.frame = NSRect(x: colX + 36, y: bottom - 27, width: max(colW - 36, 20), height: 26)
        transport.frame = NSRect(x: colX, y: bottom - 28 - 8 - 56, width: colW, height: 56)
        seek.frame = NSRect(x: colX, y: transport.frame.minY - 8 - 40, width: colW, height: 40)

        let waveH: CGFloat = 64
        let waveY = H - 28 - waveH
        wave.frame = NSRect(x: pad, y: waveY, width: max(W - pad * 2, 10), height: waveH)
        let lyY = bottom + 20
        lyrics.frame = NSRect(x: pad, y: lyY, width: max(W - pad * 2, 10), height: max(waveY - 12 - lyY, 0))
    }
}


// MARK: - Full-screen view

final class FullscreenView: FlippedView, PlayerSurface {
    var onClose: (() -> Void)?
    let seek = SeekBar(frame: .zero)
    let transport = TransportBar(frame: .zero)
    let lyrics = LyricsView(frame: .zero)
    let glow = EdgeGlowView(frame: .zero)
    let viz = VisualizerView(frame: .zero)
    var onVisualizer: ((Bool) -> Void)?
    private(set) var vizOn = false
    let searchBar = SearchBar(placeholder: "Search")
    let searchPanel = SearchResultsView(frame: .zero)

    private(set) var showLyrics = UserDefaults.standard.object(forKey: "fsLyrics") as? Bool ?? true
    private(set) var glowStyle: GlowStyle = {
        let d = UserDefaults.standard
        if let v = d.object(forKey: "glowMode") as? Int, let g = GlowStyle(rawValue: v) { return g }
        return (d.object(forKey: "edgeGlow") as? Bool ?? true) ? .ambient : .off
    }()

    private let content = FlippedView()
    private let artHost = NSView()
    private let artView = NSView()
    private let titleL = makeLabel(30, weight: .bold)
    private let artistL = makeLabel(18, weight: .medium, color: Theme.soft)
    private let controls = FlippedView()
    private let closeBtn = IconButton(symbol: "arrow.down.right.and.arrow.up.left", size: 16)
    private let lyricsBtn = IconButton(symbol: "quote.bubble", size: 16)
    private let glowBtn = IconButton(symbol: "sparkles", size: 16)
    private let vizBtn = IconButton(symbol: "waveform", size: 16)
    private var idleTimer: Timer?
    private var area: NSTrackingArea?
    private var controlsHidden = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0, alpha: 0.28).cgColor
        addSubview(glow)
        addSubview(content)
        viz.isHidden = true
        addSubview(viz)

        artHost.wantsLayer = true
        artHost.layer?.shadowColor = NSColor.black.cgColor
        artHost.layer?.shadowOpacity = 0.6
        artHost.layer?.shadowRadius = 40
        artHost.layer?.shadowOffset = CGSize(width: 0, height: -18)
        artView.wantsLayer = true
        artView.layer?.cornerRadius = 22
        artView.layer?.masksToBounds = true
        artView.layer?.backgroundColor = Theme.accentDeep.withAlphaComponent(0.3).cgColor
        artHost.addSubview(artView)

        lyrics.centered = false
        lyrics.focus = 0.5
        lyrics.sidePadding = 10
        lyrics.spacing = 26
        lyrics.inactiveScale = 0.92

        for b in [closeBtn, lyricsBtn, glowBtn, vizBtn] { b.circle = true }
        closeBtn.target = self
        closeBtn.action = #selector(tapClose)
        closeBtn.toolTip = "Leave immersive view"
        lyricsBtn.target = self
        lyricsBtn.action = #selector(tapLyrics)
        lyricsBtn.toolTip = "Show / hide lyrics"
        glowBtn.target = self
        glowBtn.action = #selector(tapGlow)
        glowBtn.toolTip = "Edge light: off, ambient or neon trace"
        vizBtn.target = self
        vizBtn.action = #selector(tapViz)
        vizBtn.toolTip = "Beat visualizer (full screen)"
        controls.addSubview(seek)
        controls.addSubview(transport)
        for v in [artHost, titleL, artistL, lyrics] as [NSView] { content.addSubview(v) }
        addSubview(controls)
        for v in [vizBtn, glowBtn, lyricsBtn, closeBtn] as [NSView] { addSubview(v) }
        searchBar.minimal = true
        searchBar.placeholder = "Search"
        addSubview(searchBar)
        addSubview(searchPanel)
        glow.style = glowStyle
        updateBackground()
        styleButtons()
        applyMode()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func tapClose() { onClose?() }
    @objc private func tapViz() { setVisualizer(!vizOn) }

    /// Full-screen beat visualizer: hides the cover, title and lyrics, keeps only the transport controls.
    func setVisualizer(_ on: Bool, animated: Bool = true) {
        if on == vizOn { return }
        vizOn = on
        vizBtn.tint = on ? Theme.accent : .white
        onVisualizer?(on)
        let apply = { [weak self] in
            guard let self = self else { return }
            self.content.isHidden = on
            self.content.alphaValue = 1
            self.viz.isHidden = !on
            self.glow.isHidden = on
            self.updateBackground()
            if on { self.viz.start() } else { self.viz.stop() }
            self.needsLayout = true
            self.layoutSubtreeIfNeeded()
        }
        if !animated {
            apply()
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.2
            content.animator().alphaValue = on ? 0 : content.alphaValue
        }, completionHandler: apply)
    }

    @objc private func tapLyrics() { setLyricsVisible(!showLyrics) }
    @objc private func tapGlow() {
        let m = NSMenu()
        for g in [GlowStyle.off, .ambient, .trace] {
            let it = ActionItem(g.title) { [weak self] in self?.setGlow(g) }
            it.state = g == glowStyle ? .on : .off
            m.addItem(it)
        }
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: glowBtn.bounds.height + 4), in: glowBtn)
    }

    func setGlow(_ g: GlowStyle) {
        glowStyle = g
        UserDefaults.standard.set(g.rawValue, forKey: "glowMode")
        glow.style = g
        styleButtons()
        updateBackground()
    }

    /// Edge trace sits on pure black; every other mode keeps the soft album backdrop showing through.
    private func updateBackground() {
        layer?.backgroundColor = NSColor(white: 0, alpha: (glowStyle == .trace || vizOn) ? 1 : 0.28).cgColor
    }

    private func styleButtons() {
        lyricsBtn.tint = showLyrics ? Theme.accent : .white
        glowBtn.tint = glowStyle != .off ? Theme.accent : .white
        lyricsBtn.symbol = showLyrics ? "quote.bubble.fill" : "quote.bubble"
    }

    func setLyricsVisible(_ on: Bool, animated: Bool = true) {
        if on == showLyrics { return }
        showLyrics = on
        UserDefaults.standard.set(on, forKey: "fsLyrics")
        styleButtons()
        if !animated {
            applyMode()
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            content.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self = self else { return }
            self.applyMode()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.35
                self.content.animator().alphaValue = 1
            }
        })
    }

    private func applyMode() {
        lyrics.isHidden = !showLyrics
        titleL.alignment = showLyrics ? .left : .center
        artistL.alignment = showLyrics ? .left : .center
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    // idle handling: hide controls + cursor after a few seconds
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let a = area { removeTrackingArea(a) }
        let a = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(a)
        area = a
    }

    override func mouseMoved(with event: NSEvent) { wake() }

    func wake() {
        setControls(visible: true)
        idleTimer?.invalidate()
        idleTimer = Timer.scheduledTimer(withTimeInterval: 3.5, repeats: false) { [weak self] _ in
            self?.setControls(visible: false)
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }

    func stopIdleTimer() {
        idleTimer?.invalidate()
        idleTimer = nil
    }

    private func setControls(visible: Bool) {
        // keep everything on screen while the search is being used
        if !visible && (searchBar.isEditing || searchPanel.isOpen) {
            idleTimer?.invalidate()
            idleTimer = Timer.scheduledTimer(withTimeInterval: 3.5, repeats: false) { [weak self] _ in
                self?.setControls(visible: false)
            }
            return
        }
        if visible == !controlsHidden { return }
        controlsHidden = !visible
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.4
            controls.animator().alphaValue = visible ? 1 : 0
            closeBtn.animator().alphaValue = visible ? 1 : 0
            lyricsBtn.animator().alphaValue = visible ? 1 : 0
            glowBtn.animator().alphaValue = visible ? 1 : 0
            vizBtn.animator().alphaValue = visible ? 1 : 0
            searchBar.animator().alphaValue = visible ? 1 : 0
        }
    }

    // PlayerSurface
    func showTrack(_ t: Track?) {
        titleL.stringValue = t.map { $0.title.isEmpty ? "Loading…" : $0.title } ?? ""
        artistL.stringValue = t?.artist ?? ""
    }
    func showArt(_ img: NSImage?) {
        setLayerImage(artView, img, fade: true)
        glow.setArt(img)
        viz.setArt(img)
    }
    func showTime(_ t: Double, _ d: Double) { seek.set(time: t, duration: d) }
    func showPlaying(_ p: Bool) {
        transport.setPlaying(p)
        viz.playing = p
    }
    func showShuffle(_ on: Bool) { transport.setShuffle(on) }
    func showRepeat(_ m: RepeatMode) { transport.setRepeat(m) }

    override func layout() {
        super.layout()
        let W = bounds.width, H = bounds.height
        glow.frame = bounds
        viz.frame = bounds
        content.frame = bounds
        let colW: CGFloat
        let colX: CGFloat
        let artSize: CGFloat
        let artX: CGFloat
        if showLyrics {
            colX = W * 0.07
            colW = min(W * 0.36, 560)
            artSize = min(colW, H * 0.44)
            artX = colX
        } else {
            colW = min(W * 0.5, 640)
            colX = (W - colW) / 2
            artSize = min(H * 0.46, W * 0.42)
            artX = (W - artSize) / 2
        }
        let groupH = artSize + 24 + 40 + 26 + 18 + 104
        let top = max((H - groupH) / 2, 60)
        artHost.frame = NSRect(x: artX, y: top, width: artSize, height: artSize)
        artView.frame = artHost.bounds
        artHost.layer?.shadowPath = CGPath(roundedRect: artHost.bounds, cornerWidth: 22, cornerHeight: 22, transform: nil)
        titleL.frame = NSRect(x: colX, y: top + artSize + 24, width: colW, height: 40)
        artistL.frame = NSRect(x: colX, y: top + artSize + 64, width: colW, height: 26)
        if vizOn {
            let vw = min(W * 0.5, 640)
            controls.frame = NSRect(x: (W - vw) / 2, y: H - 150, width: vw, height: 104)
            seek.frame = NSRect(x: 0, y: 0, width: vw, height: 40)
            transport.frame = NSRect(x: 0, y: 46, width: vw, height: 56)
        } else {
            controls.frame = NSRect(x: colX, y: top + artSize + 108, width: colW, height: 104)
        }
        if !vizOn {
            seek.frame = NSRect(x: 0, y: 0, width: colW, height: 40)
            transport.frame = NSRect(x: 0, y: 46, width: colW, height: 56)
        }
        lyrics.frame = NSRect(x: W * 0.47, y: 0, width: W * 0.47, height: H)
        let fs = clampf(H * 0.05, 26, 60)
        if abs(lyrics.fontSize - fs) > 0.5 { lyrics.fontSize = fs }
        closeBtn.frame = NSRect(x: W - 64, y: 22, width: 36, height: 36)
        lyricsBtn.frame = NSRect(x: W - 108, y: 22, width: 36, height: 36)
        glowBtn.frame = NSRect(x: W - 152, y: 22, width: 36, height: 36)
        vizBtn.frame = NSRect(x: W - 196, y: 22, width: 36, height: 36)
        let sw = min(max(W * 0.26, 260), 380)
        searchBar.frame = NSRect(x: (W - sw) / 2, y: 22, width: sw, height: 34)
        let pw = min(max(sw + 120, 460), W - 40)
        searchPanel.maxHeight = max(min(480, H - 110), 140)
        searchPanel.setFrameOrigin(NSPoint(x: (W - pw) / 2, y: 64))
        searchPanel.setFrameSize(NSSize(width: pw, height: searchPanel.frame.height))
    }
}
