import Foundation

/// One entry in a queue. `explicit` = the user chose it with Play Next / Add to Queue.
struct QItem: Codable {
    var track: Track
    var explicit: Bool
    var reason: String?
}

/// A whole queue: [history…][current][explicit Up Next…][rest of the source context…]
/// Everything before `pos` is already-played history, so reshuffling the upcoming part never touches it.
struct QueueData: Codable {
    var id: String
    var name: String
    var items: [QItem]
    var pos: Int                    // -1 = nothing yet
    var contextName: String
    var contextTracks: [Track]      // used to wrap around when "repeat all" runs out
    var shuffle: Bool
    var repeatMode: Int             // 0 off, 1 all, 2 one
    var station: String?            // Mood raw value when this queue is an auto-refilling taste station
    var position: Double            // playback position saved when the queue is switched away from / closed

    static func empty(name: String) -> QueueData {
        return QueueData(id: UUID().uuidString, name: name, items: [], pos: -1, contextName: "",
                         contextTracks: [], shuffle: false, repeatMode: 0, station: nil, position: 0)
    }

    // MARK: reading

    var current: Track? {
        if pos >= 0 && pos < items.count { return items[pos].track }
        return nil
    }

    var upcoming: [QItem] {
        if pos + 1 < items.count { return Array(items[(pos + 1)...]) }
        return []
    }

    var upcomingCount: Int { return max(items.count - pos - 1, 0) }

    var history: [QItem] {
        if pos > 0 { return Array(items[0..<min(pos, items.count)]) }
        return []
    }

    /// Number of explicit items directly after the current one.
    var explicitCount: Int {
        var n = 0
        var i = pos + 1
        while i < items.count && items[i].explicit {
            n += 1
            i += 1
        }
        return n
    }

    var contextRemaining: Int { return upcomingCount - explicitCount }

    // MARK: writing

    private mutating func trimHistory() {
        let maxHistory = 300
        if pos > maxHistory {
            let drop = pos - maxHistory
            items.removeFirst(drop)
            pos -= drop
        }
    }

    /// Starts a new source context (album / playlist / library / station).
    /// Explicit "Up Next" picks and the listening history survive, so a manual pick never wipes the session.
    mutating func setContext(_ tracks: [Track], start: Int, name: String, shuffled: Bool,
                             reasons: [String: String] = [:]) {
        if tracks.isEmpty { return }
        let s = min(max(start, 0), tracks.count - 1)

        var kept: [QItem] = []
        if pos >= 0 && pos < items.count {
            kept = Array(items[0...pos]).map { QItem(track: $0.track, explicit: $0.explicit, reason: $0.reason) }
        }
        var explicitKeep: [QItem] = []
        for it in upcoming where it.explicit { explicitKeep.append(it) }

        var fresh: [QItem] = []
        if shuffled {
            var rest = tracks
            let cur = rest.remove(at: s)
            rest.shuffle()
            fresh.append(QItem(track: cur, explicit: false, reason: reasons[cur.id]))
            for t in rest { fresh.append(QItem(track: t, explicit: false, reason: reasons[t.id])) }
        } else {
            let lo = max(0, s - 40)
            let hi = min(tracks.count, s + 2400)
            // tracks before the chosen one stay reachable with "previous", they just sit in history
            var before: [QItem] = []
            for i in lo..<s { before.append(QItem(track: tracks[i], explicit: false, reason: reasons[tracks[i].id])) }
            kept.append(contentsOf: before)
            for i in s..<hi { fresh.append(QItem(track: tracks[i], explicit: false, reason: reasons[tracks[i].id])) }
        }

        // new current, then the surviving explicit picks, then the rest of the context
        var next: [QItem] = []
        if let first = fresh.first { next.append(first) }
        next.append(contentsOf: explicitKeep)
        if fresh.count > 1 { next.append(contentsOf: fresh[1...]) }

        items = kept + next
        pos = kept.count
        contextName = name
        contextTracks = Array(tracks.prefix(2500))
        shuffle = shuffled
        trimHistory()
    }

    mutating func playNext(_ tracks: [Track]) {
        if tracks.isEmpty { return }
        let new = tracks.map { QItem(track: $0, explicit: true, reason: nil) }
        let at = min(max(pos + 1, 0), items.count)
        items.insert(contentsOf: new, at: at)
        if pos < 0 { pos = 0 }
    }

    /// Appends after the last explicit item (before the rest of the source context).
    mutating func addToQueue(_ tracks: [Track]) {
        if tracks.isEmpty { return }
        let new = tracks.map { QItem(track: $0, explicit: true, reason: nil) }
        let at = min(max(pos + 1 + explicitCount, 0), items.count)
        items.insert(contentsOf: new, at: at)
        if pos < 0 { pos = 0 }
    }

    /// Drops tracks into the upcoming list at `dest` (relative to `upcoming`); they join the group they land in.
    mutating func insertUpcoming(_ tracks: [Track], at dest: Int) {
        if tracks.isEmpty { return }
        let base = max(pos + 1, 0)
        let d = min(max(dest, 0), max(items.count - base, 0))
        let flag: Bool = d > 0 ? items[base + d - 1].explicit : true
        let new = tracks.map { QItem(track: $0, explicit: flag, reason: nil) }
        items.insert(contentsOf: new, at: base + d)
        if pos < 0 { pos = 0 }
    }

    /// Appends auto-picked tracks to the end (station refills).
    mutating func append(picks: [(Track, String)]) {
        for p in picks { items.append(QItem(track: p.0, explicit: false, reason: p.1)) }
    }

    /// Indexes are relative to `upcoming`.
    mutating func removeUpcoming(_ idx: [Int]) {
        let base = pos + 1
        for i in Set(idx).sorted(by: >) {
            let a = base + i
            if i >= 0 && a < items.count { items.remove(at: a) }
        }
    }

    mutating func clearUpcoming() {
        if pos + 1 < items.count { items.removeSubrange((pos + 1)...) }
    }

    /// Indexes and `dest` are relative to `upcoming`. Moved items join the group they were dropped into.
    mutating func moveUpcoming(_ idx: [Int], to dest: Int) {
        let base = pos + 1
        if base > items.count { return }
        var up = Array(items[base...])
        let valid = Set(idx.filter { $0 >= 0 && $0 < up.count })
        if valid.isEmpty { return }
        let d = min(max(dest, 0), up.count)

        var moving: [QItem] = []
        for i in valid.sorted() { moving.append(up[i]) }
        var rest: [QItem] = []
        var insertAt = rest.count
        var found = false
        for (i, x) in up.enumerated() {
            if i == d && !found { insertAt = rest.count; found = true }
            if !valid.contains(i) { rest.append(x) }
        }
        if !found { insertAt = rest.count }

        // each moved item takes the flag of whatever now precedes it (or "explicit" at the very top)
        var flagBefore: Bool = insertAt > 0 ? rest[insertAt - 1].explicit : true
        for k in 0..<moving.count {
            moving[k].explicit = flagBefore
            flagBefore = moving[k].explicit
        }
        rest.insert(contentsOf: moving, at: insertAt)
        up = rest
        items.removeSubrange(base...)
        items.append(contentsOf: up)
    }

    /// Shuffles the non-explicit part of what is coming up. History and current track stay put.
    mutating func shuffleUpcoming() {
        let start = pos + 1 + explicitCount
        if start >= items.count - 1 { return }
        var tail = Array(items[start...])
        tail.shuffle()
        items.replaceSubrange(start..., with: tail)
        shuffle = true
    }

    /// Re-adds the context for "repeat all". Returns false if there is nothing to repeat.
    mutating func rewrap() -> Bool {
        if contextTracks.isEmpty { return false }
        var list = contextTracks
        if shuffle { list.shuffle() }
        for t in list { items.append(QItem(track: t, explicit: false, reason: nil)) }
        return true
    }

    /// Fills in details (e.g. YouTube titles) after they become known.
    mutating func update(track t: Track) {
        for i in 0..<items.count where items[i].track == t { items[i].track = t }
    }
}

// MARK: - Several independent queues

final class QueueStore {
    private(set) var queues: [QueueData] = []
    private(set) var activeID: String = ""

    private var url: URL { return Paths.support.appendingPathComponent("queues.json") }
    private var saveWork: DispatchWorkItem?
    private let io = DispatchQueue(label: "lp.queueio", qos: .utility)

    private struct File: Codable {
        var queues: [QueueData]
        var activeID: String
    }

    func load() {
        if let d = try? Data(contentsOf: url), let f = try? JSONDecoder().decode(File.self, from: d), !f.queues.isEmpty {
            queues = f.queues
            activeID = f.queues.contains(where: { $0.id == f.activeID }) ? f.activeID : f.queues[0].id
        } else {
            let q = QueueData.empty(name: "Main")
            queues = [q]
            activeID = q.id
        }
    }

    var active: QueueData {
        get { return queues.first(where: { $0.id == activeID }) ?? queues[0] }
        set {
            if let i = queues.firstIndex(where: { $0.id == newValue.id }) { queues[i] = newValue }
        }
    }

    func switchTo(_ id: String) {
        if queues.contains(where: { $0.id == id }) { activeID = id }
    }

    @discardableResult
    func create(name: String) -> QueueData {
        let q = QueueData.empty(name: name)
        queues.append(q)
        return q
    }

    func rename(_ id: String, to name: String) {
        if let i = queues.firstIndex(where: { $0.id == id }) { queues[i].name = name }
    }

    var activeIndex: Int { return queues.firstIndex(where: { $0.id == activeID }) ?? 0 }

    func delete(_ id: String) {
        if queues.count <= 1 { return }
        queues.removeAll { $0.id == id }
        if !queues.contains(where: { $0.id == activeID }) { activeID = queues[0].id }
    }

    /// Debounced write of the queue structure (position is saved separately, see savePosition).
    func scheduleSave() {
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: w)
    }

    func saveNow() {
        saveWork?.cancel()
        let file = File(queues: queues, activeID: activeID)
        let u = url
        io.async {
            if let d = try? JSONEncoder().encode(file) { try? d.write(to: u, options: .atomic) }
        }
    }

    func saveNowSync() {
        saveWork?.cancel()
        let file = File(queues: queues, activeID: activeID)
        if let d = try? JSONEncoder().encode(file) { try? d.write(to: url, options: .atomic) }
    }

    // playback position is tiny, so it lives in UserDefaults and is written often
    static func savePosition(queueID: String, position: Double) {
        let d = UserDefaults.standard
        d.set(queueID, forKey: "resumeQueue")
        d.set(position, forKey: "resumePos")
    }

    static func savedPosition(queueID: String) -> Double {
        let d = UserDefaults.standard
        if d.string(forKey: "resumeQueue") == queueID { return d.double(forKey: "resumePos") }
        return 0
    }
}
