import Foundation
import AppKit

// MARK: - Track

struct Track: Codable, Equatable {
    enum Kind: String, Codable { case local, youtube }

    var id: String            // local: file path, youtube: video id
    var kind: Kind
    var title: String
    var artist: String
    var album: String
    var duration: Double      // seconds, 0 = unknown
    var artURL: String?
    var genre: String?
    var year: Int?
    var added: Double?        // when the file appeared (seconds since 1970)

    var fileURL: URL? { return kind == .local ? URL(fileURLWithPath: id) : nil }

    var subtitle: String {
        if !artist.isEmpty { return artist }
        if !album.isEmpty { return album }
        return kind == .youtube ? "YouTube" : ""
    }

    static func == (a: Track, b: Track) -> Bool { return a.id == b.id && a.kind == b.kind }

    static func youtube(id: String, title: String = "", artist: String = "", duration: Double = 0) -> Track {
        return Track(id: id, kind: .youtube, title: title, artist: artist, album: "", duration: duration,
                     artURL: "https://i.ytimg.com/vi/" + id + "/maxresdefault.jpg")
    }
}

extension String {
    var trimmed: String { return trimmingCharacters(in: .whitespacesAndNewlines) }
}

// MARK: - Theme

enum Theme {
    static let accent = NSColor(srgbRed: 0.68, green: 0.62, blue: 1.0, alpha: 1)
    static let accentDeep = NSColor(srgbRed: 0.42, green: 0.36, blue: 0.95, alpha: 1)
    static let dim = NSColor(white: 1, alpha: 0.55)
    static let soft = NSColor(white: 1, alpha: 0.75)
    static let card = NSColor(white: 1, alpha: 0.06)
    static let stroke = NSColor(white: 1, alpha: 0.10)
}

// MARK: - Formatting / hashing

func fmtTime(_ s: Double) -> String {
    if !s.isFinite || s < 0 { return "0:00" }
    let t = Int(s.rounded(.down))
    let h = t / 3600, m = (t % 3600) / 60, sec = t % 60
    if h > 0 { return String(format: "%d:%02d:%02d", h, m, sec) }
    return String(format: "%d:%02d", m, sec)
}

func fnv(_ s: String) -> String {
    var h: UInt64 = 14695981039346656037
    for b in s.utf8 {
        h ^= UInt64(b)
        h = h &* 1099511628211
    }
    return String(h, radix: 16)
}

func clampf(_ v: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat {
    return min(max(v, lo), hi)
}

// MARK: - Lyrics

struct LyricLine {
    let time: Double
    let text: String
}

struct LyricsData {
    var raw: String
    var synced: [LyricLine]
    var plain: String
    var source: String

    init(raw: String = "", plain: String = "", source: String = "") {
        self.raw = raw
        self.synced = LRC.parse(raw)
        self.plain = plain
        self.source = source
    }

    var isSynced: Bool { return !synced.isEmpty }
    var hasText: Bool { return isSynced || !plain.trimmed.isEmpty }
}

enum LyricState { case none, searching, plain, synced }

enum LRC {
    private static let tsRegex = try! NSRegularExpression(pattern: "\\[(\\d{1,3}):(\\d{1,2})(?:[.:](\\d{1,3}))?\\]", options: [])
    private static let wordRegex = try! NSRegularExpression(pattern: "<\\d{1,3}:\\d{1,2}(?:[.:]\\d{1,3})?>", options: [])

    /// Parses "[mm:ss.xx] text" lines. Returns [] if there are fewer than 2 timed lines.
    static func parse(_ raw: String) -> [LyricLine] {
        var out: [LyricLine] = []
        if raw.trimmed.isEmpty { return out }
        let cleaned = raw.replacingOccurrences(of: "\u{FEFF}", with: "")
        cleaned.enumerateLines { line, _ in
            let ln = line.trimmingCharacters(in: .whitespaces)
            let ns = ln as NSString
            let matches = tsRegex.matches(in: ln, options: [], range: NSRange(location: 0, length: ns.length))
            var times: [Double] = []
            var end = 0
            for m in matches {
                if m.range.location != end { break }
                let mm = Double(ns.substring(with: m.range(at: 1))) ?? 0
                let ss = Double(ns.substring(with: m.range(at: 2))) ?? 0
                var t = mm * 60 + ss
                let r3 = m.range(at: 3)
                if r3.location != NSNotFound {
                    t += Double("0." + ns.substring(with: r3)) ?? 0
                }
                times.append(t)
                end = m.range.location + m.range.length
            }
            if times.isEmpty { return }
            var text = ns.substring(from: end)
            text = wordRegex.stringByReplacingMatches(in: text, options: [],
                                                      range: NSRange(location: 0, length: (text as NSString).length),
                                                      withTemplate: "")
            text = text.trimmingCharacters(in: .whitespaces)
            for t in times { out.append(LyricLine(time: t, text: text)) }
        }
        out.sort { $0.time < $1.time }
        return out.count >= 2 ? out : []
    }
}

// MARK: - YouTube title cleanup (for lyric lookups)

enum TitleParser {
    private static func strip(_ s: String, _ pattern: String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return s }
        return re.stringByReplacingMatches(in: s, options: [],
                                           range: NSRange(location: 0, length: (s as NSString).length),
                                           withTemplate: "")
    }

    static func clean(_ s: String) -> String {
        var t = s
        t = strip(t, "\\([^)]*\\)")
        t = strip(t, "\\[[^\\]]*\\]")
        t = strip(t, "【[^】]*】")
        t = strip(t, "\\b(official\\s*(music\\s*)?(video|audio|lyric\\s*video|visuali[sz]er)|lyrics?|full\\s*song|hd|hq|4k)\\b")
        while t.contains("  ") { t = t.replacingOccurrences(of: "  ", with: " ") }
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: " -–—|·\t\n"))
        return t.isEmpty ? s.trimmed : t
    }

    /// "Artist - Title (Official Video)" -> (Artist, Title); falls back to the uploader name.
    static func split(videoTitle: String, uploader: String) -> (artist: String, title: String) {
        let cleaned = clean(videoTitle)
        for sep in [" - ", " – ", " — ", " | "] {
            if let r = cleaned.range(of: sep) {
                let a = String(cleaned[cleaned.startIndex..<r.lowerBound]).trimmed
                let t = String(cleaned[r.upperBound...]).trimmed
                if !a.isEmpty && !t.isEmpty { return (a, t) }
            }
        }
        var up = uploader
        for suffix in [" - Topic", "VEVO", " Official"] {
            up = up.replacingOccurrences(of: suffix, with: "")
        }
        return (up.trimmed, cleaned)
    }
}

// MARK: - Storage

enum Paths {
    static var support: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let d = base.appendingPathComponent("LyricPlayer", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    static var lyricsDir: URL {
        let d = support.appendingPathComponent("lyrics", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
}

enum Store {
    static func loadTracks(_ key: String) -> [Track] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let t = try? JSONDecoder().decode([Track].self, from: data) else { return [] }
        return t
    }
    static func saveTracks(_ t: [Track], _ key: String) {
        if let data = try? JSONEncoder().encode(t) { UserDefaults.standard.set(data, forKey: key) }
    }
}

enum LyricsCache {
    private static var names: Set<String>?
    private static let lock = NSLock()

    private static func url(_ key: String) -> URL {
        return Paths.lyricsDir.appendingPathComponent(fnv(key) + ".json")
    }

    /// True when lyrics for this track are cached on disk (used by the "Lyric-Matched" smart playlist).
    static func has(_ key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if names == nil {
            let list = (try? FileManager.default.contentsOfDirectory(atPath: Paths.lyricsDir.path)) ?? []
            names = Set(list)
        }
        return names?.contains(fnv(key) + ".json") ?? false
    }

    static func load(_ key: String) -> LyricsData? {
        guard let data = try? Data(contentsOf: url(key)),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let d = LyricsData(raw: (obj["raw"] as? String) ?? "",
                           plain: (obj["plain"] as? String) ?? "",
                           source: (obj["source"] as? String) ?? "Saved")
        return d.hasText ? d : nil
    }

    static func save(_ key: String, _ d: LyricsData) {
        let obj: [String: Any] = ["raw": d.raw, "plain": d.plain, "source": d.source]
        if let data = try? JSONSerialization.data(withJSONObject: obj) {
            try? data.write(to: url(key), options: .atomic)
            lock.lock()
            names?.insert(fnv(key) + ".json")
            lock.unlock()
        }
    }
}
