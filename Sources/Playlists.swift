import Foundation

// MARK: - Generic helpers

/// Moves the items at `indexes` so they land before original row `dest`, keeping their relative order.
func reorder<T>(_ arr: [T], from indexes: [Int], to dest: Int) -> [T] {
    let valid = Set(indexes.filter { $0 >= 0 && $0 < arr.count })
    if valid.isEmpty { return arr }
    var moving: [T] = []
    for i in valid.sorted() { moving.append(arr[i]) }
    var rest: [T] = []
    var insertAt = -1
    for (i, x) in arr.enumerated() {
        if i == dest { insertAt = rest.count }
        if !valid.contains(i) { rest.append(x) }
    }
    if insertAt < 0 { insertAt = rest.count }
    rest.insert(contentsOf: moving, at: insertAt)
    return rest
}

// MARK: - Smart rules

struct SmartRule: Codable {
    var field: String
    var op: String         // ">=", "<=", "=", "contains"
    var value: String
}

enum SmartField: String, CaseIterable {
    case plays, completions, skips, replays, daysAdded, daysSincePlayed, hasLyrics, liked, bpm, energy
    case genre, artist, title, year

    var label: String {
        switch self {
        case .plays: return "Play count"
        case .completions: return "Full listens"
        case .skips: return "Skip count"
        case .replays: return "Replays"
        case .daysAdded: return "Days since added"
        case .daysSincePlayed: return "Days since last played"
        case .hasLyrics: return "Has lyrics (1 / 0)"
        case .liked: return "Liked (1 / 0)"
        case .bpm: return "Tempo (BPM)"
        case .energy: return "Energy (0-100)"
        case .genre: return "Genre"
        case .artist: return "Artist"
        case .title: return "Title"
        case .year: return "Year"
        }
    }

    var isText: Bool { return self == .genre || self == .artist || self == .title }
}

struct SmartContext {
    let snap: StatsSnapshot
    let now: Double

    func hasLyrics(_ t: Track) -> Bool {
        if LyricsCache.has(t.id) { return true }
        if t.kind == .local, let url = t.fileURL {
            let sidecar = url.deletingPathExtension().appendingPathExtension("lrc")
            return FileManager.default.fileExists(atPath: sidecar.path)
        }
        return false
    }
}

enum SmartEval {
    private static func number(_ field: SmartField, _ t: Track, _ ctx: SmartContext) -> Double? {
        let st = ctx.snap.stat(t.id)
        switch field {
        case .plays: return Double(st.plays)
        case .completions: return Double(st.completions)
        case .skips: return Double(st.skips)
        case .replays: return Double(st.replays)
        case .daysAdded:
            guard let a = t.added else { return nil }
            return (ctx.now - a) / 86400.0
        case .daysSincePlayed:
            return st.lastPlayed == 0 ? 9999.0 : (ctx.now - st.lastPlayed) / 86400.0
        case .hasLyrics: return ctx.hasLyrics(t) ? 1.0 : 0.0
        case .liked: return ctx.snap.liked.contains(t.id) ? 1.0 : 0.0
        case .bpm:
            guard let fe = ctx.snap.features[t.id], fe.bpm > 0 else { return nil }
            return fe.bpm
        case .energy:
            guard let fe = ctx.snap.features[t.id], fe.bpm > 0 else { return nil }
            return fe.energy * 100.0
        case .year:
            guard let y = t.year else { return nil }
            return Double(y)
        case .genre, .artist, .title: return nil
        }
    }

    private static func text(_ field: SmartField, _ t: Track) -> String {
        switch field {
        case .genre: return (t.genre ?? "").lowercased()
        case .artist: return t.artist.lowercased()
        case .title: return t.title.lowercased()
        default: return ""
        }
    }

    private static func parseNumber(_ s: String) -> Double? {
        let v = s.trimmed.lowercased()
        if v == "yes" || v == "true" { return 1 }
        if v == "no" || v == "false" { return 0 }
        return Double(v)
    }

    static func matches(_ t: Track, _ rules: [SmartRule], _ ctx: SmartContext) -> Bool {
        for r in rules {
            guard let field = SmartField(rawValue: r.field) else { continue }
            if field.isText {
                let have = text(field, t)
                let want = r.value.trimmed.lowercased()
                if want.isEmpty { continue }
                if r.op == "=" {
                    if have != want { return false }
                } else if !have.contains(want) {
                    return false
                }
            } else {
                guard let want = parseNumber(r.value) else { continue }
                guard let have = number(field, t, ctx) else { return false }
                switch r.op {
                case ">=": if !(have >= want) { return false }
                case "<=": if !(have <= want) { return false }
                default: if abs(have - want) > 0.0001 { return false }
                }
            }
        }
        return true
    }

    static func evaluate(_ p: Playlist, library: [Track], ctx: SmartContext) -> [Track] {
        var out: [Track] = library.filter { matches($0, p.rules, ctx) }
        switch p.sort {
        case "plays": out.sort { ctx.snap.stat($0.id).plays > ctx.snap.stat($1.id).plays }
        case "added": out.sort { ($0.added ?? 0) > ($1.added ?? 0) }
        case "lastPlayed": out.sort { ctx.snap.stat($0.id).lastPlayed > ctx.snap.stat($1.id).lastPlayed }
        case "random": out.shuffle()
        default: out.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        }
        if p.limit > 0 { out = Array(out.prefix(p.limit)) }
        return out
    }

    static func describe(_ rules: [SmartRule]) -> String {
        var parts: [String] = []
        for r in rules {
            guard let f = SmartField(rawValue: r.field), !r.value.trimmed.isEmpty else { continue }
            let op: String = r.op == ">=" ? "≥" : (r.op == "<=" ? "≤" : (r.op == "=" ? "=" : "contains"))
            let name = f.label.replacingOccurrences(of: " (1 / 0)", with: "")
            parts.append(name + " " + op + " " + r.value.trimmed)
        }
        return parts.isEmpty ? "All songs" : parts.joined(separator: "  ·  ")
    }
}

// MARK: - Playlist model + store

struct Playlist: Codable {
    var id: String
    var name: String
    var tracks: [Track]
    var smart: Bool
    var rules: [SmartRule]
    var sort: String          // title, plays, added, lastPlayed, random
    var limit: Int            // 0 = unlimited
    var created: Double

    static func newManual(name: String, tracks: [Track] = []) -> Playlist {
        return Playlist(id: UUID().uuidString, name: name, tracks: tracks, smart: false, rules: [],
                        sort: "title", limit: 0, created: Date().timeIntervalSince1970)
    }

    static func newSmart(name: String, rules: [SmartRule], sort: String, limit: Int) -> Playlist {
        return Playlist(id: UUID().uuidString, name: name, tracks: [], smart: true, rules: rules,
                        sort: sort, limit: limit, created: Date().timeIntervalSince1970)
    }
}

enum SmartPresets {
    static let names: [String] = [
        "High Play Count", "Zero Skips", "Added in Last 30 Days", "Lyric-Matched Tracks",
        "Never Played", "Played This Week", "Fast & Energetic", "Slow & Chill"
    ]

    static func make(_ name: String) -> Playlist? {
        switch name {
        case "High Play Count":
            return Playlist.newSmart(name: name, rules: [SmartRule(field: "plays", op: ">=", value: "5")],
                                     sort: "plays", limit: 100)
        case "Zero Skips":
            return Playlist.newSmart(name: name, rules: [SmartRule(field: "skips", op: "=", value: "0"),
                                                          SmartRule(field: "completions", op: ">=", value: "1")],
                                     sort: "plays", limit: 0)
        case "Added in Last 30 Days":
            return Playlist.newSmart(name: name, rules: [SmartRule(field: "daysAdded", op: "<=", value: "30")],
                                     sort: "added", limit: 0)
        case "Lyric-Matched Tracks":
            return Playlist.newSmart(name: name, rules: [SmartRule(field: "hasLyrics", op: "=", value: "1")],
                                     sort: "title", limit: 0)
        case "Never Played":
            return Playlist.newSmart(name: name, rules: [SmartRule(field: "plays", op: "=", value: "0")],
                                     sort: "random", limit: 100)
        case "Played This Week":
            return Playlist.newSmart(name: name, rules: [SmartRule(field: "daysSincePlayed", op: "<=", value: "7")],
                                     sort: "lastPlayed", limit: 0)
        case "Fast & Energetic":
            return Playlist.newSmart(name: name, rules: [SmartRule(field: "bpm", op: ">=", value: "125"),
                                                          SmartRule(field: "energy", op: ">=", value: "55")],
                                     sort: "plays", limit: 100)
        case "Slow & Chill":
            return Playlist.newSmart(name: name, rules: [SmartRule(field: "bpm", op: "<=", value: "95"),
                                                          SmartRule(field: "energy", op: "<=", value: "40")],
                                     sort: "plays", limit: 100)
        default:
            return nil
        }
    }
}

final class PlaylistStore {
    private(set) var lists: [Playlist] = []
    var onChange: (() -> Void)?

    private var url: URL { return Paths.support.appendingPathComponent("playlists.json") }

    init() {
        if let d = try? Data(contentsOf: url), let l = try? JSONDecoder().decode([Playlist].self, from: d) {
            lists = l
        }
    }

    func get(_ id: String) -> Playlist? { return lists.first { $0.id == id } }

    private func commit() {
        if let d = try? JSONEncoder().encode(lists) { try? d.write(to: url, options: .atomic) }
        onChange?()
    }

    @discardableResult
    func add(_ p: Playlist) -> Playlist {
        lists.append(p)
        commit()
        return p
    }

    func replace(_ p: Playlist) {
        if let i = lists.firstIndex(where: { $0.id == p.id }) {
            lists[i] = p
            commit()
        }
    }

    func rename(_ id: String, to name: String) {
        if let i = lists.firstIndex(where: { $0.id == id }) {
            lists[i].name = name
            commit()
        }
    }

    func delete(_ id: String) {
        lists.removeAll { $0.id == id }
        commit()
    }

    /// Appends tracks that are not already in the playlist. Returns how many were added.
    @discardableResult
    func append(_ tracks: [Track], to id: String) -> Int {
        guard let i = lists.firstIndex(where: { $0.id == id }), !lists[i].smart else { return 0 }
        var seen = Set(lists[i].tracks.map { $0.id })
        var added = 0
        for t in tracks where seen.insert(t.id).inserted {
            lists[i].tracks.append(t)
            added += 1
        }
        if added > 0 { commit() }
        return added
    }

    func remove(indexes: [Int], from id: String) {
        guard let i = lists.firstIndex(where: { $0.id == id }) else { return }
        for idx in Set(indexes).sorted(by: >) where idx >= 0 && idx < lists[i].tracks.count {
            lists[i].tracks.remove(at: idx)
        }
        commit()
    }

    /// Inserts a copy right after each selected row.
    func duplicate(indexes: [Int], in id: String) {
        guard let i = lists.firstIndex(where: { $0.id == id }) else { return }
        for idx in Set(indexes).sorted(by: >) where idx >= 0 && idx < lists[i].tracks.count {
            lists[i].tracks.insert(lists[i].tracks[idx], at: idx + 1)
        }
        commit()
    }

    func move(indexes: [Int], to dest: Int, in id: String) {
        guard let i = lists.firstIndex(where: { $0.id == id }) else { return }
        lists[i].tracks = reorder(lists[i].tracks, from: indexes, to: dest)
        commit()
    }

    func insert(_ tracks: [Track], at dest: Int, in id: String) {
        guard let i = lists.firstIndex(where: { $0.id == id }), !lists[i].smart else { return }
        let at = min(max(dest, 0), lists[i].tracks.count)
        lists[i].tracks.insert(contentsOf: tracks, at: at)
        commit()
    }
}

// MARK: - M3U / M3U8

enum M3U {
    static func export(_ tracks: [Track], to url: URL) throws {
        var lines: [String] = ["#EXTM3U"]
        let dir = url.deletingLastPathComponent().path + "/"
        for t in tracks {
            let dur: Int = t.duration > 0 ? Int(t.duration.rounded()) : -1
            let label: String = t.artist.isEmpty ? t.title : t.artist + " - " + t.title
            lines.append("#EXTINF:\(dur),\(label)")
            if t.kind == .youtube {
                lines.append("https://www.youtube.com/watch?v=" + t.id)
            } else if t.id.hasPrefix(dir) {
                lines.append(String(t.id.dropFirst(dir.count)))        // relative = portable with the folder
            } else {
                lines.append(t.id)
            }
        }
        let text = lines.joined(separator: "\n") + "\n"
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    struct Entry {
        var path: String
        var title: String?
        var duration: Double
    }

    static func parse(_ url: URL) -> [Entry] {
        var text = ""
        if let s = try? String(contentsOf: url, encoding: .utf8) {
            text = s
        } else if let s = try? String(contentsOf: url, encoding: .isoLatin1) {
            text = s
        }
        var out: [Entry] = []
        var pendingTitle: String? = nil
        var pendingDur = 0.0
        for raw in text.components(separatedBy: .newlines) {
            let l = raw.trimmed
            if l.isEmpty { continue }
            if l.hasPrefix("#EXTINF:") {
                let body = String(l.dropFirst(8))
                let parts = body.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
                let first: String = parts.first.map { String($0).trimmed } ?? ""
                pendingDur = Double(first) ?? 0
                pendingTitle = parts.count > 1 ? String(parts[1]).trimmed : nil
                continue
            }
            if l.hasPrefix("#") { continue }
            out.append(Entry(path: l, title: pendingTitle, duration: max(pendingDur, 0)))
            pendingTitle = nil
            pendingDur = 0
        }
        return out
    }

    /// Turns an entry into an absolute file path (or nil for streams).
    static func filePath(for e: Entry, relativeTo dir: URL) -> String? {
        var p = e.path
        if p.lowercased().hasPrefix("http") { return nil }
        if p.lowercased().hasPrefix("file://") {
            if let u = URL(string: p) { return u.path }
            return nil
        }
        p = p.replacingOccurrences(of: "\\", with: "/")
        if p.hasPrefix("/") { return p }
        return URL(fileURLWithPath: p, relativeTo: dir).standardized.path
    }
}
