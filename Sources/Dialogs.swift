import AppKit

// MARK: - Toast

final class Toast: NSView {
    private let label = makeLabel(13, weight: .medium)
    private static var current: Toast?

    static func show(in host: NSView, _ text: String) {
        current?.removeFromSuperview()
        let t = Toast(text: text)
        current = t
        host.addSubview(t)
        let w = min(max(t.label.attributedStringValue.size().width + 40, 120), host.bounds.width - 40)
        t.frame = NSRect(x: (host.bounds.width - w) / 2, y: host.bounds.height - 120, width: w, height: 38)
        t.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]
        t.alphaValue = 0
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.2
            t.animator().alphaValue = 1
        }, completionHandler: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { [weak t] in
            guard let t = t else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.35
                t.animator().alphaValue = 0
            }, completionHandler: {
                t.removeFromSuperview()
                if Toast.current === t { Toast.current = nil }
            })
        }
    }

    private init(text: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 19
        layer?.backgroundColor = NSColor(srgbRed: 0.10, green: 0.10, blue: 0.30, alpha: 0.94).cgColor
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(white: 1, alpha: 0.18).cgColor
        label.stringValue = text
        label.alignment = .center
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: 16, y: (bounds.height - 18) / 2, width: max(bounds.width - 32, 10), height: 18)
    }
}

// MARK: - Dialogs

enum Dialogs {
    static func prompt(title: String, message: String, initial: String = "", ok: String = "OK") -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = initial
        alert.accessoryView = field
        alert.addButton(withTitle: ok)
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let s = field.stringValue.trimmed
        return s.isEmpty ? nil : s
    }

    static func info(_ title: String, _ message: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        a.runModal()
    }

    private static let opTitles = ["≥", "≤", "=", "contains"]
    private static let opCodes = [">=", "<=", "=", "contains"]
    private static let sortTitles = ["Title", "Most played", "Recently added", "Recently played", "Random"]
    private static let sortCodes = ["title", "plays", "added", "lastPlayed", "random"]

    /// Rule editor for smart playlists. Returns nil when cancelled.
    static func editSmart(_ existing: Playlist?) -> Playlist? {
        let alert = NSAlert()
        alert.messageText = existing == nil ? "New Smart Playlist" : "Edit Smart Playlist"
        alert.informativeText = "Songs that match every rule are included automatically and the list updates as you listen.\nUse 1 / 0 for yes / no fields."

        let W: CGFloat = 520
        let H: CGFloat = 250
        let root = NSView(frame: NSRect(x: 0, y: 0, width: W, height: H))

        let nameLabel = NSTextField(labelWithString: "Name")
        nameLabel.frame = NSRect(x: 0, y: H - 28, width: 60, height: 20)
        let nameField = NSTextField(frame: NSRect(x: 64, y: H - 30, width: W - 64, height: 24))
        nameField.stringValue = existing?.name ?? ""
        nameField.placeholderString = "Smart playlist"
        root.addSubview(nameLabel)
        root.addSubview(nameField)

        var fieldChoices: [String] = ["(not used)"]
        for f in SmartField.allCases { fieldChoices.append(f.label) }
        let rules: [SmartRule] = existing?.rules ?? []

        var fieldPops: [NSPopUpButton] = []
        var opPops: [NSPopUpButton] = []
        var valueFields: [NSTextField] = []
        for k in 0..<4 {
            let y = H - 72 - CGFloat(k) * 38
            let fp = NSPopUpButton(frame: NSRect(x: 0, y: y, width: 200, height: 26), pullsDown: false)
            fp.addItems(withTitles: fieldChoices)
            let op = NSPopUpButton(frame: NSRect(x: 206, y: y, width: 92, height: 26), pullsDown: false)
            op.addItems(withTitles: opTitles)
            let vf = NSTextField(frame: NSRect(x: 304, y: y + 1, width: W - 304, height: 24))
            vf.placeholderString = "value"
            if k < rules.count {
                let r = rules[k]
                if let f = SmartField(rawValue: r.field), let idx = SmartField.allCases.firstIndex(of: f) {
                    fp.selectItem(at: idx + 1)
                }
                if let oi = opCodes.firstIndex(of: r.op) { op.selectItem(at: oi) }
                vf.stringValue = r.value
            }
            root.addSubview(fp)
            root.addSubview(op)
            root.addSubview(vf)
            fieldPops.append(fp)
            opPops.append(op)
            valueFields.append(vf)
        }

        let sortLabel = NSTextField(labelWithString: "Sort by")
        sortLabel.frame = NSRect(x: 0, y: 6, width: 56, height: 20)
        let sortPop = NSPopUpButton(frame: NSRect(x: 60, y: 2, width: 170, height: 26), pullsDown: false)
        sortPop.addItems(withTitles: sortTitles)
        if let e = existing, let si = sortCodes.firstIndex(of: e.sort) { sortPop.selectItem(at: si) }
        let limitLabel = NSTextField(labelWithString: "Limit (0 = all)")
        limitLabel.frame = NSRect(x: 260, y: 6, width: 100, height: 20)
        let limitField = NSTextField(frame: NSRect(x: 364, y: 4, width: 70, height: 24))
        limitField.stringValue = String(existing?.limit ?? 0)
        root.addSubview(sortLabel)
        root.addSubview(sortPop)
        root.addSubview(limitLabel)
        root.addSubview(limitField)

        alert.accessoryView = root
        alert.addButton(withTitle: existing == nil ? "Create" : "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = nameField
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }

        var out: [SmartRule] = []
        for k in 0..<4 {
            let fi = fieldPops[k].indexOfSelectedItem
            let v = valueFields[k].stringValue.trimmed
            if fi <= 0 || v.isEmpty { continue }
            let field = SmartField.allCases[fi - 1]
            let oi = max(opPops[k].indexOfSelectedItem, 0)
            var code = opCodes[oi]
            if field.isText && code != "=" { code = "contains" }
            out.append(SmartRule(field: field.rawValue, op: code, value: v))
        }
        let name: String = nameField.stringValue.trimmed.isEmpty ? "Smart Playlist" : nameField.stringValue.trimmed
        let sort = sortCodes[max(sortPop.indexOfSelectedItem, 0)]
        let limit = max(Int(limitField.stringValue.trimmed) ?? 0, 0)

        if var p = existing {
            p.name = name
            p.rules = out
            p.sort = sort
            p.limit = limit
            return p
        }
        return Playlist.newSmart(name: name, rules: out, sort: sort, limit: limit)
    }
}
