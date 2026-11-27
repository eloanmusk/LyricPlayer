import Foundation

// MARK: - Process helper

struct ProcResult {
    var status: Int32
    var out: Data
    var err: String
}

func runProcess(_ path: String, _ args: [String], timeout: TimeInterval = 60) -> ProcResult {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin:" + (env["PATH"] ?? "")
    p.environment = env
    let outPipe = Pipe()
    let errPipe = Pipe()
    p.standardOutput = outPipe
    p.standardError = errPipe
    p.standardInput = FileHandle.nullDevice

    let lock = NSLock()
    var errData = Data()
    errPipe.fileHandleForReading.readabilityHandler = { h in
        let d = h.availableData
        lock.lock()
        errData.append(d)
        lock.unlock()
    }
    do { try p.run() } catch {
        return ProcResult(status: -1, out: Data(), err: "\(error)")
    }
    let watchdog = DispatchWorkItem { if p.isRunning { p.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)

    let out = outPipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    watchdog.cancel()
    errPipe.fileHandleForReading.readabilityHandler = nil
    lock.lock()
    let e = String(data: errData, encoding: .utf8) ?? ""
    lock.unlock()
    return ProcResult(status: p.terminationStatus, out: out, err: e)
}

/// Blocking GET (call from a background queue only). Returns data only for HTTP 200.
func syncGet(_ url: URL, timeout: TimeInterval = 10) -> Data? {
    var result: Data?
    let sem = DispatchSemaphore(value: 0)
    var req = URLRequest(url: url, timeoutInterval: timeout)
    req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
    URLSession.shared.dataTask(with: req) { data, resp, _ in
        if let h = resp as? HTTPURLResponse, h.statusCode == 200, let d = data, d.count > 1500 {
            result = d
        }
        sem.signal()
    }.resume()
    _ = sem.wait(timeout: .now() + timeout + 2)
    return result
}

// MARK: - YouTube via yt-dlp

struct YTError: Error { let message: String }

struct Resolved {
    var url: URL
    var headers: [String: String]
    var track: Track
}

enum YouTube {
    static let missingMessage = "YouTube needs yt-dlp. Install it in Terminal:  brew install yt-dlp"

    private static var ytdlpPath: String?
    private static let lock = NSLock()
    private static var cache: [String: (date: Date, value: Resolved)] = [:]

    static func locate() -> String? {
        lock.lock()
        defer { lock.unlock() }
        let fm = FileManager.default
        if let p = ytdlpPath, fm.isExecutableFile(atPath: p) { return p }
        let home = NSHomeDirectory()
        let candidates = ["/usr/local/bin/yt-dlp", "/opt/homebrew/bin/yt-dlp", "/usr/bin/yt-dlp",
                          home + "/.local/bin/yt-dlp", home + "/bin/yt-dlp"]
        for c in candidates where fm.isExecutableFile(atPath: c) {
            ytdlpPath = c
            return c
        }
        let r = runProcess("/bin/zsh", ["-lc", "command -v yt-dlp"], timeout: 8)
        let s = (String(data: r.out, encoding: .utf8) ?? "").trimmed
        if let line = s.split(separator: "\n").last, fm.isExecutableFile(atPath: String(line)) {
            ytdlpPath = String(line)
            return ytdlpPath
        }
        return nil
    }

    static func videoID(from text: String) -> String? {
        let t = text.trimmed
        guard let url = URL(string: t), let host = url.host?.lowercased() else { return nil }
        if host == "youtu.be" {
            let comps = url.pathComponents
            return comps.count >= 2 ? comps[1] : nil
        }
        if host.hasSuffix("youtube.com") || host.hasSuffix("youtube-nocookie.com") {
            if let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let v = c.queryItems?.first(where: { $0.name == "v" })?.value, !v.isEmpty {
                return v
            }
            let parts = url.pathComponents
            if parts.count >= 3 && ["shorts", "embed", "live", "v"].contains(parts[1]) { return parts[2] }
        }
        return nil
    }

    /// Words that mark a video as "not a song".
    private static let nonMusic = ["interview", "reaction", "podcast", "full album", "vlog", "trailer", "tutorial",
                                   "review", "behind the scenes", "making of", "episode", "news", "gameplay", "how to",
                                   "compilation", "1 hour", "2 hour", "10 hour", "hours", "mashup", "karaoke", "cover by",
                                   "unboxing", "explained", "live stream", "livestream", "playlist", "mix 20", "nonstop", "jukebox"]

    private static func isSong(title: String, uploader: String, duration: Double) -> Bool {
        if duration > 0 && (duration < 60 || duration > 660) { return false }
        let t = title.lowercased()
        for w in nonMusic where t.contains(w) { return false }
        return true
    }

    private static func parseTracks(_ out: Data, musicOnly: Bool) -> [Track] {
        var tracks: [Track] = []
        var seen = Set<String>()
        for line in out.split(separator: 10) {
            guard let obj = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  let id = obj["id"] as? String, id.count == 11, seen.insert(id).inserted else { continue }
            let rawTitle = (obj["title"] as? String) ?? ""
            let uploader = (obj["channel"] as? String) ?? (obj["uploader"] as? String) ?? ""
            let dur = (obj["duration"] as? NSNumber)?.doubleValue ?? 0
            if musicOnly && !isSong(title: rawTitle, uploader: uploader, duration: dur) { continue }
            let sp = TitleParser.split(videoTitle: rawTitle, uploader: uploader.replacingOccurrences(of: " - Topic", with: ""))
            tracks.append(Track.youtube(id: id, title: sp.title, artist: sp.artist, duration: dur))
        }
        return tracks
    }

    private static let baseArgs = ["--flat-playlist", "--dump-json", "--no-warnings", "--ignore-errors",
                                   "--geo-bypass", "--extractor-args", "youtube:player_client=android,web"]

    /// Songs only: asks YouTube Music's "Songs" filter first, then falls back to a normal search that is
    /// filtered by length and by words that mark interviews, podcasts, compilations and so on.
    static func search(_ query: String, limit: Int = 20, completion: @escaping (Result<[Track], YTError>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            guard let exe = locate() else {
                DispatchQueue.main.async { completion(.failure(YTError(message: missingMessage))) }
                return
            }
            var tracks: [Track] = []
            var err = ""
            var status: Int32 = 0
            if let enc = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                let r = runProcess(exe, baseArgs + ["--playlist-end", "\(limit)",
                                                    "https://music.youtube.com/search?q=" + enc + "#songs"], timeout: 45)
                tracks = parseTracks(r.out, musicOnly: false)
            }
            if tracks.count < 3 {
                let r = runProcess(exe, baseArgs + ["ytsearch\(limit * 2):" + query + " official audio song"], timeout: 45)
                let more = parseTracks(r.out, musicOnly: true)
                var ids = Set(tracks.map { $0.id })
                for t in more where ids.insert(t.id).inserted { tracks.append(t) }
                err = r.err
                status = r.status
            }
            let final = Array(tracks.prefix(limit))
            DispatchQueue.main.async {
                if final.isEmpty {
                    let last = err.split(separator: "\n").last.map(String.init) ?? "No songs found."
                    completion(.failure(YTError(message: status == 0 ? "No songs found." : "YouTube search failed: " + last)))
                } else {
                    completion(.success(final))
                }
            }
        }
    }

    /// Songs YouTube considers similar to this one (its automatic radio mix).
    static func related(videoID: String, limit: Int = 25, completion: @escaping ([Track]) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            guard let exe = locate() else { DispatchQueue.main.async { completion([]) }; return }
            let r = runProcess(exe, baseArgs + ["--playlist-end", "\(limit + 5)",
                                                "https://www.youtube.com/watch?v=" + videoID + "&list=RD" + videoID], timeout: 45)
            let tracks = parseTracks(r.out, musicOnly: true).filter { $0.id != videoID }
            DispatchQueue.main.async { completion(Array(tracks.prefix(limit))) }
        }
    }

    // MARK: albums

    struct AlbumResult {
        let url: String
        let title: String
        let artist: String
        let thumb: String?
        let count: Int
    }

    private static func playlistURL(from obj: [String: Any]) -> String? {
        let id = (obj["id"] as? String) ?? ""
        let url = (obj["url"] as? String) ?? (obj["webpage_url"] as? String) ?? ""
        if id.hasPrefix("OLAK5uy") || id.hasPrefix("PL") || id.hasPrefix("RDCLAK") || id.hasPrefix("OLAD") {
            return "https://www.youtube.com/playlist?list=" + id
        }
        if url.contains("list=") || url.contains("/browse/") || url.contains("/playlist") { return url }
        if id.hasPrefix("MPREb") { return "https://music.youtube.com/browse/" + id }
        return nil
    }

    private static func parseAlbums(_ out: Data) -> [AlbumResult] {
        var res: [AlbumResult] = []
        var seen = Set<String>()
        for line in out.split(separator: 10) {
            guard let obj = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  let url = playlistURL(from: obj), seen.insert(url).inserted else { continue }
            var title = ((obj["title"] as? String) ?? "").trimmed
            if title.isEmpty { continue }
            if title.hasPrefix("Album - ") { title = String(title.dropFirst(8)) }
            let artist = (((obj["uploader"] as? String) ?? (obj["channel"] as? String) ?? "")
                .replacingOccurrences(of: " - Topic", with: "")).trimmed
            var thumb: String? = nil
            if let th = obj["thumbnails"] as? [[String: Any]], let last = th.last { thumb = last["url"] as? String }
            let count = (obj["playlist_count"] as? NSNumber)?.intValue ?? 0
            res.append(AlbumResult(url: url, title: title, artist: artist, thumb: thumb, count: count))
        }
        return res
    }

    /// Albums (YouTube Music's "Albums" filter, then ordinary playlist results as a fallback).
    static func searchAlbums(_ query: String, limit: Int = 6, completion: @escaping ([AlbumResult]) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            guard let exe = locate(), let enc = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
                DispatchQueue.main.async { completion([]) }
                return
            }
            var out = parseAlbums(runProcess(exe, baseArgs + ["--playlist-end", "\(limit)",
                                                              "https://music.youtube.com/search?q=" + enc + "#albums"], timeout: 45).out)
            if out.count < 2 {
                let enc2 = (query + " album").addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? enc
                let more = parseAlbums(runProcess(exe, baseArgs + ["--playlist-end", "\(limit)",
                                                                   "https://www.youtube.com/results?search_query=" + enc2 + "&sp=EgIQAw%253D%253D"],
                                                  timeout: 45).out)
                var seen = Set(out.map { $0.url })
                for a in more where seen.insert(a.url).inserted { out.append(a) }
            }
            let final = Array(out.prefix(limit))
            DispatchQueue.main.async { completion(final) }
        }
    }

    /// Every song of an album / playlist, in order.
    static func albumTracks(_ album: AlbumResult, completion: @escaping (Result<[Track], YTError>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            guard let exe = locate() else {
                DispatchQueue.main.async { completion(.failure(YTError(message: missingMessage))) }
                return
            }
            let r = runProcess(exe, baseArgs + [album.url], timeout: 60)
            var tracks: [Track] = []
            for line in r.out.split(separator: 10) {
                guard let obj = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                      let id = obj["id"] as? String, id.count == 11 else { continue }
                let title = ((obj["title"] as? String) ?? "").trimmed
                if title.isEmpty || title.hasPrefix("[") { continue }       // [Private video] / [Deleted video]
                let dur = (obj["duration"] as? NSNumber)?.doubleValue ?? 0
                var artist = album.artist
                if artist.isEmpty {
                    artist = (((obj["channel"] as? String) ?? (obj["uploader"] as? String) ?? "")
                        .replacingOccurrences(of: " - Topic", with: "")).trimmed
                }
                var t = Track.youtube(id: id, title: title, artist: artist, duration: dur)
                t.album = album.title
                tracks.append(t)
            }
            DispatchQueue.main.async {
                if tracks.isEmpty {
                    completion(.failure(YTError(message: "Couldn't load that album from YouTube.")))
                } else {
                    completion(.success(tracks))
                }
            }
        }
    }

    static func resolve(videoID: String, completion: @escaping (Result<Resolved, YTError>) -> Void) {
        lock.lock()
        if let c = cache[videoID], Date().timeIntervalSince(c.date) < 4 * 3600 {
            lock.unlock()
            DispatchQueue.main.async { completion(.success(c.value)) }
            return
        }
        lock.unlock()

        DispatchQueue.global(qos: .userInitiated).async {
            func fail(_ m: String) { DispatchQueue.main.async { completion(.failure(YTError(message: m))) } }
            guard let exe = locate() else { fail(missingMessage); return }
            
            // Fallback format and robust client flags to bypass signature/bot extraction blocks
            let fmt = "bestaudio[ext=m4a]/bestaudio/best"
            let r = runProcess(exe, [
                "-f", fmt,
                "-j",
                "--no-playlist",
                "--no-warnings",
                "--geo-bypass",
                "--extractor-args", "youtube:player_client=android,web",
                "https://www.youtube.com/watch?v=" + videoID
            ], timeout: 60)
            
            guard let obj = (try? JSONSerialization.jsonObject(with: r.out)) as? [String: Any],
                  let urlStr = obj["url"] as? String, let url = URL(string: urlStr) else {
                let last = r.err.split(separator: "\n").last.map(String.init) ?? "Could not get the audio stream."
                fail("YouTube error: " + last + "  (try: brew upgrade yt-dlp)")
                return
            }
            var headers: [String: String] = [:]
            if let h = obj["http_headers"] as? [String: Any] {
                for (k, v) in h { if let s = v as? String { headers[k] = s } }
            }
            let rawTitle = (obj["title"] as? String) ?? ""
            var artist = (obj["artist"] as? String) ?? ""
            var title = (obj["track"] as? String) ?? ""
            if title.isEmpty || artist.isEmpty {
                let up = (obj["uploader"] as? String) ?? (obj["channel"] as? String) ?? ""
                let sp = TitleParser.split(videoTitle: rawTitle, uploader: up)
                if title.isEmpty { title = sp.title }
                if artist.isEmpty { artist = sp.artist }
            }
            if let first = artist.split(separator: ",").first { artist = String(first).trimmed }
            let dur = (obj["duration"] as? NSNumber)?.doubleValue ?? 0
            let res = Resolved(url: url, headers: headers,
                               track: Track.youtube(id: videoID, title: title, artist: artist, duration: dur))
            lock.lock()
            cache[videoID] = (Date(), res)
            lock.unlock()
            DispatchQueue.main.async { completion(.success(res)) }
        }
    }
}

// MARK: - LRCLIB

struct LRCLibResult {
    let id: Int
    let title: String
    let artist: String
    let album: String
    let duration: Double
    let synced: String
    let plain: String
    let instrumental: Bool
}

enum LRCLib {
    private static let base = "https://lrclib.net/api"

    private static func request(_ path: String, _ q: [(String, String)], _ done: @escaping (Any?) -> Void) {
        guard var comps = URLComponents(string: base + path) else { done(nil); return }
        comps.queryItems = q.map { URLQueryItem(name: $0.0, value: $0.1) }
        if let pq = comps.percentEncodedQuery {
            comps.percentEncodedQuery = pq.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = comps.url else { done(nil); return }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("LyricPlayer/2.0 (macOS)", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            guard let h = resp as? HTTPURLResponse, h.statusCode == 200, let d = data else { done(nil); return }
            done(try? JSONSerialization.jsonObject(with: d))
        }.resume()
    }

    private static func parse(_ d: [String: Any]) -> LRCLibResult {
        return LRCLibResult(id: (d["id"] as? NSNumber)?.intValue ?? 0,
                            title: (d["trackName"] as? String) ?? "",
                            artist: (d["artistName"] as? String) ?? "",
                            album: (d["albumName"] as? String) ?? "",
                            duration: (d["duration"] as? NSNumber)?.doubleValue ?? 0,
                            synced: (d["syncedLyrics"] as? String) ?? "",
                            plain: (d["plainLyrics"] as? String) ?? "",
                            instrumental: (d["instrumental"] as? Bool) ?? false)
    }

    private static func searchRaw(_ q: [(String, String)], _ done: @escaping ([LRCLibResult]) -> Void) {
        request("/search", q) { obj in
            let arr = (obj as? [[String: Any]]) ?? []
            done(arr.map { parse($0) })
        }
    }

    private static func best(_ rs: [LRCLibResult], _ duration: Double) -> LRCLibResult? {
        let cands = rs.filter { !$0.instrumental && (!$0.synced.isEmpty || !$0.plain.isEmpty) }
        if cands.isEmpty { return nil }
        func score(_ r: LRCLibResult) -> Double {
            var s = r.synced.isEmpty ? 1000.0 : 0.0
            if duration > 0 && r.duration > 0 { s += abs(r.duration - duration) } else { s += 5 }
            return s
        }
        return cands.sorted { score($0) < score($1) }.first
    }

    static func search(query: String, completion: @escaping ([LRCLibResult]) -> Void) {
        searchRaw([("q", query)]) { rs in DispatchQueue.main.async { completion(rs) } }
    }

    static func autoFetch(title: String, artist: String, album: String, duration: Double,
                          completion: @escaping (LyricsData?) -> Void) {
        func finish(_ r: LRCLibResult?) {
            var out: LyricsData? = nil
            if let r = r, !r.instrumental {
                let d = LyricsData(raw: r.synced, plain: r.plain, source: "LRCLIB")
                if d.hasText { out = d }
            }
            DispatchQueue.main.async { completion(out) }
        }
        let cleanTitle = TitleParser.clean(title)

        func fuzzy() {
            let first: [(String, String)] = artist.isEmpty
                ? [("q", cleanTitle)]
                : [("track_name", cleanTitle), ("artist_name", artist)]
            searchRaw(first) { results in
                if let b = best(results, duration), !b.synced.isEmpty { finish(b); return }
                searchRaw([("q", (artist + " " + cleanTitle).trimmed)]) { results2 in
                    finish(best(results + results2, duration))
                }
            }
        }

        if artist.isEmpty || title.isEmpty { fuzzy(); return }
        var exact: [(String, String)] = [("track_name", title), ("artist_name", artist)]
        if !album.isEmpty { exact.append(("album_name", album)) }
        if duration > 0 { exact.append(("duration", String(Int(duration.rounded())))) }
        request("/get", exact) { obj in
            if let d = obj as? [String: Any] {
                let r = parse(d)
                if !r.synced.isEmpty { finish(r); return }
            }
            fuzzy()
        }
    }
}