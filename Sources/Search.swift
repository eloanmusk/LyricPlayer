import AppKit
import QuartzCore

// MARK: - A glassy pill search bar (optional scope switch on the right)

final class ScopePill: FlippedView {
    var onClick: (() -> Void)?
    private let l = makeLabel(12, weight: .semibold)
    var selected = false { didSet { style() } }

    init(title: String) {
        super.init(frame: .zero)
        wantsLayer = true
        l.stringValue = title
        l.sizeToFit()
        addSubview(l)
        style()
        frame = NSRect(x: 0, y: 0, width: l.frame.width + 22, height: 26)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func style() {
        layer?.backgroundColor = selected ? Theme.accentDeep.withAlphaComponent(0.9).cgColor : NSColor.clear.cgColor
        l.textColor = selected ? .white : Theme.dim
    }

    override var mouseDownCanMoveWindow: Bool { return false }
    override func mouseDown(with event: NSEvent) { onClick?() }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
        l.frame = NSRect(x: 11, y: (bounds.height - l.frame.height) / 2, width: l.frame.width, height: l.frame.height)
    }
}

final class FocusField: NSTextField {
    var onFocus: (() -> Void)?
    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocus?() }
        return ok
    }
}

final class SearchBar: FlippedView, NSTextFieldDelegate {
    var onChange: ((String) -> Void)?
    var onSubmit: ((String) -> Void)?
    var onScope: ((Int) -> Void)?
    var onNavigate: ((Int) -> Void)?
    var onEscape: (() -> Void)?
    var onFocusChange: ((Bool) -> Void)?
    private(set) var scope = 0
    /// Minimal look for the full-screen player: quiet until it is used.
    var minimal = false { didSet { styleFocus(); needsLayout = true } }
    var isEditing: Bool { return focused }

    private let icon = NSImageView()
    private let field = FocusField()
    private let clear = IconButton(symbol: "xmark.circle.fill", size: 14)
    private let scopeBox = FlippedView()
    private var pills: [ScopePill] = []
    private var focused = false { didSet { styleFocus(); onFocusChange?(focused) } }

    var placeholder: String { didSet { applyPlaceholder() } }

    var stringValue: String {
        get { return field.stringValue }
        set {
            field.stringValue = newValue
            clear.isHidden = newValue.isEmpty
        }
    }

    init(placeholder: String, scopes: [String] = []) {
        self.placeholder = placeholder
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 1, alpha: 0.07).cgColor
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(white: 1, alpha: 0.14).cgColor
        layer?.shadowColor = Theme.accent.cgColor
        layer?.shadowOffset = .zero
        layer?.shadowRadius = 10
        layer?.shadowOpacity = 0

        icon.image = symbolImage("magnifyingglass", size: 14, weight: .semibold)
        icon.contentTintColor = Theme.dim
        addSubview(icon)

        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 14, weight: .medium)
        field.textColor = .white
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = self
        field.onFocus = { [weak self] in self?.focused = true }
        field.target = self
        field.action = #selector(enter)
        addSubview(field)
        applyPlaceholder()

        clear.tint = Theme.dim
        clear.isHidden = true
        clear.target = self
        clear.action = #selector(tapClear)
        addSubview(clear)

        if !scopes.isEmpty {
            addSubview(scopeBox)
            scopeBox.wantsLayer = true
            scopeBox.layer?.backgroundColor = NSColor(white: 0, alpha: 0.25).cgColor
            for (i, t) in scopes.enumerated() {
                let p = ScopePill(title: t)
                p.selected = i == 0
                p.onClick = { [weak self] in self?.setScope(i) }
                scopeBox.addSubview(p)
                pills.append(p)
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func applyPlaceholder() {
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
            .foregroundColor: NSColor(white: 1, alpha: 0.42),
            .font: NSFont.systemFont(ofSize: 14, weight: .medium)
        ])
    }

    private func styleFocus() {
        let restBorder: CGFloat = minimal ? 0.08 : 0.14
        let restFill: CGFloat = minimal ? 0.03 : 0.07
        layer?.borderColor = focused ? Theme.accent.withAlphaComponent(0.85).cgColor : NSColor(white: 1, alpha: restBorder).cgColor
        layer?.backgroundColor = NSColor(white: 1, alpha: focused ? 0.11 : restFill).cgColor
        layer?.shadowOpacity = focused ? 0.55 : 0
        icon.contentTintColor = focused ? Theme.accent : Theme.dim
    }

    func setScope(_ i: Int) {
        scope = i
        for (k, p) in pills.enumerated() { p.selected = k == i }
        onScope?(i)
    }

    func focus() { window?.makeFirstResponder(field) }

    @objc private func enter() { onSubmit?(field.stringValue) }

    @objc private func tapClear() {
        field.stringValue = ""
        clear.isHidden = true
        onChange?("")
        focus()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.moveDown(_:)): onNavigate?(1); return true
        case #selector(NSResponder.moveUp(_:)): onNavigate?(-1); return true
        case #selector(NSResponder.insertNewline(_:)): onSubmit?(field.stringValue); return true
        case #selector(NSResponder.cancelOperation(_:)): onEscape?(); return true
        default: return false
        }
    }

    func blur() { if window?.firstResponder === field.currentEditor() { window?.makeFirstResponder(nil) } }

    func controlTextDidBeginEditing(_ obj: Notification) { focused = true }
    func controlTextDidEndEditing(_ obj: Notification) { focused = false }
    func controlTextDidChange(_ obj: Notification) {
        clear.isHidden = field.stringValue.isEmpty
        onChange?(field.stringValue)
    }

    override var mouseDownCanMoveWindow: Bool { return false }
    override func mouseDown(with event: NSEvent) { focus() }

    override func layout() {
        super.layout()
        let W = bounds.width, H = bounds.height
        layer?.cornerRadius = H / 2
        icon.frame = NSRect(x: 16, y: (H - 18) / 2, width: 18, height: 18)
        var right = W - 8
        if !pills.isEmpty {
            var total: CGFloat = 4
            for p in pills { total += p.frame.width }
            let bh: CGFloat = 30
            scopeBox.frame = NSRect(x: W - 8 - total, y: (H - bh) / 2, width: total, height: bh)
            scopeBox.layer?.cornerRadius = bh / 2
            var x: CGFloat = 2
            for p in pills {
                p.frame = NSRect(x: x, y: 2, width: p.frame.width, height: bh - 4)
                x += p.frame.width
            }
            right = scopeBox.frame.minX - 8
        }
        clear.frame = NSRect(x: right - 26, y: (H - 24) / 2, width: 24, height: 24)
        let fh: CGFloat = 20
        field.frame = NSRect(x: 44, y: (H - fh) / 2, width: max(right - 30 - 44, 40), height: fh)
    }
}
