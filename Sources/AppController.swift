import AppKit
import AVFoundation
import MediaPlayer

final class AppController: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let engine = PlayerEngine()
    let library = Library()
    let playlists = PlaylistStore()
    let queues = QueueStore()
    let stats = StatsStore.shared

    var window: NSWindow!
    var root: BackdropView!
    var container: MainContainer!
    var sidebar: SidebarView!
    var homePage: HomePage!
    var nowPage: NowPlayingView!
    var libraryPage: ListPage!
    var onlinePage: ListPage!
    var likedPage: ListPage!
    var recentPage: ListPage!
    var playlistPage: ListPage!
    var right: RightPanel!
    var mini: MiniPlayer!
    var fullscreen: FullscreenView!
    var surfaces: [PlayerSurface] = []

    var page: Page = .home
    var liked: [Track] = []
    var recent: [Track] = []
    var offsets: [String: Double] = [:]
    var libraryFilter = ""
    var libraryIndex: [String: Track] = [:]
    var windowVisible = true
    var inFullscreen = false

    // playlists
    var currentPlaylistID: String?
    var playlistTracks: [Track] = []

    // home
    var homeToken = 0
    var homeDirty = true
    var homeShelves: [Shelf] = []
    var homeWork: DispatchWorkItem?
    var derivedWork: DispatchWorkItem?

    // lyrics / artwork
    var lyricsKey = ""
    var lyricsToken = 0
    var assetToken = 0
    var waveToken = 0
    var assetKey = ""
    var currentArt: NSImage?
    var lyricState: LyricState = .none
    var keyMonitor: Any?
    var mouseMonitor: Any?
    var mainBar: SearchBar!
    var mainSession: SearchSession!
    var fullSession: SearchSession!

    // queue
    var queueNotes: [String: String] = [:]
    var lastPositionSave: Double = 0
    var resumePos: Double = 0

    // MARK: launch

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        if let icon = NSImage(named: "AppIcon") { NSApp.applicationIconImage = icon }
        liked = Store.loadTracks("liked")
        recent = Store.loadTracks("recent")
        offsets = (UserDefaults.standard.dictionary(forKey: "lyricOffsets") as? [String: Double]) ?? [:]
        queues.load()

        buildWindow()
        buildMenu()
        wireEngine()
        wireUI()
        installKeyMonitor()
        setupRemoteCommands()

        playlists.onChange = { [weak self] in self?.playlistsChanged() }
        library.onChange = { [weak self] in self?.libraryChanged() }
        Analyzer.shared.onFeature = { id, f in StatsStore.shared.setFeatures(id, f) }

        let vol = UserDefaults.standard.object(forKey: "volume") as? Double ?? 0.8
        engine.player.volume = Float(vol)
        nowPage.setInitialVolume(vol)

        sidebar.setPlaylists(playlists.lists)
        library.start()
        restoreQueue()
        navigate(.home)

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        // Locate yt-dlp once in the background so the first search is instant.
        DispatchQueue.global(qos: .utility).async { _ = YouTube.locate() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { return true }

    func applicationWillTerminate(_ notification: Notification) {
        var snap = engine.snapshot()
        snap.position = engine.currentTime
        queues.active = snap
        queues.saveNowSync()
        QueueStore.savePosition(queueID: snap.id, position: engine.currentTime)
        stats.flush(sync: true)
    }

    /// Reopens the queue you were using, paused where you left off.
    private func restoreQueue() {
        let d = queues.active
        var pos = d.position
        if UserDefaults.standard.string(forKey: "resumeQueue") == d.id {
            pos = UserDefaults.standard.double(forKey: "resumePos")
        }
        resumePos = pos
        engine.loadQueue(d, position: pos, autoplay: false)
        syncModeButtons()
    }

    // MARK: window & views

    private func buildWindow() {
        let rect = NSRect(x: 0, y: 0, width: 1360, height: 860)
        window = NSWindow(contentRect: rect,
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = "Lyric Player"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.minSize = NSSize(width: 1080, height: 700)
        window.backgroundColor = NSColor(srgbRed: 0.04, green: 0.05, blue: 0.16, alpha: 1)
        window.collectionBehavior = [.fullScreenPrimary]
        window.acceptsMouseMovedEvents = true
        window.delegate = self

        root = BackdropView(frame: rect)
        window.contentView = root
        window.center()
        window.setFrameAutosaveName("LyricPlayerMain")

        container = MainContainer(frame: root.bounds)
        container.autoresizingMask = [.width, .height]
        root.addSubview(container)

        sidebar = SidebarView(frame: .zero)
        homePage = HomePage(frame: .zero)
        nowPage = NowPlayingView(frame: .zero)
        libraryPage = ListPage(title: "Library")
        onlinePage = ListPage(title: "YouTube")
        likedPage = ListPage(title: "Liked Songs")
        recentPage = ListPage(title: "Recently Played")
        playlistPage = ListPage(title: "Playlist")
        right = RightPanel(frame: .zero)
        mini = MiniPlayer(frame: .zero)
        fullscreen = FullscreenView(frame: root.bounds)
        fullscreen.autoresizingMask = [.width, .height]

        let pages: [NSView] = [homePage!, nowPage!, libraryPage!, onlinePage!, likedPage!, recentPage!, playlistPage!]
        container.sidebar = sidebar
        container.pages = pages
        container.right = right
        container.mini = mini
        container.addSubview(sidebar)
        for p in pages { container.addSubview(p) }
        container.addSubview(right)
        container.addSubview(mini)
        mainBar = SearchBar(placeholder: "Search songs, albums, artists…")
        let mainPanel = SearchResultsView(frame: .zero)
        container.searchBar = mainBar
        container.searchPanel = mainPanel
        container.addSubview(mainBar)
        container.addSubview(mainPanel)
        mainSession = SearchSession(bar: mainBar, panel: mainPanel)
        let all: [PlayerSurface] = [nowPage!, fullscreen!, mini!]
        surfaces = all
    }

    private func wireCommon(_ l: TrackListView) {
        l.allowsMultiple = true
        l.onPlayNext = { [weak self] ts in
            self?.engine.playNext(ts)
            self?.toast(ts.count == 1 ? "Playing next" : "\(ts.count) songs play next")
        }
        l.onAddToQueue = { [weak self] ts in
            self?.engine.enqueue(ts)
            self?.toast(ts.count == 1 ? "Added to queue" : "Added \(ts.count) songs to queue")
        }
        l.onLike = { [weak self] t in self?.toggleLike(t) }
        l.isLiked = { [weak self] t in self?.isLiked(t) ?? false }
        l.playlistsProvider = { [weak self] in
            var out: [(String, String)] = []
            for p in self?.playlists.lists ?? [] where !p.smart { out.append((p.id, p.name)) }
            return out
        }
        l.onAddToPlaylist = { [weak self] ts, id in self?.addToPlaylist(ts, id) }
    }

    private func configureSearch(_ s: SearchSession) {
        s.library = { [weak self] in self?.library.tracks ?? [] }
        s.onTrack = { [weak self] t, list, src in self?.playSong(t, list, src) }
        s.onAlbum = { [weak self] a in self?.playAlbum(a) }
        s.onLink = { [weak self] u in self?.handleSubmit(u) }
        s.onYouTubeSongs = { [weak self] ts, q in
            self?.onlinePage.list.tracks = ts
            self?.onlinePage.statusL.stringValue = "Songs for “" + q + "”"
        }
    }

    /// Plays a whole album (or playlist) from YouTube, in order.
    func playAlbum(_ a: YouTube.AlbumResult) {
        toast("Loading “" + a.title + "”…")
        YouTube.albumTracks(a) { [weak self] r in
            guard let self = self else { return }
            switch r {
            case .success(let ts):
                self.engine.playContext(ts, start: 0, name: a.title, shuffled: false)
                self.syncModeButtons()
                self.toast("Playing album · \(ts.count) songs")
            case .failure(let e):
                self.toast(e.message)
            }
        }
    }

    private func wireUI() {
        fullSession = SearchSession(bar: fullscreen.searchBar, panel: fullscreen.searchPanel)
        configureSearch(mainSession)
        configureSearch(fullSession)
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] e in
            guard let self = self, e.window === self.window else { return e }
            let hit = self.window.contentView?.superview?.hitTest(e.locationInWindow)
            for s in [self.mainSession!, self.fullSession!] where s.panel.isOpen {
                if let h = hit, h.isDescendant(of: s.panel) || h.isDescendant(of: s.bar) { continue }
                s.close(clear: false)
            }
            return e
        }
        // sidebar
        sidebar.onNavigate = { [weak self] p in self?.navigate(p) }
        sidebar.onAddPlaylist = { [weak self] v in self?.showNewPlaylistMenu(from: v) }
        sidebar.onDropTracks = { [weak self] ts, id in self?.addToPlaylist(ts, id) }
        sidebar.playlistMenu = { [weak self] id in self?.buildPlaylistMenu(id) }
        root.onDrop = { [weak self] urls in self?.handleDrop(urls) }

        // home
        homePage.onResume = { [weak self] in self?.resumeSession() }
        homePage.onMood = { [weak self] m in self?.startStation(m) }
        homePage.onCard = { [weak self] shelf, i in self?.playShelf(shelf, card: i) }
        homePage.onPlayAll = { [weak self] shelf in self?.playShelf(shelf, card: nil) }

        // mini player
        mini.onOpen = { [weak self] in self?.navigate(.nowPlaying) }
        mini.onPlay = { [weak self] in
            guard let self = self else { return }
            if self.engine.current == nil { self.startStation(.taste) } else { self.engine.toggle() }
        }
        mini.onNext = { [weak self] in self?.engine.next() }
        mini.onPrev = { [weak self] in self?.engine.previous() }
        mini.onSeek = { [weak self] f in self?.engine.seek(fraction: f) }
        mini.onQueue = { [weak self] in
            self?.right.select(0)
            self?.toast("Up Next is on the right")
        }

        // transports (normal + full screen share the same wiring)
        for t in [nowPage.transport, fullscreen.transport] {
            t.onPlay = { [weak self] in
                guard let self = self else { return }
                if self.engine.current == nil { self.startStation(.taste) } else { self.engine.toggle() }
            }
            t.onNext = { [weak self] in self?.engine.next() }
            t.onPrev = { [weak self] in self?.engine.previous() }
            t.onShuffle = { [weak self] in self?.toggleShuffle() }
            t.onRepeat = { [weak self] in self?.cycleRepeat() }
        }
        for s in [nowPage.seek, fullscreen.seek] {
            s.onSeek = { [weak self] f in self?.engine.seek(fraction: f) }
        }
        nowPage.wave.onSeek = { [weak self] f in self?.engine.seek(fraction: f) }
        nowPage.onLike = { [weak self] in self?.toggleLikeCurrent() }
        nowPage.onFullscreen = { [weak self] in self?.toggleImmersive() }
        nowPage.onVolume = { [weak self] v in
            self?.engine.player.volume = v
            UserDefaults.standard.set(Double(v), forKey: "volume")
        }
        fullscreen.onClose = { [weak self] in self?.closeImmersive() }
        fullscreen.onVisualizer = { _ in }          // the visualizer no longer listens to the audio

        // lyric views: click-to-seek
        for l in [nowPage.lyrics, right.lyrics, fullscreen.lyrics] {
            l.onSeek = { [weak self] t in self?.engine.seek(t) }
        }
        right.tabs.onSelect = { [weak self] i in
            self?.right.select(i)
            self?.refreshLyricsNow()
        }
        right.earlier.target = self
        right.earlier.action = #selector(lyricsEarlier)
        right.later.target = self
        right.later.action = #selector(lyricsLater)
        right.find.target = self
        right.find.action = #selector(findLyrics)
        right.queueBtn.onTap = { [weak self] in
            guard let self = self else { return }
            self.showQueueMenu(from: self.right.queueBtn)
        }
        right.shuffleUp.target = self
        right.shuffleUp.action = #selector(shuffleUpcomingAction)
        right.clearUp.target = self
        right.clearUp.action = #selector(clearUpcomingAction)

        // lists
        let lists: [TrackListView] = [libraryPage.list, onlinePage.list, likedPage.list, recentPage.list,
                                      playlistPage.list, right.queue, right.history]
        for l in lists { wireCommon(l) }

        libraryPage.list.onPlay = { [weak self] t, all in self?.playSong(t, all, "Library") }
        onlinePage.list.onPlay = { [weak self] t, all in self?.playSong(t, all, "YouTube") }
        likedPage.list.onPlay = { [weak self] t, all in self?.playSong(t, all, "Liked Songs") }
        recentPage.list.onPlay = { [weak self] t, all in self?.playSong(t, all, "Recently Played") }
        engine.autoSimilar = UserDefaults.standard.object(forKey: "autoSimilar") as? Bool ?? true
        engine.onNeedSimilar = { [weak self] seed in self?.findSimilar(seed) }

        // queue panel
        right.queue.noteFor = { [weak self] t in self?.queueNotes[t.id] }
        right.queue.onActivate = { [weak self] tag in
            guard let self = self else { return }
            if tag < 0 { self.engine.toggle() } else { self.engine.jump(to: self.engine.q.pos + 1 + tag) }
        }
        right.queue.onMove = { [weak self] tags, dest in
            self?.engine.moveUpcoming(tags.filter { $0 >= 0 }, to: max(dest, 0))
        }
        right.queue.onInsert = { [weak self] ts, dest in
            self?.engine.insertUpcoming(ts, at: max(dest, 0))
            self?.toast(ts.count == 1 ? "Added to queue" : "Added \(ts.count) songs to queue")
        }
        right.queue.onRemove = { [weak self] tags in
            self?.engine.removeUpcoming(tags.filter { $0 >= 0 })
        }
        right.history.onActivate = { [weak self] tag in self?.engine.jump(to: tag) }

        // playlist page
        playlistPage.list.onActivate = { [weak self] tag in
            guard let self = self, let id = self.currentPlaylistID, let pl = self.playlists.get(id) else { return }
            self.engine.playContext(self.playlistPage.list.tracks, start: tag, name: pl.name)
        }
        playlistPage.list.onMove = { [weak self] tags, dest in
            guard let self = self, let id = self.currentPlaylistID else { return }
            self.playlists.move(indexes: tags, to: dest, in: id)
        }
        playlistPage.list.onInsert = { [weak self] ts, dest in
            guard let self = self, let id = self.currentPlaylistID else { return }
            self.playlists.insert(ts, at: dest, in: id)
        }
        playlistPage.list.onRemove = { [weak self] tags in
            guard let self = self, let id = self.currentPlaylistID else { return }
            self.playlists.remove(indexes: tags, from: id)
        }
        playlistPage.list.onDuplicate = { [weak self] tags in
            guard let self = self, let id = self.currentPlaylistID else { return }
            self.playlists.duplicate(indexes: tags, in: id)
        }

        libraryPage.list.emptyMessage = "No music yet.\nPress “Add Folder”, or drop files onto the window."
        onlinePage.list.emptyMessage = "Use the search bar at the top: YouTube songs and albums\nshow up there (and the latest songs are kept here)."
        likedPage.list.emptyMessage = "Songs you like show up here."
        recentPage.list.emptyMessage = "Nothing played yet."
        playlistPage.list.emptyMessage = "This playlist is empty.\nDrag songs here, or right-click a song → Add to Playlist."
        likedPage.list.tracks = liked
        recentPage.list.tracks = recent
        likedPage.statusL.stringValue = "\(liked.count) songs"
        recentPage.statusL.stringValue = "Last \(recent.count) songs"
        onlinePage.statusL.stringValue = "Search and stream songs from YouTube"

        let addFolder = PillButton(title: "Add Folder", symbol: "folder.badge.plus")
        addFolder.onTap = { [weak self] in self?.addFolderAction() }
        let addFiles = PillButton(title: "Add Files", symbol: "plus")
        addFiles.onTap = { [weak self] in self?.addFilesAction() }
        libraryPage.setActions([addFolder, addFiles])

        for s in surfaces {
            s.showPlaying(false)
            s.showTrack(nil)
            s.showLyricState(.none)
        }
        syncModeButtons()
        nowPage.showWaveform(WaveformGen.decorative(seed: "idle"))
    }

    private func wireEngine() {
        engine.onTrack = { [weak self] t in self?.handleTrack(t) }
        engine.onState = { [weak self] playing in
            guard let self = self else { return }
            for s in self.surfaces { s.showPlaying(playing) }
            MPNowPlayingInfoCenter.default().playbackState = playing ? .playing : .paused
            if !playing && self.engine.currentTime > 0.5 {
                QueueStore.savePosition(queueID: self.engine.q.id, position: self.engine.currentTime)
            }
            self.updateNowPlayingInfo()
            self.updateResumeCard()
        }
        engine.onTick = { [weak self] t, d in self?.tick(t, d) }
        engine.onQueue = { [weak self] in self?.queueChanged() }
        engine.onError = { [weak self] msg in
            guard let self = self else { return }
            for s in self.surfaces { s.showMessage(msg) }
            self.onlinePage.statusL.stringValue = msg
        }
        engine.onLoading = { [weak self] msg in
            guard let self = self else { return }
            for s in self.surfaces { s.showMessage(msg) }
        }
        engine.onEvent = { [weak self] kind, track in
            self?.stats.record(kind, track: track)
            self?.markHomeDirty()
        }
        engine.onNeedMore = { [weak self] mood, exclude, n in
            guard let self = self else { return [] }
            let snap = self.stats.snapshot(liked: self.likedIDs())
            let picks = TasteEngine.mix(library: self.library.tracks, snap: snap, mood: mood, count: n, excluding: exclude)
            var out: [(Track, String)] = []
            for p in picks { out.append((p.track, p.reason)) }
            return out
        }
    }

    // MARK: similar-song autoplay

    private var similarBusy = false

    /// Double-click a song: it plays, and what follows is similar music (not the list order, not repeats).
    private func playSong(_ t: Track, _ all: [Track], _ name: String) {
        if engine.autoSimilar {
            engine.playContext([t], start: 0, name: t.title.isEmpty ? name : "Similar to " + t.title)
        } else {
            engine.play(t, in: all, name: name)
        }
    }

    private func normTitle(_ t: Track) -> String {
        let junk = CharacterSet.alphanumerics.inverted
        let a = t.title.lowercased().components(separatedBy: junk).joined()
        let b = t.artist.lowercased().components(separatedBy: junk).joined()
        return a + "|" + b
    }

    private func findSimilar(_ seed: Track) {
        if similarBusy || seed.title.isEmpty && seed.kind == .local { return }
        similarBusy = true
        var avoid = Set<String>()
        var avoidTitles = Set<String>()
        for it in engine.q.items.suffix(200) {
            avoid.insert(it.track.id)
            avoidTitles.insert(normTitle(it.track))
        }
        let finish: ([(Track, String)]) -> Void = { [weak self] picks in
            guard let self = self else { return }
            self.similarBusy = false
            var out: [(Track, String)] = []
            var seen = avoidTitles
            for p in picks where !avoid.contains(p.0.id) && seen.insert(self.normTitle(p.0)).inserted {
                out.append(p)
                if out.count >= 15 { break }
            }
            self.engine.appendPicks(out)
        }
        let reason = seed.title.isEmpty ? "Similar vibe" : "Similar to " + seed.title
        if seed.kind == .youtube {
            YouTube.related(videoID: seed.id) { ts in finish(ts.map { ($0, reason) }) }
            return
        }
        let lib = library.tracks
        let snap = stats.snapshot(liked: likedIDs())
        DispatchQueue.global(qos: .utility).async {
            var picks: [(Track, String)] = []
            for p in Recommender.similarTracks(seed: seed, library: lib, snap: snap, limit: 40) where !avoid.contains(p.track.id) {
                picks.append((p.track, p.reason))
            }
            if picks.count < 8 {
                var ex = avoid
                for p in picks { ex.insert(p.0.id) }
                for p in TasteEngine.mix(library: lib, snap: snap, mood: .chill, count: 20, excluding: ex) {
                    picks.append((p.track, p.reason))
                }
            }
            DispatchQueue.main.async { finish(picks) }
        }
    }

    @objc func toggleAutoSimilar() {
        engine.autoSimilar = !engine.autoSimilar
        UserDefaults.standard.set(engine.autoSimilar, forKey: "autoSimilar")
        toast(engine.autoSimilar ? "Similar songs will play next" : "Autoplay similar songs is off")
    }

    func toast(_ s: String) { Toast.show(in: root, s) }

    func likedIDs() -> Set<String> {
        var s = Set<String>()
        for t in liked { s.insert(t.id) }
        return s
    }

    // MARK: navigation

    func navigate(_ p: Page) {
        page = p
        homePage.isHidden = p != .home
        nowPage.isHidden = p != .nowPlaying
        libraryPage.isHidden = p != .library
        onlinePage.isHidden = p != .online
        likedPage.isHidden = p != .liked
        recentPage.isHidden = p != .recent
        var isPlaylist = false
        if case .playlist = p { isPlaylist = true }
        playlistPage.isHidden = !isPlaylist
        container.showMini = (p != .nowPlaying)
        sidebar.select(p)
        switch p {
        case .home:
            homePage.refreshTiles()
            updateHomeHeader()
            updateResumeCard()
            refreshHome(force: homeDirty || homeShelves.isEmpty)
        case .library:
            libraryChanged()
        case .playlist(let id):
            showPlaylist(id)
        default:
            break
        }
        refreshLyricsNow()
    }

    func refreshLyricsNow() {
        let t = engine.currentTime
        nowPage.lyrics.update(time: t)
        right.lyrics.update(time: t)
        fullscreen.lyrics.update(time: t)
    }

    // MARK: playback events

    private func handleTrack(_ maybe: Track?) {
        guard let t = maybe else {
            for s in surfaces {
                s.showTrack(nil)
                s.showArt(nil)
                s.showLiked(false)
                s.showTime(0, 0)
            }
            assetToken += 1
            lyricsToken += 1
            assetKey = ""
            lyricsKey = ""
            currentArt = nil
            root.setArt(nil)
            for v in [nowPage.lyrics, right.lyrics, fullscreen.lyrics] { v.setLyrics(nil, message: "") }
            setLyricState(.none)
            right.setSource("")
            for l in allTrackLists() { l.playingID = nil }
            updateNowPlayingInfo()
            updateResumeCard()
            return
        }

        for s in surfaces {
            s.showTrack(t)
            s.showLiked(isLiked(t))
        }
        for l in allTrackLists() { l.playingID = t.id }
        fullscreen.viz.trackChanged()

        if engine.wantsPlay && !t.title.isEmpty {
            recent.removeAll { $0 == t }
            recent.insert(t, at: 0)
            if recent.count > 60 { recent.removeLast(recent.count - 60) }
            Store.saveTracks(recent, "recent")
            recentPage.list.tracks = recent
            recentPage.list.playingID = t.id
            recentPage.statusL.stringValue = "Last \(recent.count) songs"
        }

        let key = t.id + "|" + t.title + "|" + t.artist
        if assetKey != t.id {
            assetKey = t.id
            loadAssets(for: t)
        }
        if t.kind == .youtube && !t.title.isEmpty && key != lyricsKey {
            lyricsKey = key
            loadLyrics(for: t, embedded: nil)
        }
        updateNowPlayingInfo()
        updateResumeCard()
    }

    private func allTrackLists() -> [TrackListView] {
        return [libraryPage.list, onlinePage.list, likedPage.list, recentPage.list, playlistPage.list,
                right.queue, right.history]
    }

    private func loadAssets(for t: Track) {
        assetToken += 1
        let token = assetToken
        waveToken += 1
        let wtok = waveToken
        lyricsKey = ""
        setLyricsMessage("Searching lyrics…")
        currentArt = nil
        for s in surfaces { s.showArt(nil) }
        root.setArt(nil)
        let decorative = WaveformGen.decorative(seed: t.id)
        for s in surfaces { s.showWaveform(decorative) }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var art: NSImage? = nil
            var embedded = ""
            if t.kind == .local, let url = t.fileURL {
                let d = LocalMeta.details(url, wantLyrics: true)
                if let data = d.art { art = ImageUtil.downsample(data, maxPixel: 1200) }
                embedded = d.lyrics
            } else if let s = t.artURL {
                art = ImageUtil.fetchYouTubeArt(s, maxPixel: 900)
            }
            let tiny = art.flatMap { ImageUtil.tinyBackdrop(from: $0) }
            DispatchQueue.main.async {
                guard let self = self, token == self.assetToken else { return }
                self.currentArt = art
                for s in self.surfaces { s.showArt(art) }
                self.root.setArt(tiny)
                self.updateNowPlayingInfo()
                if t.kind == .local {
                    let cur = self.engine.current ?? t
                    self.lyricsKey = cur.id + "|local"
                    self.loadLyrics(for: cur, embedded: embedded)
                }
            }
            if t.kind == .local, let url = t.fileURL {
                if let peaks = WaveformGen.analyze(url: url, bars: 180) {
                    DispatchQueue.main.async {
                        guard let self = self, wtok == self.waveToken else { return }
                        for s in self.surfaces { s.showWaveform(peaks) }
                    }
                }
            }
        }
    }

    private func tick(_ t: Double, _ d: Double) {
        resumePos = t
        if abs(t - lastPositionSave) > 8 {
            QueueStore.savePosition(queueID: engine.q.id, position: t)
            lastPositionSave = t
        }
        guard windowVisible else { return }
        if inFullscreen {
            fullscreen.showTime(t, d)
            if fullscreen.showLyrics && !fullscreen.vizOn { fullscreen.lyrics.update(time: t) }
            return
        }
        if page == .nowPlaying {
            nowPage.showTime(t, d)
            nowPage.lyrics.update(time: t)
        } else {
            mini.showTime(t, d)
            if lyricState == .synced { mini.setLine(nowPage.lyrics.currentLine(time: t)) }
        }
        if right.tab == 1 { right.lyrics.update(time: t) }
    }

    // MARK: queue panel + persistence

    private func queueInfo() -> String {
        let q = engine.q
        if let raw = q.station, let m = Mood(rawValue: raw) {
            return "\(m.title) station · \(q.upcomingCount) up next"
        }
        return "\(q.name) queue · \(q.upcomingCount) up next"
    }

    private func queueChanged() {
        let q = engine.q

        var rows: [ListRow] = []
        var notes: [String: String] = [:]
        if let cur = q.current {
            rows.append(.header("Now Playing"))
            rows.append(.track(cur, -1))
        }
        let up = q.upcoming
        let e = q.explicitCount
        if e > 0 {
            rows.append(.header("Next in Queue"))
            for i in 0..<e {
                rows.append(.track(up[i].track, i))
                if let r = up[i].reason { notes[up[i].track.id] = r }
            }
        }
        if up.count > e {
            let name = q.contextName.isEmpty ? "your queue" : q.contextName
            rows.append(.header("Next from " + name))
            for i in e..<up.count {
                rows.append(.track(up[i].track, i))
                if let r = up[i].reason { notes[up[i].track.id] = r }
            }
        }
        queueNotes = notes
        right.queue.setRows(rows)
        right.queue.playingID = q.current?.id

        var hrows: [ListRow] = []
        let hist = q.history
        var i = hist.count - 1
        while i >= 0 {
            hrows.append(.track(hist[i].track, i))
            i -= 1
        }
        right.history.setRows(hrows)

        let source = q.contextName.isEmpty ? "Nothing queued" : "Playing from " + q.contextName
        right.setQueueInfo(name: q.name, info: source + " · \(q.upcomingCount) up next")
        let info = queueInfo()
        for s in surfaces { s.showQueueInfo(info) }
        syncModeButtons()

        queues.active = q
        queues.scheduleSave()
        updateResumeCard()
        if page == .home { updateHomeHeader() }
    }

    private func syncModeButtons() {
        for s in surfaces {
            s.showShuffle(engine.shuffle)
            s.showRepeat(engine.repeatMode)
        }
    }

    @objc func shuffleUpcomingAction() {
        engine.shuffleUpcoming()
        toast("Shuffled what's coming up")
    }

    @objc func clearUpcomingAction() {
        engine.clearUpcoming()
        toast("Cleared upcoming")
    }

    // MARK: several queues

    private func showQueueMenu(from view: NSView) {
        let m = NSMenu()
        for q in queues.queues {
            let id = q.id
            let it = ActionItem(q.name) { [weak self] in self?.switchQueue(id) }
            it.state = (id == queues.activeID) ? .on : .off
            m.addItem(it)
        }
        m.addItem(NSMenuItem.separator())

        let sub = NSMenu()
        for n in ["Work", "Chill", "Late Night"] {
            sub.addItem(ActionItem(n) { [weak self] in self?.createQueue(n) })
        }
        sub.addItem(NSMenuItem.separator())
        sub.addItem(ActionItem("Custom…") { [weak self] in
            if let name = Dialogs.prompt(title: "New Queue", message: "Name this queue.") { self?.createQueue(name) }
        })
        let newItem = NSMenuItem(title: "New Queue", action: nil, keyEquivalent: "")
        newItem.submenu = sub
        m.addItem(newItem)

        m.addItem(ActionItem("Rename Queue…") { [weak self] in
            guard let self = self else { return }
            if let name = Dialogs.prompt(title: "Rename Queue", message: "New name.", initial: self.engine.q.name) {
                self.engine.rename(name)
            }
        })
        if queues.queues.count > 1 {
            m.addItem(ActionItem("Delete This Queue") { [weak self] in self?.deleteActiveQueue() })
        }
        m.addItem(NSMenuItem.separator())
        m.addItem(ActionItem("Save Queue as Playlist…") { [weak self] in self?.saveQueueAsPlaylist() })
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 4), in: view)
    }

    private func stashActiveQueue() {
        var cur = engine.snapshot()
        cur.position = engine.currentTime
        queues.active = cur
    }

    func switchQueue(_ id: String) {
        if id == queues.activeID { return }
        stashActiveQueue()
        let playing = engine.wantsPlay
        queues.switchTo(id)
        let d = queues.active
        engine.loadQueue(d, position: d.position, autoplay: playing)
        queues.saveNow()
        toast("Switched to the \(d.name) queue")
    }

    func createQueue(_ name: String) {
        stashActiveQueue()
        let wasPlaying = engine.wantsPlay
        let q = queues.create(name: name)
        queues.switchTo(q.id)
        engine.loadQueue(queues.active, position: 0, autoplay: wasPlaying)
        queues.saveNow()
        toast("New queue: \(name)")
    }

    private func deleteActiveQueue() {
        let id = queues.activeID
        stashActiveQueue()
        let playing = engine.wantsPlay
        queues.delete(id)
        let d = queues.active
        engine.loadQueue(d, position: d.position, autoplay: playing)
        queues.saveNow()
        toast("Queue deleted")
    }

    private func saveQueueAsPlaylist() {
        let q = engine.q
        var tracks: [Track] = []
        if let c = q.current { tracks.append(c) }
        for it in q.upcoming { tracks.append(it.track) }
        if tracks.isEmpty {
            toast("The queue is empty")
            return
        }
        addToPlaylist(tracks, nil, suggestedName: q.name + " queue")
    }

    // MARK: lyrics

    private func setLyricState(_ s: LyricState) {
        lyricState = s
        for v in surfaces { v.showLyricState(s) }
    }

    private func setLyricsMessage(_ m: String) {
        for v in [nowPage.lyrics, right.lyrics, fullscreen.lyrics] { v.setLyrics(nil, message: m) }
        right.setSource("")
        setLyricState(m.isEmpty ? .none : .searching)
    }

    private func applyLyrics(_ d: LyricsData?, for t: Track) {
        let off = offsets[t.id] ?? 0
        let msg = "No lyrics found.\nUse the search button in the Lyrics tab."
        for v in [nowPage.lyrics, right.lyrics, fullscreen.lyrics] {
            v.offset = off
            v.setLyrics(d, message: msg)
        }
        right.setOffset(off)
        if let d = d {
            right.setSource(d.source + (d.isSynced ? " · synced" : " · not synced"))
            setLyricState(d.isSynced ? .synced : (d.hasText ? .plain : .none))
        } else {
            right.setSource("")
            setLyricState(.none)
        }
        refreshLyricsNow()
    }

    private func loadLyrics(for t: Track, embedded: String?) {
        lyricsToken += 1
        let token = lyricsToken
        if let c = LyricsCache.load(t.id) { applyLyrics(c, for: t); return }
        var embeddedData: LyricsData? = nil
        if let e = embedded, !e.trimmed.isEmpty {
            let d = LyricsData(raw: e, plain: e, source: "Embedded")
            if d.isSynced { applyLyrics(d, for: t); return }
            embeddedData = LyricsData(raw: "", plain: e, source: "Embedded")
        }
        setLyricsMessage("Searching lyrics…")
        LRCLib.autoFetch(title: t.title, artist: t.artist, album: t.album, duration: t.duration) { [weak self] d in
            guard let self = self, token == self.lyricsToken else { return }
            if let d = d {
                LyricsCache.save(t.id, d)
                self.applyLyrics(d, for: t)
            } else {
                self.applyLyrics(embeddedData, for: t)
            }
        }
    }

    private func adjustOffset(_ delta: Double) {
        guard let t = engine.current else { return }
        let v = ((offsets[t.id] ?? 0) + delta * 100).rounded() / 100
        offsets[t.id] = v
        UserDefaults.standard.set(offsets, forKey: "lyricOffsets")
        for l in [nowPage.lyrics, right.lyrics, fullscreen.lyrics] { l.offset = v }
        right.setOffset(v)
        refreshLyricsNow()
    }

    @objc func lyricsEarlier() { adjustOffset(-0.25) }
    @objc func lyricsLater() { adjustOffset(0.25) }

    @objc func findLyrics() {
        guard let t = engine.current else { return }
        let alert = NSAlert()
        alert.messageText = "Search lyrics on LRCLIB"
        alert.informativeText = "Edit the search if the right song wasn't found automatically."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = (t.artist + " " + t.title).trimmed
        alert.accessoryView = field
        alert.addButton(withTitle: "Search")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let q = field.stringValue.trimmed
        if q.isEmpty { return }
        right.setSource("Searching…")
        LRCLib.search(query: q) { [weak self] results in
            self?.showLyricChoices(results)
        }
    }

    private func showLyricChoices(_ rs: [LRCLibResult]) {
        let usable = rs.filter { !$0.instrumental && (!$0.synced.isEmpty || !$0.plain.isEmpty) }.prefix(15)
        right.setSource("")
        if usable.isEmpty {
            Dialogs.info("No lyrics found", "LRCLIB has nothing for that search. Try different words.")
            return
        }
        let menu = NSMenu()
        for r in usable {
            let tag = r.synced.isEmpty ? "  (plain)" : "  ♪ synced"
            let title = r.artist + " – " + r.title + "  " + fmtTime(r.duration) + tag
            menu.addItem(ActionItem(title) { [weak self] in
                guard let self = self, let t = self.engine.current else { return }
                let d = LyricsData(raw: r.synced, plain: r.plain, source: "LRCLIB")
                LyricsCache.save(t.id, d)
                self.applyLyrics(d, for: t)
            })
        }
        let b = right.find
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.height), in: b)
    }

    // MARK: search / YouTube

    private func handleSubmit(_ text: String) {
        let q = text.trimmed
        if q.isEmpty { return }
        if let vid = YouTube.videoID(from: q) {
            let t = Track.youtube(id: vid)
            engine.playContext([t], start: 0, name: "YouTube")
            navigate(.nowPlaying)
            return
        }
        if q.lowercased().hasPrefix("http") {
            navigate(.online)
            onlinePage.statusL.stringValue = "That doesn't look like a YouTube video link."
            return
        }
        navigate(.online)
        onlinePage.statusL.stringValue = "Searching songs for “" + q + "”…"
        onlinePage.list.tracks = []
        YouTube.search(q) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let tracks):
                self.onlinePage.list.tracks = tracks
                self.onlinePage.statusL.stringValue = "Songs for “" + q + "” — double-click to play; similar songs follow"
            case .failure(let e):
                self.onlinePage.statusL.stringValue = e.message
            }
        }
    }

    @objc func openYouTubeLink() {
        let alert = NSAlert()
        alert.messageText = "Play a YouTube link"
        alert.informativeText = "Paste a video URL (or type a song name to search)."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        field.placeholderString = "https://www.youtube.com/watch?v=…"
        if let s = NSPasteboard.general.string(forType: .string), YouTube.videoID(from: s) != nil { field.stringValue = s }
        alert.accessoryView = field
        alert.addButton(withTitle: "Play")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        if alert.runModal() == .alertFirstButtonReturn { handleSubmit(field.stringValue) }
    }

    // MARK: library

    private func libraryChanged() {
        let all = library.tracks
        let shown: [Track]
        if libraryFilter.isEmpty {
            shown = all
        } else {
            shown = all.filter { ($0.title + " " + $0.artist + " " + $0.album).lowercased().contains(libraryFilter) }
        }
        libraryPage.list.tracks = shown
        libraryPage.statusL.stringValue = libraryFilter.isEmpty ? "\(all.count) songs" : "\(shown.count) of \(all.count) songs"
        scheduleDerived()
    }

    /// Index / analysis / shelves are rebuilt once the library stops changing.
    private func scheduleDerived() {
        derivedWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.rebuildDerived() }
        derivedWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: w)
    }

    private func rebuildDerived() {
        var idx: [String: Track] = [:]
        for t in library.tracks { idx[t.id] = t }
        libraryIndex = idx
        var todo: [Track] = []
        for t in library.tracks where stats.features[t.id] == nil { todo.append(t) }
        if !todo.isEmpty { Analyzer.shared.schedule(todo) }
        markHomeDirty()
        if case .playlist(let id) = page { showPlaylist(id) }
    }

    @objc func addFolderAction() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = true
        p.prompt = "Add"
        if p.runModal() == .OK { library.addRoots(p.urls) }
    }

    @objc func addFilesAction() {
        let p = NSOpenPanel()
        p.canChooseDirectories = false
        p.canChooseFiles = true
        p.allowsMultipleSelection = true
        p.prompt = "Add"
        if p.runModal() == .OK {
            let ok = p.urls.filter { Library.exts.contains($0.pathExtension.lowercased()) }
            library.addRoots(ok)
            playFirst(ok)
        }
    }

    private func handleDrop(_ urls: [URL]) {
        library.addRoots(urls)
        playFirst(urls)
    }

    private func playFirst(_ urls: [URL]) {
        guard let first = urls.first(where: { Library.exts.contains($0.pathExtension.lowercased()) }) else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let t = LocalMeta.read(first)
            DispatchQueue.main.async { self?.engine.playContext([t], start: 0, name: "Added files") }
        }
    }

    // MARK: liked / modes

    func isLiked(_ t: Track) -> Bool { return liked.contains(t) }

    func toggleLike(_ t: Track) {
        if let i = liked.firstIndex(of: t) {
            liked.remove(at: i)
            stats.record(.unliked, track: t)
        } else {
            liked.insert(t, at: 0)
            stats.record(.liked, track: t)
        }
        Store.saveTracks(liked, "liked")
        likedPage.list.tracks = liked
        likedPage.statusL.stringValue = "\(liked.count) songs"
        if let c = engine.current {
            for s in surfaces { s.showLiked(isLiked(c)) }
        }
        markHomeDirty()
    }

    func toggleLikeCurrent() {
        if let c = engine.current { toggleLike(c) }
    }

    func toggleShuffle() {
        engine.shuffle = !engine.shuffle
        syncModeButtons()
    }

    func cycleRepeat() {
        let all: [RepeatMode] = [.off, .all, .one]
        let i = all.firstIndex(of: engine.repeatMode) ?? 0
        engine.repeatMode = all[(i + 1) % all.count]
        syncModeButtons()
    }

    // MARK: Home

    private func updateHomeHeader() {
        let n = library.tracks.count
        homePage.setGreeting(DayPart.greeting(), sub: "\(n) songs in your library · \(engine.q.name) queue")
    }

    func updateResumeCard() {
        let q = engine.q
        if let t = q.current {
            let playing = engine.wantsPlay
            var detail = t.artist.isEmpty ? q.name + " queue" : t.artist + " · " + q.name + " queue"
            if !playing && resumePos > 5 { detail += " · " + fmtTime(resumePos) }
            homePage.setResume(kicker: playing ? "Now playing" : "Resume last session",
                               title: t.title.isEmpty ? "Loading…" : t.title, detail: detail, track: t)
        } else {
            homePage.setResume(kicker: "Start listening", title: "Play your mix",
                               detail: "A taste mix built from your library", track: nil)
        }
    }

    func markHomeDirty() {
        homeDirty = true
        if page == .home {
            homeWork?.cancel()
            let w = DispatchWorkItem { [weak self] in self?.refreshHome(force: true) }
            homeWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: w)
        }
    }

    private func refreshHome(force: Bool) {
        if !force { return }
        homeDirty = false
        homeToken += 1
        let tok = homeToken
        let lib = library.tracks
        let rec = recent
        let seed: Track? = engine.current ?? recent.first
        let snap = stats.snapshot(liked: likedIDs())
        let now = Date()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let shelves = HomeModel.build(library: lib, recent: rec, seed: seed, snap: snap, now: now)
            DispatchQueue.main.async {
                guard let self = self, tok == self.homeToken else { return }
                self.homeShelves = shelves
                self.homePage.setShelves(shelves)
            }
        }
    }

    func resumeSession() {
        if engine.current != nil {
            engine.resume()
            navigate(.nowPlaying)
        } else {
            startStation(.taste)
        }
    }

    func startStation(_ mood: Mood) {
        let lib = library.tracks
        if lib.isEmpty {
            toast("Add some music first")
            navigate(.library)
            return
        }
        toast("Starting \(mood.title)…")
        let snap = stats.snapshot(liked: likedIDs())
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let picks = TasteEngine.mix(library: lib, snap: snap, mood: mood, count: 25, excluding: [])
            DispatchQueue.main.async {
                guard let self = self, !picks.isEmpty else { return }
                var reasons: [String: String] = [:]
                var tracks: [Track] = []
                for p in picks {
                    tracks.append(p.track)
                    reasons[p.track.id] = p.reason
                }
                self.engine.playContext(tracks, start: 0, name: mood.title, station: mood, shuffled: false, reasons: reasons)
                self.navigate(.nowPlaying)
            }
        }
    }

    private func playShelf(_ shelf: Shelf, card: Int?) {
        if shelf.id == "artists" {
            if let i = card, i >= 0 && i < shelf.cards.count, let list = shelf.cards[i].playList {
                engine.playContext(list, start: 0, name: shelf.cards[i].title)
            } else if !shelf.playAll.isEmpty {
                engine.playContext(shelf.playAll, start: 0, name: shelf.title)
            }
            return
        }
        if shelf.playAll.isEmpty { return }
        var reasons: [String: String] = [:]
        for c in shelf.cards { reasons[c.track.id] = c.reason }
        let isTaste = (shelf.id == "taste")
        engine.playContext(shelf.playAll, start: card ?? 0, name: shelf.title, station: isTaste ? Mood.taste : nil,
                           shuffled: isTaste ? false : nil, reasons: reasons)
    }

    // MARK: playlists

    private func playlistsChanged() {
        sidebar.setPlaylists(playlists.lists)
        if case .playlist(let id) = page {
            if playlists.get(id) == nil { navigate(.home) } else { showPlaylist(id) }
        }
    }

    private func resolveTracks(_ pl: Playlist) -> [Track] {
        if pl.smart {
            let ctx = SmartContext(snap: stats.snapshot(liked: likedIDs()), now: Date().timeIntervalSince1970)
            return SmartEval.evaluate(pl, library: library.tracks, ctx: ctx)
        }
        var out: [Track] = []
        for t in pl.tracks { out.append(libraryIndex[t.id] ?? t) }
        return out
    }

    private func formatLength(_ tracks: [Track]) -> String {
        var total = 0.0
        for t in tracks { total += t.duration }
        if total <= 0 { return "" }
        let mins = Int(total / 60)
        if mins >= 60 { return " · \(mins / 60) hr \(mins % 60) min" }
        return " · \(mins) min"
    }

    private func showPlaylist(_ id: String) {
        guard let pl = playlists.get(id) else { navigate(.home); return }
        currentPlaylistID = id
        let pg = playlistPage!
        pg.titleL.stringValue = pl.name
        let l = pg.list
        l.reorderable = !pl.smart
        l.acceptsDrops = !pl.smart
        l.removeTitle = pl.smart ? nil : "Remove"
        l.canDuplicate = !pl.smart
        pg.setActions(makePlaylistActions(pl))

        if pl.smart {
            pg.statusL.stringValue = "Smart playlist · " + SmartEval.describe(pl.rules)
            let lib = library.tracks
            let ctx = SmartContext(snap: stats.snapshot(liked: likedIDs()), now: Date().timeIntervalSince1970)
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let out = SmartEval.evaluate(pl, library: lib, ctx: ctx)
                DispatchQueue.main.async {
                    guard let self = self, self.currentPlaylistID == id else { return }
                    self.setPlaylistTracks(out, pl)
                }
            }
        } else {
            setPlaylistTracks(resolveTracks(pl), pl)
        }
    }

    private func setPlaylistTracks(_ tracks: [Track], _ pl: Playlist) {
        playlistTracks = tracks
        playlistPage.list.tracks = tracks
        playlistPage.list.playingID = engine.current?.id
        let base = "\(tracks.count) songs" + formatLength(tracks)
        if pl.smart {
            playlistPage.statusL.stringValue = base + "  ·  " + SmartEval.describe(pl.rules)
        } else {
            playlistPage.statusL.stringValue = base
        }
    }

    private func makePlaylistActions(_ pl: Playlist) -> [NSButton] {
        let id = pl.id
        var out: [NSButton] = []

        let play = PillButton(title: "Play", symbol: "play.fill")
        play.onTap = { [weak self] in self?.playPlaylist(shuffled: false) }
        let shuffle = PillButton(title: "Shuffle", symbol: "shuffle")
        shuffle.onTap = { [weak self] in self?.playPlaylist(shuffled: true) }
        let queue = PillButton(title: "Add to Queue", symbol: "plus")
        queue.onTap = { [weak self] in
            guard let self = self else { return }
            self.engine.enqueue(self.playlistTracks)
            self.toast("Added \(self.playlistTracks.count) songs to the queue")
        }
        let next = PillButton(title: "Play Next", symbol: "text.insert")
        next.onTap = { [weak self] in
            guard let self = self else { return }
            self.engine.playNext(self.playlistTracks)
            self.toast("\(self.playlistTracks.count) songs play next")
        }
        let export = PillButton(title: "Export .m3u8", symbol: "square.and.arrow.up")
        export.onTap = { [weak self] in self?.exportPlaylist(id) }
        out.append(contentsOf: [play, shuffle, queue, next])

        if pl.smart {
            let edit = PillButton(title: "Edit Rules", symbol: "slider.horizontal.3")
            edit.onTap = { [weak self] in self?.editSmart(id) }
            out.append(edit)
        } else {
            let dup = PillButton(title: "Duplicate Selected", symbol: "plus.square.on.square")
            dup.onTap = { [weak self] in
                guard let self = self else { return }
                let tags = self.playlistPage.list.selectedTags()
                if tags.isEmpty { self.toast("Select songs first"); return }
                self.playlists.duplicate(indexes: tags, in: id)
            }
            let rem = PillButton(title: "Remove Selected", symbol: "trash")
            rem.onTap = { [weak self] in
                guard let self = self else { return }
                let tags = self.playlistPage.list.selectedTags()
                if tags.isEmpty { self.toast("Select songs first"); return }
                self.playlists.remove(indexes: tags, from: id)
            }
            out.append(contentsOf: [dup, rem])
        }
        out.append(export)
        return out
    }

    private func playPlaylist(shuffled: Bool) {
        guard let id = currentPlaylistID, let pl = playlists.get(id) else { return }
        let tracks = playlistTracks
        if tracks.isEmpty {
            toast("This playlist is empty")
            return
        }
        let start = shuffled ? Int.random(in: 0..<tracks.count) : 0
        engine.playContext(tracks, start: start, name: pl.name, shuffled: shuffled)
        syncModeButtons()
    }

    func addToPlaylist(_ ts: [Track], _ id: String?, suggestedName: String = "") {
        if let id = id {
            let n = playlists.append(ts, to: id)
            let name = playlists.get(id)?.name ?? "playlist"
            toast(n > 0 ? "Added \(n) to \(name)" : "Already in \(name)")
            return
        }
        guard let name = Dialogs.prompt(title: "New Playlist", message: "Name your playlist.", initial: suggestedName) else { return }
        var seen = Set<String>()
        var unique: [Track] = []
        for t in ts where seen.insert(t.id).inserted { unique.append(t) }
        let p = playlists.add(Playlist.newManual(name: name, tracks: unique))
        toast("Created \(name) with \(unique.count) songs")
        navigate(.playlist(p.id))
    }

    private func showNewPlaylistMenu(from view: NSView) {
        let m = NSMenu()
        m.addItem(ActionItem("New Playlist…") { [weak self] in self?.newPlaylist() })
        m.addItem(ActionItem("New Smart Playlist…") { [weak self] in self?.newSmartPlaylist() })
        let sub = NSMenu()
        for n in SmartPresets.names {
            sub.addItem(ActionItem(n) { [weak self] in
                guard let self = self, let p = SmartPresets.make(n) else { return }
                let added = self.playlists.add(p)
                self.navigate(.playlist(added.id))
            })
        }
        let presets = NSMenuItem(title: "Smart Playlist Presets", action: nil, keyEquivalent: "")
        presets.submenu = sub
        m.addItem(presets)
        m.addItem(NSMenuItem.separator())
        m.addItem(ActionItem("Import Playlist (.m3u / .m3u8)…") { [weak self] in self?.importPlaylist() })
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 4), in: view)
    }

    @objc func newPlaylist() {
        guard let name = Dialogs.prompt(title: "New Playlist", message: "Name your playlist.") else { return }
        let p = playlists.add(Playlist.newManual(name: name))
        navigate(.playlist(p.id))
    }

    @objc func newSmartPlaylist() {
        guard let p = Dialogs.editSmart(nil) else { return }
        let added = playlists.add(p)
        navigate(.playlist(added.id))
    }

    private func editSmart(_ id: String) {
        guard let pl = playlists.get(id), let edited = Dialogs.editSmart(pl) else { return }
        playlists.replace(edited)
    }

    private func buildPlaylistMenu(_ id: String) -> NSMenu? {
        guard let pl = playlists.get(id) else { return nil }
        let m = NSMenu()
        m.addItem(ActionItem("Play") { [weak self] in
            guard let self = self else { return }
            let t = self.resolveTracks(pl)
            if !t.isEmpty { self.engine.playContext(t, start: 0, name: pl.name, shuffled: false) }
        })
        m.addItem(ActionItem("Shuffle") { [weak self] in
            guard let self = self else { return }
            let t = self.resolveTracks(pl)
            if !t.isEmpty { self.engine.playContext(t, start: Int.random(in: 0..<t.count), name: pl.name, shuffled: true) }
        })
        m.addItem(ActionItem("Play Next") { [weak self] in
            guard let self = self else { return }
            let t = self.resolveTracks(pl)
            self.engine.playNext(t)
            self.toast("\(t.count) songs play next")
        })
        m.addItem(ActionItem("Add to Queue") { [weak self] in
            guard let self = self else { return }
            let t = self.resolveTracks(pl)
            self.engine.enqueue(t)
            self.toast("Added \(t.count) songs to the queue")
        })
        m.addItem(NSMenuItem.separator())
        m.addItem(ActionItem("Rename…") { [weak self] in
            if let name = Dialogs.prompt(title: "Rename Playlist", message: "New name.", initial: pl.name) {
                self?.playlists.rename(id, to: name)
            }
        })
        if pl.smart {
            m.addItem(ActionItem("Edit Rules…") { [weak self] in self?.editSmart(id) })
        }
        m.addItem(ActionItem("Export as .m3u8…") { [weak self] in self?.exportPlaylist(id) })
        m.addItem(NSMenuItem.separator())
        m.addItem(ActionItem("Delete Playlist") { [weak self] in
            let a = NSAlert()
            a.messageText = "Delete “" + pl.name + "”?"
            a.informativeText = "The songs stay in your library."
            a.addButton(withTitle: "Delete")
            a.addButton(withTitle: "Cancel")
            if a.runModal() == .alertFirstButtonReturn { self?.playlists.delete(id) }
        })
        return m
    }

    private func exportPlaylist(_ id: String) {
        guard let pl = playlists.get(id) else { return }
        let tracks = resolveTracks(pl)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = pl.name + ".m3u8"
        panel.allowedFileTypes = ["m3u8", "m3u"]
        panel.message = "Export as an M3U playlist"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try M3U.export(tracks, to: url)
            toast("Exported \(tracks.count) songs")
        } catch {
            Dialogs.info("Couldn't export", "\(error.localizedDescription)")
        }
    }

    @objc func importPlaylist() {
        let p = NSOpenPanel()
        p.allowedFileTypes = ["m3u", "m3u8"]
        p.allowsMultipleSelection = false
        p.canChooseDirectories = false
        p.message = "Choose an .m3u or .m3u8 playlist"
        guard p.runModal() == .OK, let url = p.url else { return }
        let entries = M3U.parse(url)
        let dir = url.deletingLastPathComponent()
        let name = url.deletingPathExtension().lastPathComponent
        let index = libraryIndex
        toast("Importing \(entries.count) entries…")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var tracks: [Track] = []
            var missing = 0
            for e in entries {
                if let path = M3U.filePath(for: e, relativeTo: dir) {
                    if let t = index[path] {
                        tracks.append(t)
                    } else if FileManager.default.fileExists(atPath: path) {
                        tracks.append(LocalMeta.read(URL(fileURLWithPath: path)))
                    } else {
                        missing += 1
                    }
                } else if let vid = YouTube.videoID(from: e.path) {
                    let sp = TitleParser.split(videoTitle: e.title ?? "", uploader: "")
                    tracks.append(Track.youtube(id: vid, title: sp.title, artist: sp.artist, duration: e.duration))
                } else {
                    missing += 1
                }
            }
            let found = tracks
            let lost = missing
            DispatchQueue.main.async {
                guard let self = self else { return }
                let pl = self.playlists.add(Playlist.newManual(name: name, tracks: found))
                self.navigate(.playlist(pl.id))
                self.toast(lost > 0 ? "Imported \(found.count) songs (\(lost) not found)" : "Imported \(found.count) songs")
            }
        }
    }

    // MARK: full screen

    /// The green button / ⌃⌘F: the whole app goes full screen, exactly as it looks in a window.
    @objc func toggleFullscreen() { window.toggleFullScreen(nil) }

    private var wantImmersive = false
    private var enteredFSForImmersive = false

    /// The Now Playing button / F: album art + lyrics (or just the art) over the whole screen, with edge glow.
    @objc func toggleImmersive() {
        if inFullscreen { closeImmersive() } else { openImmersive() }
    }

    private func openImmersive() {
        if window.styleMask.contains(.fullScreen) {
            showImmersive()
        } else {
            wantImmersive = true
            enteredFSForImmersive = true
            window.toggleFullScreen(nil)
        }
    }

    func closeImmersive() {
        hideImmersive()
        if enteredFSForImmersive {
            enteredFSForImmersive = false
            window.toggleFullScreen(nil)
        }
    }

    private func showImmersive() {
        if inFullscreen { return }
        inFullscreen = true
        fullscreen.frame = root.bounds
        root.addSubview(fullscreen)
        container.isHidden = true
        fullscreen.showTime(engine.currentTime, engine.duration)
        fullscreen.wake()
        refreshLyricsNow()
    }

    private func hideImmersive() {
        if !inFullscreen { return }
        inFullscreen = false
        fullscreen.setVisualizer(false, animated: false)
        fullscreen.stopIdleTimer()
        NSCursor.setHiddenUntilMouseMoves(false)
        fullscreen.removeFromSuperview()
        container.isHidden = false
        refreshLyricsNow()
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        if wantImmersive {
            wantImmersive = false
            showImmersive()
        }
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        enteredFSForImmersive = false
        hideImmersive()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        windowVisible = window.occlusionState.contains(.visible)
        if windowVisible { tick(engine.currentTime, engine.duration) }
    }

    // MARK: keyboard

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self = self, e.window === self.window else { return e }
            if self.window.firstResponder is NSText { return e }
            if !e.modifierFlags.intersection([.command, .control, .option]).isEmpty { return e }
            switch e.keyCode {
            case 49: self.engine.toggle(); return nil                                   // space
            case 123: self.engine.seek(self.engine.currentTime - 5); return nil         // left
            case 124: self.engine.seek(self.engine.currentTime + 5); return nil         // right
            default: break
            }
            switch (e.charactersIgnoringModifiers ?? "").lowercased() {
            case "f": self.toggleImmersive(); return nil
            case "n": self.engine.next(); return nil
            case "p": self.engine.previous(); return nil
            case "l": self.toggleLikeCurrent(); return nil
            case "/": self.focusSearchAction(); return nil
            case "s": self.toggleShuffle(); return nil
            case "r": self.cycleRepeat(); return nil
            case "[": self.lyricsEarlier(); return nil
            case "]": self.lyricsLater(); return nil
            default: return e
            }
        }
    }

    // MARK: media keys / Now Playing

    private func setupRemoteCommands() {
        let rc = MPRemoteCommandCenter.shared()
        rc.playCommand.addTarget { [weak self] _ in self?.engine.resume(); return .success }
        rc.pauseCommand.addTarget { [weak self] _ in self?.engine.pause(); return .success }
        rc.togglePlayPauseCommand.addTarget { [weak self] _ in self?.engine.toggle(); return .success }
        rc.nextTrackCommand.addTarget { [weak self] _ in self?.engine.next(); return .success }
        rc.previousTrackCommand.addTarget { [weak self] _ in self?.engine.previous(); return .success }
        rc.changePlaybackPositionCommand.addTarget { [weak self] event in
            if let ev = event as? MPChangePlaybackPositionCommandEvent { self?.engine.seek(ev.positionTime) }
            return .success
        }
    }

    private func updateNowPlayingInfo() {
        guard let t = engine.current, !t.title.isEmpty else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: t.title,
            MPMediaItemPropertyArtist: t.artist,
            MPMediaItemPropertyAlbumTitle: t.album,
            MPMediaItemPropertyPlaybackDuration: engine.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: engine.currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: engine.wantsPlay ? 1.0 : 0.0
        ]
        if let img = currentArt {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    // MARK: menus

    private func item(_ title: String, _ sel: Selector, _ key: String = "",
                      _ mods: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        it.keyEquivalentModifierMask = mods
        it.target = self
        return it
    }

    @objc private func focusSearchAction() {
        if inFullscreen {
            fullscreen.wake()
            fullscreen.searchBar.focus()
        } else {
            container.searchBar?.window?.makeFirstResponder(nil)
            mainBar.focus()
        }
    }
    @objc private func playPauseAction() { engine.toggle() }
    @objc private func nextAction() { engine.next() }
    @objc private func prevAction() { engine.previous() }
    @objc private func goHome() { navigate(.home) }
    @objc private func goNowPlaying() { navigate(.nowPlaying) }

    private func buildMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appItem.submenu = appMenu
        appMenu.addItem(withTitle: "About Lyric Player", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "Hide Lyric Player", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "Quit Lyric Player", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let fileItem = NSMenuItem()
        main.addItem(fileItem)
        let fileMenu = NSMenu(title: "File")
        fileItem.submenu = fileMenu
        fileMenu.addItem(item("New Playlist…", #selector(newPlaylist), "n"))
        fileMenu.addItem(item("New Smart Playlist…", #selector(newSmartPlaylist), "n", [.command, .option]))
        fileMenu.addItem(item("Import Playlist…", #selector(importPlaylist), "i"))
        fileMenu.addItem(NSMenuItem.separator())
        fileMenu.addItem(item("Add Folder…", #selector(addFolderAction), "o"))
        fileMenu.addItem(item("Add Files…", #selector(addFilesAction), "o", [.command, .shift]))
        fileMenu.addItem(item("Play YouTube Link…", #selector(openYouTubeLink), "l"))
        fileMenu.addItem(item("Search…", #selector(focusSearchAction), "f"))
        fileMenu.addItem(NSMenuItem.separator())
        // nil target: goes to the key window through the responder chain
        fileMenu.addItem(NSMenuItem(title: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))

        let editItem = NSMenuItem()
        main.addItem(editItem)
        let editMenu = NSMenu(title: "Edit")
        editItem.submenu = editMenu
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let playItem = NSMenuItem()
        main.addItem(playItem)
        let playMenu = NSMenu(title: "Playback")
        playItem.submenu = playMenu
        let pp = item("Play / Pause", #selector(playPauseAction))
        pp.keyEquivalent = ""   // Space is handled by the key monitor so it never breaks typing
        playMenu.addItem(pp)
        playMenu.addItem(item("Next", #selector(nextAction), String(UnicodeScalar(NSRightArrowFunctionKey)!), [.command]))
        playMenu.addItem(item("Previous", #selector(prevAction), String(UnicodeScalar(NSLeftArrowFunctionKey)!), [.command]))
        playMenu.addItem(NSMenuItem.separator())
        playMenu.addItem(item("Autoplay Similar Songs", #selector(toggleAutoSimilar)))
        playMenu.addItem(item("Shuffle Upcoming", #selector(shuffleUpcomingAction)))
        playMenu.addItem(item("Clear Upcoming", #selector(clearUpcomingAction)))
        playMenu.addItem(NSMenuItem.separator())
        playMenu.addItem(item("Lyrics Earlier", #selector(lyricsEarlier)))
        playMenu.addItem(item("Lyrics Later", #selector(lyricsLater)))
        playMenu.addItem(item("Search Lyrics…", #selector(findLyrics)))
        playMenu.addItem(NSMenuItem.separator())
        playMenu.addItem(item("Immersive Player (F)", #selector(toggleImmersive)))
        playMenu.addItem(item("Toggle Full Screen", #selector(toggleFullscreen), "f", [.command, .control]))

        let goItem = NSMenuItem()
        main.addItem(goItem)
        let goMenu = NSMenu(title: "Go")
        goItem.submenu = goMenu
        goMenu.addItem(item("Home", #selector(goHome), "1"))
        goMenu.addItem(item("Now Playing", #selector(goNowPlaying), "2"))

        let windowItem = NSMenuItem()
        main.addItem(windowItem)
        let windowMenu = NSMenu(title: "Window")
        windowItem.submenu = windowMenu
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = main
    }
}
