import Foundation
import AVFoundation

// MARK: - Time-of-day context

enum DayPart {
    /// 0 morning, 1 afternoon, 2 evening, 3 late night
    static func bucket(_ d: Date = Date()) -> Int {
        let h = Calendar.current.component(.hour, from: d)
        switch h {
        case 5..<11: return 0
        case 11..<17: return 1
        case 17..<22: return 2
        default: return 3
        }
    }
    static let names = ["morning", "afternoon", "evening", "late-night"]
    static let phrases = ["in the morning", "in the afternoon", "in the evening", "late at night"]

    static func greeting(_ d: Date = Date()) -> String {
        switch bucket(d) {
        case 0: return "Good morning"
        case 1: return "Good afternoon"
        case 2: return "Good evening"
        default: return "Still up?"
        }
    }

    static func ago(_ ts: Double, now: Double) -> String {
        let s = max(now - ts, 0)
        if s < 90 { return "just now" }
        if s < 3600 { return "\(Int(s / 60))m ago" }
        if s < 86400 { return "\(Int(s / 3600))h ago" }
        if s < 86400 * 45 { return "\(Int(s / 86400))d ago" }
        if s < 86400 * 365 { return "\(Int(s / (86400 * 30)))mo ago" }
        return "\(Int(s / (86400 * 365)))y ago"
    }
}

// MARK: - Stored behaviour

enum PlayEventKind { case completed, partial, earlySkip, replay, liked, unliked }

struct TrackStats: Codable {
    var plays = 0
    var completions = 0
    var skips = 0
    var replays = 0
    var lastPlayed: Double = 0
    var lastSkipped: Double = 0
    var skipStreak = 0
    var cooldownUntil: Double = 0
    var bucketPlays = [0, 0, 0, 0]
}

struct Affinity: Codable {
    var all: Double = 0
    var ctx: [Double] = [0, 0, 0, 0]
    var t: Double = 0
}

struct TrackFeatures: Codable {
    var bpm: Double        // 0 = could not be analysed
    var energy: Double     // 0...1
    var bright: Double     // 0...1
    var dyn: Double        // 0...1
}

/// Value-type copy of everything the ranking code needs, so it can run on a background queue.
struct StatsSnapshot {
    var stats: [String: TrackStats]
    var affinity: [String: Affinity]
    var features: [String: TrackFeatures]
    var liked: Set<String>

    static let halfLife: Double = 90.0 * 86400.0

    func stat(_ id: String) -> TrackStats { return stats[id] ?? TrackStats() }

    /// Decayed affinity, weighted toward the current time-of-day bucket.
    func aff(_ key: String, bucket: Int, now: Double) -> Double {
        guard let a = affinity[key] else { return 0 }
        let f = pow(0.5, max(now - a.t, 0) / StatsSnapshot.halfLife)
        return (a.all * 0.6 + a.ctx[bucket] * 1.2) * f
    }

    func affAll(_ key: String, now: Double) -> Double {
        guard let a = affinity[key] else { return 0 }
        return a.all * pow(0.5, max(now - a.t, 0) / StatsSnapshot.halfLife)
    }
}

final class StatsStore {
    static let shared = StatsStore()

    var stats: [String: TrackStats] = [:]
    var affinity: [String: Affinity] = [:]
    var features: [String: TrackFeatures] = [:]

    private var statsDirty = false
    private var featDirty = false
    private var saveScheduled = false
    private let ioQueue = DispatchQueue(label: "lp.statsio", qos: .utility)

    private struct StatsFile: Codable {
        var stats: [String: TrackStats]
        var affinity: [String: Affinity]
    }

    private var statsURL: URL { return Paths.support.appendingPathComponent("stats.json") }
    private var featURL: URL { return Paths.support.appendingPathComponent("features.json") }

    init() {
        if let d = try? Data(contentsOf: statsURL), let f = try? JSONDecoder().decode(StatsFile.self, from: d) {
            stats = f.stats
            affinity = f.affinity
        }
        if let d = try? Data(contentsOf: featURL), let f = try? JSONDecoder().decode([String: TrackFeatures].self, from: d) {
            features = f
        }
    }

    func snapshot(liked: Set<String>) -> StatsSnapshot {
        return StatsSnapshot(stats: stats, affinity: affinity, features: features, liked: liked)
    }

    func setFeatures(_ id: String, _ f: TrackFeatures) {
        features[id] = f
        featDirty = true
        scheduleSave()
    }

    private func bump(_ key: String, _ w: Double, _ bucket: Int, _ ts: Double) {
        if w == 0 { return }
        var a = affinity[key] ?? Affinity()
        if a.t > 0 {
            let f = pow(0.5, max(ts - a.t, 0) / StatsSnapshot.halfLife)
            a.all *= f
            for i in 0..<4 { a.ctx[i] *= f }
        }
        a.all = min(max(a.all + w, -8), 20)
        a.ctx[bucket] = min(max(a.ctx[bucket] + w, -8), 20)
        a.t = ts
        affinity[key] = a
    }

    /// Central place where behaviour turns into taste.
    func record(_ kind: PlayEventKind, track t: Track, now: Date = Date()) {
        let ts = now.timeIntervalSince1970
        let b = DayPart.bucket(now)
        var s = stats[t.id] ?? TrackStats()
        var tw = 0.0
        var aw = 0.0
        var gw = 0.0
        switch kind {
        case .completed:
            s.plays += 1
            s.completions += 1
            s.lastPlayed = ts
            s.skipStreak = 0
            s.bucketPlays[b] += 1
            s.cooldownUntil = max(s.cooldownUntil, ts + 4 * 3600)       // keep stations fresh
            tw = 1.0
            aw = 0.4
            gw = 0.25
        case .partial:
            s.plays += 1
            s.lastPlayed = ts
            s.bucketPlays[b] += 1
            s.cooldownUntil = max(s.cooldownUntil, ts + 2 * 3600)
            tw = 0.1
            aw = 0.03
        case .earlySkip:
            s.skips += 1
            s.lastSkipped = ts
            s.skipStreak += 1
            // 0.5d, 1d, 2d, 4d ... capped at a week
            let days = min(7.0, 0.5 * pow(2.0, Double(s.skipStreak - 1)))
            s.cooldownUntil = max(s.cooldownUntil, ts + days * 86400)
            tw = -1.5
            aw = -0.35
            gw = -0.2
        case .replay:
            s.replays += 1
            tw = 1.5
            aw = 0.5
            gw = 0.3
        case .liked:
            tw = 3
            aw = 1.0
            gw = 0.6
        case .unliked:
            tw = -3
            aw = -1.0
            gw = -0.6
        }
        stats[t.id] = s
        bump("t:" + t.id, tw, b, ts)
        let artist = t.artist.lowercased()
        if !artist.isEmpty { bump("a:" + artist, aw, b, ts) }
        let genre = (t.genre ?? "").lowercased()
        if !genre.isEmpty { bump("g:" + genre, gw, b, ts) }
        statsDirty = true
        scheduleSave()
    }

    private func scheduleSave() {
        if saveScheduled { return }
        saveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.flush() }
    }

    func flush(sync: Bool = false) {
        saveScheduled = false
        if statsDirty {
            statsDirty = false
            let file = StatsFile(stats: stats, affinity: affinity)
            let url = statsURL
            let work: () -> Void = {
                if let d = try? JSONEncoder().encode(file) { try? d.write(to: url, options: .atomic) }
            }
            if sync { work() } else { ioQueue.async(execute: work) }
        }
        if featDirty {
            featDirty = false
            let feats = features
            let url = featURL
            let work: () -> Void = {
                if let d = try? JSONEncoder().encode(feats) { try? d.write(to: url, options: .atomic) }
            }
            if sync { work() } else { ioQueue.async(execute: work) }
        }
    }
}

// MARK: - Moods

enum Mood: String {
    case taste, chill, energize, lateNight, discover

    var title: String {
        switch self {
        case .taste: return "Your Mix"
        case .chill: return "Chill"
        case .energize: return "Energize"
        case .lateNight: return "Late Night"
        case .discover: return "Discover"
        }
    }

    var symbol: String {
        switch self {
        case .taste: return "sparkles"
        case .chill: return "leaf.fill"
        case .energize: return "bolt.fill"
        case .lateNight: return "moon.stars.fill"
        case .discover: return "globe"
        }
    }

    /// The mood a given time of day quietly favours.
    static func auto(bucket: Int) -> Mood {
        switch bucket {
        case 0: return .energize
        case 3: return .lateNight
        default: return .taste
        }
    }
}

// MARK: - Ranking output

struct Pick {
    let track: Track
    let score: Double
    let reason: String
    let cooling: Bool
}

struct Card {
    let track: Track          // used for artwork + playback start
    let title: String
    let subtitle: String
    let reason: String
    let playList: [Track]?    // non-nil = clicking plays this list (artist cards)
}

struct Shelf {
    let id: String
    let title: String
    let cards: [Card]
    let playAll: [Track]
}

// MARK: - Taste station

enum TasteEngine {
    static func moodFit(_ f: TrackFeatures, _ mood: Mood) -> Double {
        let bpmN = (f.bpm - 60.0) / 120.0
        switch mood {
        case .chill:
            return (0.5 - f.energy) * 1.6 + (0.45 - bpmN) * 0.8
        case .energize:
            return (f.energy - 0.45) * 1.6 + (bpmN - 0.45) * 0.8
        case .lateNight:
            return (0.45 - f.energy) * 1.2 + (0.4 - bpmN) - f.bright * 0.3
        case .taste, .discover:
            return 0
        }
    }

    static func scoreTrack(_ t: Track, _ snap: StatsSnapshot, mood: Mood, now: Date) -> (score: Double, reason: String) {
        let ts = now.timeIntervalSince1970
        let b = DayPart.bucket(now)
        let st = snap.stat(t.id)
        let artistKey = t.artist.lowercased()
        let genre = t.genre ?? ""
        let genreKey = genre.lowercased()

        let ta = snap.aff("t:" + t.id, bucket: b, now: ts)
        let aa = artistKey.isEmpty ? 0.0 : snap.aff("a:" + artistKey, bucket: b, now: ts)
        let ga = genreKey.isEmpty ? 0.0 : snap.aff("g:" + genreKey, bucket: b, now: ts)

        var fit = 0.0
        if let f = snap.features[t.id], f.bpm > 0 {
            // "Your Mix" quietly leans on the time of day: livelier mornings, softer nights.
            let m: Mood = (mood == .taste) ? Mood.auto(bucket: b) : mood
            fit = moodFit(f, m) * (mood == .taste ? 0.6 : 1.0)
        }

        var s = ta + aa * 0.6 + ga * 0.4 + fit * 1.2
        if mood == .discover {
            s = (aa + ga) * 0.3 + (st.plays == 0 ? 2.0 : -1.0) + fit
        } else if st.plays == 0 {
            s += 0.35
        }
        if snap.liked.contains(t.id) { s += 0.8 }
        if st.skipStreak >= 2 { s -= 1.0 }

        var reason = "In your \(DayPart.names[b]) rotation"
        if mood == .discover {
            reason = st.plays == 0 ? "New to you" : "Rarely played"
        } else if fit > 0.55 && mood != .taste {
            reason = "Fits your \(mood.title.lowercased()) mood"
        } else if aa > 0.8 && !t.artist.isEmpty && aa >= ga {
            reason = "Because you finish \(t.artist)"
        } else if ga > 0.8 && !genre.isEmpty {
            reason = "You like \(genre) \(DayPart.phrases[b])"
        } else if ta > 1.0 {
            reason = "You keep coming back to this"
        } else if st.plays == 0 {
            reason = "New to you"
        } else if fit > 0.5 {
            reason = "Suits your \(DayPart.names[b]) listening"
        }
        return (s, reason)
    }

    /// Ranked, de-duplicated, cooldown-aware batch of tracks.
    static func mix(library: [Track], snap: StatsSnapshot, mood: Mood, count: Int,
                    excluding: Set<String>, now: Date = Date()) -> [Pick] {
        let ts = now.timeIntervalSince1970
        var cands: [Pick] = []
        cands.reserveCapacity(library.count)
        for t in library where !excluding.contains(t.id) {
            let r = scoreTrack(t, snap, mood: mood, now: now)
            let jitter = Double.random(in: -0.4...0.4)
            let cooling = snap.stat(t.id).cooldownUntil > ts
            cands.append(Pick(track: t, score: r.score + jitter, reason: r.reason, cooling: cooling))
        }
        cands.sort { $0.score > $1.score }

        var pool: [Pick] = cands.filter { !$0.cooling }
        if pool.count < count { pool.append(contentsOf: cands.filter { $0.cooling }) }

        var out: [Pick] = []
        var perArtist: [String: Int] = [:]
        var rest: [Pick] = Array(pool.prefix(max(count * 8, 60)))
        while out.count < count && !rest.isEmpty {
            let lastArtist: String = out.last?.track.artist.lowercased() ?? ""
            var pickIdx: Int? = rest.firstIndex(where: { c in
                let a = c.track.artist.lowercased()
                return (a.isEmpty || a != lastArtist) && (perArtist[a] ?? 0) < 3
            })
            if pickIdx == nil { pickIdx = rest.indices.first }
            guard let i = pickIdx else { break }
            let p = rest.remove(at: i)
            out.append(p)
            let key = p.track.artist.lowercased()
            perArtist[key] = (perArtist[key] ?? 0) + 1
        }
        return out
    }
}

// MARK: - Recommendations

enum Recommender {
    static func featureDistance(_ a: TrackFeatures, _ b: TrackFeatures) -> Double {
        let db = (a.bpm - b.bpm) / 120.0
        let de = a.energy - b.energy
        let dr = a.bright - b.bright
        let dd = a.dyn - b.dyn
        let sum = db * db + de * de + 0.5 * dr * dr + 0.3 * dd * dd
        return sum.squareRoot()
    }

    static func similarity(seed a: Track, candidate b: Track, _ snap: StatsSnapshot) -> (score: Double, reason: String) {
        var s = 0.0
        var reason = ""
        if !a.artist.isEmpty && a.artist.lowercased() == b.artist.lowercased() {
            s += 3
            reason = "Same artist as \(a.title)"
        }
        let seedGenre: String = (a.genre ?? "").lowercased()
        let candGenre: String = (b.genre ?? "").lowercased()
        if !seedGenre.isEmpty && seedGenre == candGenre {
            s += 2
            if reason.isEmpty { reason = "More \(a.genre ?? "")" }
        }
        if let ya = a.year, let yb = b.year {
            let d = abs(ya - yb)
            if d <= 3 {
                s += 1.2
                if reason.isEmpty { reason = "From the \(yb / 10 * 10)s, like \(a.title)" }
            } else if d <= 8 {
                s += 0.6
            }
        }
        if let fa = snap.features[a.id], let fb = snap.features[b.id], fa.bpm > 0, fb.bpm > 0 {
            let sim = max(0.0, 1.5 - featureDistance(fa, fb) * 2.5)
            s += sim
            if sim > 0.9 && reason.isEmpty { reason = "Similar tempo & energy" }
        }
        let plays = snap.stat(b.id).plays
        s += min(0.6, log(1.0 + Double(plays)) * 0.2)
        return (s, reason)
    }

    static func similarTracks(seed: Track, library: [Track], snap: StatsSnapshot, limit: Int) -> [Pick] {
        var out: [Pick] = []
        for t in library where t.id != seed.id {
            let r = similarity(seed: seed, candidate: t, snap)
            if r.score < 1.0 || r.reason.isEmpty { continue }
            out.append(Pick(track: t, score: r.score, reason: r.reason, cooling: false))
        }
        out.sort { $0.score > $1.score }
        return Array(out.prefix(limit))
    }

    private static func genreSet(_ list: [Track]) -> Set<String> {
        var g = Set<String>()
        for t in list {
            let x = (t.genre ?? "").lowercased()
            if !x.isEmpty { g.insert(x) }
        }
        return g
    }

    private static func centroid(_ list: [Track], _ snap: StatsSnapshot) -> TrackFeatures? {
        var n = 0.0, b = 0.0, e = 0.0, r = 0.0, d = 0.0
        for t in list {
            if let f = snap.features[t.id], f.bpm > 0 {
                n += 1
                b += f.bpm
                e += f.energy
                r += f.bright
                d += f.dyn
            }
        }
        if n == 0 { return nil }
        return TrackFeatures(bpm: b / n, energy: e / n, bright: r / n, dyn: d / n)
    }

    static func similarArtists(seed: Track, library: [Track], snap: StatsSnapshot, limit: Int) -> [Card] {
        let seedArtist = seed.artist.lowercased()
        if seedArtist.isEmpty { return [] }
        var groups: [String: [Track]] = [:]
        for t in library where !t.artist.isEmpty {
            groups[t.artist.lowercased(), default: []].append(t)
        }
        guard let seedTracks = groups[seedArtist] else { return [] }
        let seedGenres = genreSet(seedTracks)
        let seedCentroid = centroid(seedTracks, snap)
        let now = Date().timeIntervalSince1970

        struct Scored {
            var score: Double
            var name: String
            var reason: String
            var tracks: [Track]
        }
        var scored: [Scored] = []
        for (key, list) in groups where key != seedArtist {
            var s = 0.0
            var reason = ""
            let shared = genreSet(list).intersection(seedGenres)
            if !shared.isEmpty {
                s += 1.5 * Double(shared.count)
                let g: String = shared.sorted().first ?? ""
                reason = "Shares \(g) with \(seed.artist)"
            }
            if let a = seedCentroid, let b = centroid(list, snap) {
                let sim = max(0.0, 1.2 - featureDistance(a, b) * 2.0)
                s += sim
                if reason.isEmpty && sim > 0.7 { reason = "Sounds a lot like \(seed.artist)" }
            }
            if reason.isEmpty { continue }
            s += log(1.0 + Double(list.count)) * 0.2 + snap.affAll("a:" + key, now: now) * 0.3
            let ordered = list.sorted { snap.stat($0.id).plays > snap.stat($1.id).plays }
            scored.append(Scored(score: s, name: list[0].artist, reason: reason, tracks: ordered))
        }
        scored.sort { $0.score > $1.score }
        var cards: [Card] = []
        for item in scored.prefix(limit) {
            cards.append(Card(track: item.tracks[0], title: item.name, subtitle: "\(item.tracks.count) songs",
                              reason: item.reason, playList: item.tracks))
        }
        return cards
    }

    static func forgottenGems(library: [Track], snap: StatsSnapshot, now: Date, limit: Int) -> [Pick] {
        let ts = now.timeIntervalSince1970
        let year = Calendar.current.component(.year, from: now)
        var out: [Pick] = []
        for t in library {
            let st = snap.stat(t.id)
            let liked = snap.liked.contains(t.id)
            let ta = snap.affAll("t:" + t.id, now: ts)
            guard st.completions >= 2 || liked || ta > 1.0 else { continue }
            let days: Double = st.lastPlayed == 0 ? 9999.0 : (ts - st.lastPlayed) / 86400.0
            guard days >= 45 else { continue }
            if st.skipStreak >= 2 { continue }
            var reason: String
            if st.lastPlayed == 0 {
                reason = "You liked this"
            } else {
                let y = Calendar.current.component(.year, from: Date(timeIntervalSince1970: st.lastPlayed))
                if y < year {
                    reason = "From your \(y) rotation"
                } else {
                    reason = "Last played \(DayPart.ago(st.lastPlayed, now: ts))"
                }
            }
            let score = max(ta, 0.0) + 0.3 * Double(st.completions) + (liked ? 2.0 : 0.0) + min(log(1.0 + days), 6.0) * 0.2
            out.append(Pick(track: t, score: score, reason: reason, cooling: false))
        }
        out.sort { $0.score > $1.score }
        return Array(out.prefix(limit))
    }

    static func risingRotation(library: [Track], snap: StatsSnapshot, now: Date, limit: Int) -> [Pick] {
        let ts = now.timeIntervalSince1970
        var out: [Pick] = []
        for t in library {
            guard let added = t.added, ts - added < 60 * 86400 else { continue }
            let st = snap.stat(t.id)
            guard st.plays >= 1 else { continue }
            let rate = Double(st.completions) / Double(st.plays)
            guard rate >= 0.6 else { continue }
            let reason = "New · you finished \(st.completions) of \(st.plays) plays"
            out.append(Pick(track: t, score: rate + 0.15 * Double(st.plays), reason: reason, cooling: false))
        }
        out.sort { $0.score > $1.score }
        return Array(out.prefix(limit))
    }

    static func recentlyAdded(library: [Track], now: Date, limit: Int) -> [Pick] {
        let ts = now.timeIntervalSince1970
        let sorted = library.filter { $0.added != nil }.sorted { ($0.added ?? 0) > ($1.added ?? 0) }
        var out: [Pick] = []
        for t in sorted.prefix(limit) {
            let days = Int((ts - (t.added ?? ts)) / 86400)
            let reason: String = days <= 0 ? "Added today" : (days == 1 ? "Added yesterday" : "Added \(days) days ago")
            out.append(Pick(track: t, score: 0, reason: reason, cooling: false))
        }
        return out
    }
}

// MARK: - Home shelves

enum HomeModel {
    private static func cards(_ picks: [Pick]) -> [Card] {
        var out: [Card] = []
        for p in picks {
            out.append(Card(track: p.track, title: p.track.title, subtitle: p.track.artist, reason: p.reason, playList: nil))
        }
        return out
    }

    static func build(library: [Track], recent: [Track], seed: Track?, snap: StatsSnapshot, now: Date) -> [Shelf] {
        var shelves: [Shelf] = []
        let ts = now.timeIntervalSince1970

        // Jump Back In
        var seen = Set<String>()
        var jump: [Pick] = []
        for t in recent where seen.insert(t.id).inserted {
            let last = snap.stat(t.id).lastPlayed
            let reason: String = last > 0 ? "Played \(DayPart.ago(last, now: ts))" : "Played recently"
            jump.append(Pick(track: t, score: 0, reason: reason, cooling: false))
            if jump.count >= 20 { break }
        }
        if !jump.isEmpty {
            shelves.append(Shelf(id: "jump", title: "Jump Back In", cards: cards(jump), playAll: jump.map { $0.track }))
        }

        // Made for Your Taste
        if !library.isEmpty {
            let mix = TasteEngine.mix(library: library, snap: snap, mood: .taste, count: 20, excluding: [], now: now)
            if !mix.isEmpty {
                shelves.append(Shelf(id: "taste", title: "Made for Your Taste", cards: cards(mix), playAll: mix.map { $0.track }))
            }
        }

        // Forgotten Favorites
        let gems = Recommender.forgottenGems(library: library, snap: snap, now: now, limit: 20)
        if !gems.isEmpty {
            shelves.append(Shelf(id: "gems", title: "Forgotten Favorites", cards: cards(gems), playAll: gems.map { $0.track }))
        }

        // Rising Rotation
        let rising = Recommender.risingRotation(library: library, snap: snap, now: now, limit: 20)
        if !rising.isEmpty {
            shelves.append(Shelf(id: "rising", title: "Rising Rotation", cards: cards(rising), playAll: rising.map { $0.track }))
        }

        // Recently Added
        let added = Recommender.recentlyAdded(library: library, now: now, limit: 20)
        if !added.isEmpty {
            shelves.append(Shelf(id: "added", title: "Recently Added", cards: cards(added), playAll: added.map { $0.track }))
        }

        // Similar tracks / artists for whatever you played last
        if let s = seed, s.kind == .local, !s.title.isEmpty {
            let sim = Recommender.similarTracks(seed: s, library: library, snap: snap, limit: 20)
            if !sim.isEmpty {
                shelves.append(Shelf(id: "similar", title: "More like \(s.title)", cards: cards(sim), playAll: sim.map { $0.track }))
            }
            let artists = Recommender.similarArtists(seed: s, library: library, snap: snap, limit: 15)
            if !artists.isEmpty {
                var all: [Track] = []
                for a in artists { all.append(contentsOf: a.playList ?? []) }
                shelves.append(Shelf(id: "artists", title: "Artists like \(s.artist)", cards: artists, playAll: all))
            }
        }
        return shelves
    }
}

// MARK: - Audio feature extraction (tempo / energy / brightness)

enum FeatureExtractor {
    /// Decodes ~40 s from the middle of the song at 8 kHz mono and derives a tiny feature vector.
    static func analyze(url: URL) -> TrackFeatures? {
        let asset = AVURLAsset(url: url)
        guard let track = asset.tracks(withMediaType: .audio).first,
              let reader = try? AVAssetReader(asset: asset) else { return nil }
        let dur = CMTimeGetSeconds(asset.duration)
        guard dur.isFinite, dur > 20 else { return nil }
        let len = min(40.0, dur - 5.0)
        let start = max(0.0, min(dur * 0.3, dur - len - 1.0))
        reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                       duration: CMTime(seconds: len, preferredTimescale: 600))
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVNumberOfChannelsKey: 1,
            AVSampleRateKey: 8000
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        reader.add(output)
        guard reader.startReading() else { return nil }

        let hop = 80                                   // 10 ms frames
        var rms: [Float] = []
        var acc: Float = 0
        var cnt = 0
        var zc = 0
        var total = 0
        var prevPositive = true
        while let buf = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buf) else { continue }
            let n = CMBlockBufferGetDataLength(block) / 2
            if n == 0 { continue }
            var samples = [Int16](repeating: 0, count: n)
            samples.withUnsafeMutableBytes { raw in
                if let base = raw.baseAddress {
                    _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: n * 2, destination: base)
                }
            }
            for s in samples {
                let f = Float(s)
                acc += f * f
                cnt += 1
                if cnt == hop {
                    rms.append((acc / Float(hop)).squareRoot() / 32768.0)
                    acc = 0
                    cnt = 0
                }
                let positive = s >= 0
                if positive != prevPositive { zc += 1 }
                prevPositive = positive
                total += 1
            }
        }
        guard rms.count > 400, total > 0 else { return nil }

        let n = rms.count
        let mean: Float = rms.reduce(0, +) / Float(n)
        var varSum: Float = 0
        for r in rms { varSum += (r - mean) * (r - mean) }
        let std: Float = (varSum / Float(n)).squareRoot()

        // onset envelope -> autocorrelation -> tempo
        var onset = [Float](repeating: 0, count: n)
        for i in 1..<n { onset[i] = max(0, rms[i] - rms[i - 1]) }
        let om: Float = onset.reduce(0, +) / Float(n)
        for i in 0..<n { onset[i] -= om }
        var best = -Float.greatestFiniteMagnitude
        var bestLag = 50
        for lag in 20...100 {                          // 300 ... 60 BPM
            var sum: Float = 0
            var i = 0
            while i + lag < n {
                sum += onset[i] * onset[i + lag]
                i += 1
            }
            sum /= Float(n - lag)
            if sum > best {
                best = sum
                bestLag = lag
            }
        }
        var bpm = 6000.0 / Double(bestLag)
        while bpm < 75 { bpm *= 2 }
        while bpm > 175 { bpm /= 2 }

        let energy = min(1.0, Double(mean) / 0.2)
        let dyn = min(1.0, mean > 0 ? Double(std / mean) : 0.0)
        let bright = min(1.0, Double(zc) / Double(total) * 6.0)
        return TrackFeatures(bpm: bpm, energy: energy, bright: bright, dyn: dyn)
    }
}

/// Analyses the library one track at a time, slowly, and backs off when the Mac is warm.
final class Analyzer {
    static let shared = Analyzer()
    var onFeature: ((String, TrackFeatures) -> Void)?

    private let q = DispatchQueue(label: "lp.analyze", qos: .background)
    private var todo: [Track] = []          // touched only on q
    private var queued = Set<String>()      // touched only on q
    private var active = false              // touched only on q

    func schedule(_ tracks: [Track]) {
        q.async { [weak self] in
            guard let self = self else { return }
            for t in tracks where self.queued.insert(t.id).inserted { self.todo.append(t) }
            if !self.active && !self.todo.isEmpty {
                self.active = true
                self.step()
            }
        }
    }

    static func shouldPause() -> Bool {
        if ProcessInfo.processInfo.thermalState != .nominal { return true }
        if #available(macOS 12.0, *) {
            if ProcessInfo.processInfo.isLowPowerModeEnabled { return true }
        }
        return false
    }

    private func step() {                   // runs on q
        if todo.isEmpty { active = false; return }
        if Analyzer.shouldPause() {
            q.asyncAfter(deadline: .now() + 60) { [weak self] in self?.step() }
            return
        }
        let t = todo.removeFirst()
        // bpm 0 = "unknown", which also stops it being retried every launch
        var f = TrackFeatures(bpm: 0, energy: 0.5, bright: 0.5, dyn: 0.5)
        if let url = t.fileURL, let got = FeatureExtractor.analyze(url: url) { f = got }
        let id = t.id
        let result = f
        DispatchQueue.main.async { [weak self] in self?.onFeature?(id, result) }
        q.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.step() }
    }
}
