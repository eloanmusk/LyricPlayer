import Foundation
import AVFoundation

enum RepeatMode: Int { case off = 0, all = 1, one = 2 }

final class PlayerEngine: NSObject {
    let player = AVPlayer()
    private(set) var q: QueueData = QueueData.empty(name: "Main")
    private(set) var wantsPlay = false

    // All callbacks fire on the main thread.
    var onTrack: ((Track?) -> Void)?
    var onState: ((Bool) -> Void)?
    var onLoading: ((String?) -> Void)?
    var onError: ((String) -> Void)?
    var onQueue: (() -> Void)?
    var onTick: ((Double, Double) -> Void)?
    var onEvent: ((PlayEventKind, Track) -> Void)?
    /// Asked for more tracks when an auto-refilling taste station is running low.
    var onNeedMore: ((Mood, Set<String>, Int) -> [(Track, String)])?
    /// Asked when a plain queue is nearly empty: the app finds songs similar to `Track` and calls `appendPicks`.
    var onNeedSimilar: ((Track) -> Void)?
    var autoSimilar = true

    private var loadToken = 0
    private var timeObs: Any?
    private var itemObs: NSKeyValueObservation?
    private var endObs: NSObjectProtocol?

    // bookkeeping for taste events
    private var started = false
    private var didReport = false
    private var lastPos: Double = 0
    // YouTube tracks restored from disk are not resolved until the user presses play
    private var deferred = false
    private var pendingStart: Double = 0

    // Next-song preloading: the next track's stream is resolved and buffered on a silent second player while the
    // current one plays, so moving on does not wait for anything.
    private let warm = AVPlayer()
    private var preloaded: (id: String, item: AVPlayerItem, track: Track)?
    private var preloadingID: String?
    private var preloadToken = 0

    override init() {
        super.init()
        player.automaticallyWaitsToMinimizeStalling = true
        Prefetch.clearAll()
        warm.isMuted = true
        warm.volume = 0
        warm.automaticallyWaitsToMinimizeStalling = false
        // 10 Hz is plenty: lyric/seek animations are done by Core Animation on the GPU.
        timeObs = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] t in
            guard let self = self else { return }
            let s = t.seconds
            let v: Double = s.isFinite ? s : 0
            self.lastPos = v
            if v > 0.3 { self.started = true }
            self.onTick?(v, self.duration)
        }
        endObs = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] n in
            guard let self = self, (n.object as? AVPlayerItem) === self.player.currentItem else { return }
            self.next(auto: true)
        }
    }

    // MARK: state

    var current: Track? { return q.current }

    var duration: Double {
        if let d = player.currentItem?.duration.seconds, d.isFinite, d > 0 { return d }
        return current?.duration ?? 0
    }

    var currentTime: Double {
        let t = player.currentTime().seconds
        return t.isFinite ? t : 0
    }

    var shuffle: Bool {
        get { return q.shuffle }
        set {
            q.shuffle = newValue
            if newValue { q.shuffleUpcoming() }
            changed()
        }
    }

    var repeatMode: RepeatMode {
        get { return RepeatMode(rawValue: q.repeatMode) ?? .off }
        set {
            q.repeatMode = newValue.rawValue
            changed()
        }
    }

    func snapshot() -> QueueData { return q }

    func rename(_ name: String) {
        q.name = name
        changed()
    }

    private func changed() {
        onQueue?()
        preloadNext()
    }

    // MARK: starting things

    /// Starts a new source context. Explicit Up Next picks and history are kept.
    func playContext(_ tracks: [Track], start: Int, name: String, station: Mood? = nil,
                     shuffled: Bool? = nil, reasons: [String: String] = [:]) {
        if tracks.isEmpty { return }
        let s = min(max(start, 0), tracks.count - 1)
        let chosen = tracks[s]
        if let cur = current, cur == chosen {
            if currentTime > max(duration * 0.5, 3) { onEvent?(.replay, cur) }
            didReport = true
        } else {
            finishCurrent(natural: false)
        }
        q.setContext(tracks, start: s, name: name, shuffled: shuffled ?? q.shuffle, reasons: reasons)
        q.station = station?.rawValue
        startCurrent()
        changed()
    }

    /// Convenience: play `track` from inside `tracks` (or on its own).
    func play(_ track: Track, in tracks: [Track], name: String) {
        if let i = tracks.firstIndex(of: track) {
            playContext(tracks, start: i, name: name)
        } else {
            playContext([track], start: 0, name: name)
        }
    }

    func enqueue(_ ts: [Track]) {
        if ts.isEmpty { return }
        let had = current != nil
        q.addToQueue(ts)
        if !had { startCurrent() }
        changed()
    }

    func playNext(_ ts: [Track]) {
        if ts.isEmpty { return }
        let had = current != nil
        q.playNext(ts)
        if !had { startCurrent() }
        changed()
    }

    func insertUpcoming(_ ts: [Track], at dest: Int) {
        if ts.isEmpty { return }
        let had = current != nil
        q.insertUpcoming(ts, at: dest)
        if !had { startCurrent() }
        changed()
    }

    func jump(to idx: Int) {
        guard idx >= 0 && idx < q.items.count else { return }
        if idx == q.pos {
            seek(0)
            resume()
            return
        }
        finishCurrent(natural: false)
        q.pos = idx
        startCurrent()
        changed()
    }

    // MARK: queue editing

    func removeUpcoming(_ idx: [Int]) {
        q.removeUpcoming(idx)
        changed()
    }

    func moveUpcoming(_ idx: [Int], to dest: Int) {
        q.moveUpcoming(idx, to: dest)
        changed()
    }

    func clearUpcoming() {
        q.clearUpcoming()
        q.station = nil
        changed()
    }

    func shuffleUpcoming() {
        q.shuffleUpcoming()
        changed()
    }

    /// Swaps in another queue (Work / Chill / …). The new queue is loaded paused at its saved position.
    func loadQueue(_ d: QueueData, position: Double, autoplay: Bool) {
        didReport = true                         // leaving because of a queue switch is not a "skip"
        loadToken += 1
        q = d
        if q.current != nil {
            startCurrent(autoplay: autoplay, at: position)
        } else {
            wantsPlay = false
            started = false
            deferred = false
            player.pause()
            player.replaceCurrentItem(with: nil)
            onState?(false)
            onTrack?(nil)
        }
        changed()
    }

    // MARK: transport

    func resume() {
        if current == nil { return }
        wantsPlay = true
        if deferred && player.currentItem == nil {
            startCurrent(autoplay: true, at: pendingStart)
            return
        }
        if player.currentItem != nil {
            let d = duration
            if d > 1 && currentTime >= d - 0.5 {
                didReport = false
                started = false
                seek(0)
            }
            player.play()
        }
        onState?(true)
    }

    func pause() {
        wantsPlay = false
        player.pause()
        onState?(false)
    }

    func toggle() {
        if current == nil { return }
        if wantsPlay { pause() } else { resume() }
    }

    func seek(_ s: Double) {
        let t = CMTime(seconds: max(s, 0), preferredTimescale: 600)
        player.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func seek(fraction f: Double) {
        let d = duration
        if d > 0 { seek(d * min(max(f, 0), 1)) }
    }

    func next(auto: Bool = false) {
        if q.items.isEmpty { return }
        if auto && repeatMode == .one, let c = current {
            finishCurrent(natural: true)
            onEvent?(.replay, c)
            didReport = false
            started = false
            lastPos = 0
            seek(0)
            if wantsPlay { player.play() }
            return
        }
        finishCurrent(natural: auto)
        refillIfNeeded()
        if q.pos + 1 >= q.items.count {
            var wrapped = false
            if repeatMode == .all && q.station == nil { wrapped = q.rewrap() }
            if !wrapped {
                pause()
                seek(0)
                changed()
                return
            }
        }
        q.pos += 1
        startCurrent()
        changed()
    }

    func previous() {
        if q.items.isEmpty { return }
        if currentTime > 3 {
            if duration > 0 && currentTime > duration * 0.5, let c = current { onEvent?(.replay, c) }
            didReport = false
            started = false
            seek(0)
            return
        }
        finishCurrent(natural: false)
        if q.pos > 0 { q.pos -= 1 }
        startCurrent()
        changed()
    }

    // MARK: taste events

    private func finishCurrent(natural: Bool) {
        guard let t = current, !didReport else { return }
        didReport = true
        if natural {
            onEvent?(.completed, t)
            return
        }
        if !started { return }
        let pos = max(lastPos, currentTime)
        let dur = duration
        let early: Double = dur > 0 ? min(30.0, dur * 0.3) : 30.0
        if pos < early {
            onEvent?(.earlySkip, t)
        } else if dur > 0 && pos > dur * 0.85 {
            onEvent?(.completed, t)
        } else {
            onEvent?(.partial, t)
        }
    }

    func appendPicks(_ picks: [(Track, String)]) {
        if picks.isEmpty { return }
        q.append(picks: picks)
        changed()
    }

    private func refillIfNeeded() {
        if q.station == nil {
            if autoSimilar && repeatMode == .off && q.upcomingCount < 3, let cur = q.current { onNeedSimilar?(cur) }
            return
        }
        guard let raw = q.station, let mood = Mood(rawValue: raw), let provider = onNeedMore else { return }
        if q.upcomingCount >= 8 { return }
        var exclude = Set<String>()
        for it in q.items.suffix(150) { exclude.insert(it.track.id) }
        let picks = provider(mood, exclude, 20)
        if picks.isEmpty { return }
        q.append(picks: picks)
    }

    // MARK: loading

    private func startCurrent(autoplay: Bool = true, at startPos: Double = 0) {
        guard let track = q.current else { return }
        loadToken += 1
        let token = loadToken
        wantsPlay = autoplay
        started = false
        didReport = false
        deferred = false
        lastPos = 0
        itemObs = nil

        if autoplay, startPos < 1, let p = preloaded, p.id == track.id, p.item.status != .failed, p.item.asset.isPlayable {
            // already resolved and downloaded/buffered: start the sound first, update the screen after
            warm.replaceCurrentItem(with: nil)
            preloaded = nil
            // never hand an item from one AVPlayer to another (AVFoundation can throw): wrap the same asset again
            let fresh = AVPlayerItem(asset: p.item.asset)
            var shown = track
            if p.track.title != track.title || p.track.artist != track.artist || p.track.duration != track.duration {
                q.update(track: p.track)
                shown = p.track
            }
            attach(fresh, startAt: 0)
            onState?(true)
            onTrack?(shown)
            refillIfNeeded()
            return
        }

        player.pause()
        player.replaceCurrentItem(with: nil)
        onState?(autoplay)
        onTrack?(track)
        refillIfNeeded()

        switch track.kind {
        case .local:
            guard let url = track.fileURL else { return }
            attach(AVPlayerItem(url: url), startAt: startPos)
        case .youtube:
            if !autoplay {
                deferred = true
                pendingStart = startPos
                return
            }
            onLoading?("Loading stream…")
            YouTube.resolve(videoID: track.id) { [weak self] result in
                guard let self = self, token == self.loadToken else { return }
                self.onLoading?(nil)
                switch result {
                case .success(let r):
                    var t = track
                    if t.title.isEmpty { t.title = r.track.title }
                    if t.artist.isEmpty { t.artist = r.track.artist }
                    if t.duration <= 0 { t.duration = r.track.duration }
                    self.q.update(track: t)
                    self.onTrack?(t)
                    self.changed()
                    let asset = AVURLAsset(url: r.url, options: ["AVURLAssetHTTPHeaderFieldsKey": r.headers])
                    self.attach(AVPlayerItem(asset: asset), startAt: startPos)
                case .failure(let e):
                    self.wantsPlay = false
                    self.onState?(false)
                    self.onError?(e.message)
                }
            }
        }
    }

    // MARK: preloading

    private func nextInLine() -> Track? {
        if repeatMode == .one { return nil }
        let i = q.pos + 1
        if i < q.items.count { return q.items[i].track }
        if repeatMode == .all && q.station == nil && q.items.count > 1 { return q.items.first?.track }
        return nil
    }

    private func dropPreload() {
        preloadToken += 1
        preloadingID = nil
        preloaded = nil
        warm.replaceCurrentItem(with: nil)
    }

    /// Resolves and buffers the song that comes next. Safe to call as often as you like.
    func preloadNext() {
        guard wantsPlay, let cur = player.currentItem, cur.status == .readyToPlay else { return }
        guard let t = nextInLine() else {
            if preloaded != nil || preloadingID != nil { dropPreload() }
            return
        }
        if let p = preloaded, p.id == t.id { return }
        if preloadingID == t.id { return }
        if preloaded != nil || preloadingID != nil { dropPreload() }
        preloadingID = t.id
        let token = preloadToken

        func finish(_ item: AVPlayerItem, _ track: Track) {
            guard token == preloadToken else { return }
            preloadingID = nil
            item.preferredForwardBufferDuration = 20
            warm.replaceCurrentItem(with: item)
            preloaded = (t.id, item, track)
        }

        switch t.kind {
        case .local:
            guard let url = t.fileURL else { preloadingID = nil; return }
            let asset = AVURLAsset(url: url)
            asset.loadValuesAsynchronously(forKeys: ["playable"]) { [weak self] in
                DispatchQueue.main.async {
                    guard let self = self, token == self.preloadToken else { return }
                    finish(AVPlayerItem(asset: asset), t)
                }
            }
        case .youtube:
            YouTube.resolve(videoID: t.id) { [weak self] result in
                guard let self = self, token == self.preloadToken else { return }
                switch result {
                case .success(let r):
                    var nt = t
                    if nt.title.isEmpty { nt.title = r.track.title }
                    if nt.artist.isEmpty { nt.artist = r.track.artist }
                    if nt.duration <= 0 { nt.duration = r.track.duration }
                    let asset = AVURLAsset(url: r.url, options: ["AVURLAssetHTTPHeaderFieldsKey": r.headers])
                    finish(AVPlayerItem(asset: asset), nt)
                    // the real fix for buffering: fetch the whole song to disk and play that instead
                    Prefetch.fetch(id: t.id, url: r.url, headers: r.headers,
                                   isCancelled: { [weak self] in self?.preloadToken != token }) { [weak self] file in
                        guard let self = self, token == self.preloadToken, let file = file else { return }
                        let local = AVURLAsset(url: file)
                        local.loadValuesAsynchronously(forKeys: ["playable"]) {
                            DispatchQueue.main.async {
                                guard token == self.preloadToken, local.isPlayable,
                                      let p = self.preloaded, p.id == t.id else { return }
                                let item = AVPlayerItem(asset: local)
                                self.warm.replaceCurrentItem(with: item)
                                self.preloaded = (t.id, item, p.track)
                            }
                        }
                    }
                case .failure:
                    self.preloadingID = nil     // it will simply be resolved normally when its turn comes
                }
            }
        }
    }

    private(set) var tapEnabled = false

    /// Only while the visualizer is open: lets it read the bass level of what is playing.
    func setAudioTap(_ on: Bool) {
        tapEnabled = on
        guard let item = player.currentItem else { return }
        if on { AudioTap.install(on: item) } else { AudioTap.remove(from: item) }
    }

    private func attach(_ item: AVPlayerItem, startAt: Double) {
        if tapEnabled { AudioTap.install(on: item) }
        itemObs = item.observe(\.status, options: [.initial, .new]) { [weak self] it, _ in
            if it.status == .failed {
                let msg = it.error?.localizedDescription ?? "unknown error"
                DispatchQueue.main.async { self?.onError?("This track can't be played (" + msg + ").") }
            } else if it.status == .readyToPlay {
                DispatchQueue.main.async { self?.preloadNext() }
            }
        }
        player.replaceCurrentItem(with: item)
        if startAt > 1 { seek(startAt) }
        if wantsPlay { player.play() }
    }
}
