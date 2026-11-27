import Foundation

/// Downloads the next YouTube song to a temporary file while the current one plays, so starting it needs no
/// network at all (no buffering, no stall). Files live in the system temp folder and are pruned automatically.
enum Prefetch {
    private static let dir: URL = {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("LyricPlayerCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        c.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: c)
    }()

    static func clearAll() {
        let fm = FileManager.default
        if let fs = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for f in fs { try? fm.removeItem(at: f) }
        }
    }

    private static func prune(keeping n: Int) {
        let fm = FileManager.default
        guard let fs = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let sorted = fs.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
        for f in sorted.dropFirst(n) { try? fm.removeItem(at: f) }
    }

    private static func ext(for url: URL) -> String {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let mime = items.first(where: { $0.name == "mime" })?.value ?? ""
        if mime.contains("webm") { return "webm" }
        return "m4a"
    }

    /// Calls `completion` on the main thread with the finished file, or nil when anything went wrong.
    /// `isCancelled` is polled between chunks.
    static func fetch(id: String, url: URL, headers: [String: String],
                      isCancelled: @escaping () -> Bool, completion: @escaping (URL?) -> Void) {
        let final = dir.appendingPathComponent(id + "." + ext(for: url))
        let part = final.appendingPathExtension("part")
        DispatchQueue.global(qos: .utility).async {
            let fm = FileManager.default
            func done(_ u: URL?) { DispatchQueue.main.async { completion(u) } }
            if let sz = (try? fm.attributesOfItem(atPath: final.path))?[.size] as? NSNumber, sz.intValue > 10_000 {
                try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: final.path)
                done(final)
                return
            }
            prune(keeping: 5)
            try? fm.removeItem(at: part)
            guard fm.createFile(atPath: part.path, contents: nil), let fh = try? FileHandle(forWritingTo: part) else {
                done(nil)
                return
            }
            var offset = 0
            var total = Int.max
            let chunk = 1_048_576
            var ok = true
            while offset < total {
                if isCancelled() { ok = false; break }
                var req = URLRequest(url: url)
                for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
                req.setValue("bytes=\(offset)-\(offset + chunk - 1)", forHTTPHeaderField: "Range")
                let sem = DispatchSemaphore(value: 0)
                var got: Data?
                var resp: HTTPURLResponse?
                session.dataTask(with: req) { d, r, _ in
                    got = d
                    resp = r as? HTTPURLResponse
                    sem.signal()
                }.resume()
                sem.wait()
                guard let d = got, let r = resp, !d.isEmpty, r.statusCode == 206 || r.statusCode == 200 else { ok = false; break }
                fh.write(d)
                offset += d.count
                if r.statusCode == 200 { break }                      // server ignored Range and sent everything
                if let cr = r.value(forHTTPHeaderField: "Content-Range"), let slash = cr.lastIndex(of: "/"),
                   let t = Int(cr[cr.index(after: slash)...]) {
                    total = t
                } else if d.count < chunk {
                    break
                }
            }
            fh.closeFile()
            if ok && offset > 10_000 {
                try? fm.removeItem(at: final)
                do { try fm.moveItem(at: part, to: final); done(final) } catch { done(nil) }
            } else {
                try? fm.removeItem(at: part)
                if isCancelled() { done(nil); return }
                // the direct download did not work: let yt-dlp fetch the audio itself
                guard let exe = YouTube.locate() else { done(nil); return }
                let r = runProcess(exe, ["-f", "bestaudio[ext=m4a]/bestaudio", "--no-playlist", "--no-warnings",
                                         "--extractor-args", "youtube:player_client=android,web",
                                         "-o", dir.path + "/" + id + ".%(ext)s",
                                         "https://www.youtube.com/watch?v=" + id], timeout: 150)
                _ = r
                let found = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?
                    .first { $0.lastPathComponent.hasPrefix(id + ".") && $0.pathExtension != "part" && $0.pathExtension != "ytdl" }
                done(found)
            }
        }
    }
}
