import Foundation
import AppKit
import AVFoundation
import CoreImage

// MARK: - Images

enum ImageUtil {
    // Software renderer on purpose: the images are tiny and this keeps the GPU asleep.
    private static let ci = CIContext(options: [CIContextOption.useSoftwareRenderer: true])

    static func scaled(_ cg: CGImage, maxPixel: Int) -> CGImage {
        let m = max(cg.width, cg.height)
        if m <= maxPixel { return cg }
        let s = CGFloat(maxPixel) / CGFloat(m)
        let w = max(Int(CGFloat(cg.width) * s), 1)
        let h = max(Int(CGFloat(cg.height) * s), 1)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return cg }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? cg
    }

    static func downsample(_ data: Data, maxPixel: Int) -> NSImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    /// YouTube thumbnails are 16:9 – take the centre square (this is also where "Topic" art lives).
    static func cropYouTube(_ data: Data, maxPixel: Int) -> NSImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        let side = min(w * 9.0 / 16.0, h)
        let rect = CGRect(x: ((w - side) / 2).rounded(), y: ((h - side) / 2).rounded(),
                          width: side.rounded(), height: side.rounded())
        guard let c = cg.cropping(to: rect) else { return nil }
        let out = scaled(c, maxPixel: maxPixel)
        return NSImage(cgImage: out, size: NSSize(width: out.width, height: out.height))
    }

    static func fetchYouTubeArt(_ urlString: String, maxPixel: Int) -> NSImage? {
        let candidates = [urlString, urlString.replacingOccurrences(of: "maxresdefault", with: "hqdefault")]
        for c in candidates {
            if let u = URL(string: c), let d = syncGet(u), let img = cropYouTube(d, maxPixel: maxPixel) { return img }
        }
        return nil
    }

    /// A small, blurred, saturated copy of the artwork. Scaling it up gives a free "aurora" backdrop.
    static func tinyBackdrop(from image: NSImage) -> CGImage? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let ciImage = CIImage(cgImage: cg)
        let longest = max(ciImage.extent.width, ciImage.extent.height)
        if longest <= 0 { return nil }
        let s = 48.0 / longest
        let small = ciImage.transformed(by: CGAffineTransform(scaleX: s, y: s))
        let blurred = small.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 5.0])
            .cropped(to: small.extent)
        let graded = blurred.applyingFilter("CIColorControls",
                                            parameters: [kCIInputSaturationKey: 1.5, kCIInputBrightnessKey: -0.08])
        return ci.createCGImage(graded, from: small.extent)
    }
}

// MARK: - Local file metadata

enum LocalMeta {
    private static func loadAsset(_ url: URL, keys: [String]) -> AVURLAsset {
        let a = AVURLAsset(url: url)
        let sem = DispatchSemaphore(value: 0)
        a.loadValuesAsynchronously(forKeys: keys) { sem.signal() }
        _ = sem.wait(timeout: .now() + 10)
        return a
    }

    static func read(_ url: URL) -> Track {
        var t = Track(id: url.path, kind: .local, title: url.deletingPathExtension().lastPathComponent,
                      artist: "", album: "", duration: 0, artURL: nil)
        let a = loadAsset(url, keys: ["commonMetadata", "duration"])
        for item in a.commonMetadata {
            guard let key = item.commonKey else { continue }
            if key == AVMetadataKey.commonKeyCreationDate {
                if let date = item.dateValue {
                    t.year = Calendar.current.component(.year, from: date)
                } else if let y = parseYear(item.stringValue ?? "") {
                    t.year = y
                }
                continue
            }
            let s = (item.stringValue ?? "").trimmed
            if s.isEmpty { continue }
            if key == AVMetadataKey.commonKeyTitle { t.title = s }
            else if key == AVMetadataKey.commonKeyArtist { t.artist = s }
            else if key == AVMetadataKey.commonKeyAlbumName { t.album = s }
            else if key == AVMetadataKey.commonKeyType {
                let plain = s.trimmingCharacters(in: CharacterSet(charactersIn: "()0123456789 "))
                if !plain.isEmpty { t.genre = s }
            }
        }
        let d = CMTimeGetSeconds(a.duration)
        if d.isFinite && d > 0 { t.duration = d }
        if let vals = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey]) {
            let date = vals.creationDate ?? vals.contentModificationDate
            t.added = date?.timeIntervalSince1970 ?? Date().timeIntervalSince1970
        } else {
            t.added = Date().timeIntervalSince1970
        }
        return t
    }

    private static func parseYear(_ s: String) -> Int? {
        let head = String(s.trimmed.prefix(4))
        if head.count == 4, let y = Int(head), y >= 1900 && y <= 2100 { return y }
        return nil
    }

    /// Artwork bytes + lyrics (sidecar .lrc wins, then tag lyrics).
    static func details(_ url: URL, wantLyrics: Bool) -> (art: Data?, lyrics: String) {
        let a = loadAsset(url, keys: wantLyrics ? ["commonMetadata", "metadata"] : ["commonMetadata"])
        var art: Data? = nil
        for item in a.commonMetadata {
            if let k = item.commonKey, k == AVMetadataKey.commonKeyArtwork {
                art = item.dataValue
                if art == nil { art = item.value as? Data }
                if art != nil { break }
            }
        }
        var lyrics = ""
        if wantLyrics {
            let sidecar = url.deletingPathExtension().appendingPathExtension("lrc")
            if let s = try? String(contentsOf: sidecar, encoding: .utf8) {
                lyrics = s
            } else {
                for item in a.metadata {
                    guard let id = item.identifier else { continue }
                    if id == AVMetadataIdentifier.id3MetadataUnsynchronizedLyric || id == AVMetadataIdentifier.iTunesMetadataLyrics {
                        var s = item.stringValue ?? ""
                        if s.isEmpty, let dict = item.value as? [String: Any], let txt = dict["text"] as? String { s = txt }
                        if !s.trimmed.isEmpty { lyrics = s; break }
                    }
                }
            }
        }
        return (art, lyrics)
    }
}

// MARK: - Waveform

enum WaveformGen {
    /// Deterministic, pleasant-looking waveform for streams (we can't decode those cheaply).
    static func decorative(seed: String, count: Int = 180) -> [Float] {
        var state = UInt64(fnv(seed), radix: 16) ?? 12345
        func rnd() -> Float {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Float((state >> 33) & 0xFFFFFF) / Float(0xFFFFFF)
        }
        var out: [Float] = []
        var v: Float = 0.4
        for i in 0..<count {
            v = v * 0.62 + rnd() * 0.38
            let env = 0.55 + 0.45 * sin(Float(i) / Float(count) * Float.pi)
            out.append(max(0.07, min(1, v * 1.25 * env)))
        }
        return out
    }

    /// Real waveform for local files: decodes once at 8 kHz mono on a utility queue (~0.3 s of CPU).
    static func analyze(url: URL, bars: Int) -> [Float]? {
        let asset = AVURLAsset(url: url)
        guard let track = asset.tracks(withMediaType: .audio).first,
              let reader = try? AVAssetReader(asset: asset) else { return nil }
        let rate = 8000
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVNumberOfChannelsKey: 1,
            AVSampleRateKey: rate
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        reader.add(output)
        let duration = CMTimeGetSeconds(asset.duration)
        guard duration.isFinite, duration > 1, reader.startReading() else { return nil }

        let per = max(Int(duration * Double(rate)) / bars, 1)
        var sums = [Float](repeating: 0, count: bars)
        var counts = [Float](repeating: 0, count: bars)
        var index = 0
        while let buf = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buf) else { continue }
            let len = CMBlockBufferGetDataLength(block)
            let n = len / 2
            if n == 0 { continue }
            var samples = [Int16](repeating: 0, count: n)
            samples.withUnsafeMutableBytes { raw in
                if let base = raw.baseAddress {
                    _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: n * 2, destination: base)
                }
            }
            for s in samples {
                let bin = min(index / per, bars - 1)
                sums[bin] += abs(Float(s)) / 32768.0
                counts[bin] += 1
                index += 1
            }
        }
        var peaks = [Float](repeating: 0, count: bars)
        var maxV: Float = 0.0001
        for i in 0..<bars {
            peaks[i] = counts[i] > 0 ? sums[i] / counts[i] : 0
            maxV = max(maxV, peaks[i])
        }
        return peaks.map { max(0.05, powf($0 / maxV, 0.7)) }
    }
}

// MARK: - Thumbnails for lists

final class ThumbCache {
    static let shared = ThumbCache()
    private let cache = NSCache<NSString, NSImage>()
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 3
        q.qualityOfService = .utility
        return q
    }()

    init() { cache.countLimit = 500 }

    func cached(_ t: Track) -> NSImage? { return cache.object(forKey: t.id as NSString) }

    func load(_ t: Track, completion: @escaping (NSImage?) -> Void) {
        queue.addOperation { [weak self] in
            var img: NSImage? = nil
            if t.kind == .local, let url = t.fileURL {
                let d = LocalMeta.details(url, wantLyrics: false)
                if let data = d.art { img = ImageUtil.downsample(data, maxPixel: 160) }
            } else if let s = t.artURL {
                img = ImageUtil.fetchYouTubeArt(s, maxPixel: 160)
            }
            if let i = img { self?.cache.setObject(i, forKey: t.id as NSString) }
            DispatchQueue.main.async { completion(img) }
        }
    }
}

// MARK: - Library

final class Library {
    static let exts: Set<String> = ["mp3", "m4a", "aac", "wav", "aif", "aiff", "flac", "alac", "caf"]

    private(set) var tracks: [Track] = []
    private(set) var roots: [String]
    var onChange: (() -> Void)?

    private var cache: [String: Track] = [:]
    private let scanQ = DispatchQueue(label: "lp.scan", qos: .utility)
    private var generation = 0
    private var cacheURL: URL { return Paths.support.appendingPathComponent("library.json") }

    init() {
        roots = UserDefaults.standard.stringArray(forKey: "roots") ?? []
        if let data = try? Data(contentsOf: Paths.support.appendingPathComponent("library.json")),
           let arr = try? JSONDecoder().decode([Track].self, from: data) {
            for t in arr { cache[t.id] = t }
        }
    }

    func start() {
        if roots.isEmpty {
            let music = (NSHomeDirectory() as NSString).appendingPathComponent("Music")
            if FileManager.default.fileExists(atPath: music) { roots = [music] }
        }
        let rootsNow = roots
        let cached = cache.values.filter { t in rootsNow.contains(where: { t.id.hasPrefix($0) }) }
        tracks = Library.sort(Array(cached))
        onChange?()
        rescan()
    }

    func addRoots(_ urls: [URL]) {
        for u in urls where !roots.contains(u.path) { roots.append(u.path) }
        UserDefaults.standard.set(roots, forKey: "roots")
        rescan()
    }

    static func sort(_ t: [Track]) -> [Track] {
        return t.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    func rescan() {
        generation += 1
        let gen = generation
        let rootsCopy = roots
        let cacheCopy = cache
        scanQ.async { [weak self] in
            var found: [Track] = []
            var missing: [String] = []
            let fm = FileManager.default

            func consider(_ u: URL) {
                guard Library.exts.contains(u.pathExtension.lowercased()) else { return }
                let p = u.path
                if let c = cacheCopy[p], c.added != nil {
                    found.append(c)
                } else {
                    found.append(Track(id: p, kind: .local, title: u.deletingPathExtension().lastPathComponent,
                                       artist: "", album: "", duration: 0, artURL: nil))
                    missing.append(p)
                }
            }

            for r in rootsCopy {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: r, isDirectory: &isDir) else { continue }
                if isDir.boolValue {
                    if let e = fm.enumerator(at: URL(fileURLWithPath: r), includingPropertiesForKeys: nil,
                                             options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
                        for case let u as URL in e { consider(u) }
                    }
                } else {
                    consider(URL(fileURLWithPath: r))
                }
            }
            var seen = Set<String>()
            found = found.filter { seen.insert($0.id).inserted }
            let snapshot = found
            DispatchQueue.main.async {
                guard let self = self, gen == self.generation else { return }
                self.tracks = Library.sort(snapshot)
                self.onChange?()
            }

            var batch: [Track] = []
            for (n, p) in missing.enumerated() {
                let t = LocalMeta.read(URL(fileURLWithPath: p))
                batch.append(t)
                let last = (n == missing.count - 1)
                if batch.count >= 25 || last {
                    let b = batch
                    batch = []
                    DispatchQueue.main.async { self?.apply(b, gen: gen, save: last) }
                }
            }
        }
    }

    private func apply(_ batch: [Track], gen: Int, save: Bool) {
        guard gen == generation else { return }
        for t in batch { cache[t.id] = t }
        tracks = Library.sort(tracks.map { cache[$0.id] ?? $0 })
        onChange?()
        if save {
            let all = Array(cache.values)
            let url = cacheURL
            scanQ.async {
                if let data = try? JSONEncoder().encode(all) { try? data.write(to: url, options: .atomic) }
            }
        }
    }
}
