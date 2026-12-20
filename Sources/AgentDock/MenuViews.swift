import AppKit

/// Menu item that runs a closure.
final class ActionItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, checked: Bool = false, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        state = checked ? .on : .off
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() { handler() }
}

/// A menu row with a volume slider between a quiet and a loud speaker, like Control Center's.
/// It reports where it was let go (not every step of the drag), so each change can play a preview.
final class VolumeSliderView: NSView {
    private let slider: NSSlider
    private let onChange: (Double) -> Void

    init(value: Double, enabled: Bool, onChange: @escaping (Double) -> Void) {
        self.onChange = onChange
        slider = NSSlider(value: value, minValue: 0, maxValue: 1, target: nil, action: nil)
        let w: CGFloat = 230, h: CGFloat = 28, inset: CGFloat = 20, icon: CGFloat = 18, gap: CGFloat = 6
        super.init(frame: NSRect(x: 0, y: 0, width: w, height: h))
        autoresizingMask = [.width]   // the menu widens it to its own width

        func speaker(_ symbol: String, x: CGFloat, _ mask: NSView.AutoresizingMask) -> NSImageView {
            let v = NSImageView(frame: NSRect(x: x, y: (h - icon) / 2, width: icon, height: icon))
            v.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            v.symbolConfiguration = .init(pointSize: 12, weight: .regular)
            v.contentTintColor = enabled ? .secondaryLabelColor : .tertiaryLabelColor
            v.autoresizingMask = mask
            addSubview(v)
            return v
        }
        _ = speaker("speaker.fill", x: inset, [.maxXMargin])
        _ = speaker("speaker.wave.3.fill", x: w - inset - icon, [.minXMargin])

        let x = inset + icon + gap
        slider.frame = NSRect(x: x, y: (h - 20) / 2, width: w - 2 * x, height: 20)
        slider.autoresizingMask = [.width]
        slider.isContinuous = false
        slider.isEnabled = enabled
        slider.target = self
        slider.action = #selector(changed)
        slider.setAccessibilityLabel("Sound volume")
        addSubview(slider)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func changed() { onChange(slider.doubleValue) }
}

/// One sound in a sound menu, drawn like a normal menu item with a ▶ at the end. Clicking the name
/// chooses it and closes the menu, as a normal item would; clicking ▶ only plays it, and the menu stays
/// open so you can listen to a few.
final class SoundRowView: NSView {
    /// The height macOS gives a plain menu item.
    static let rowHeight: CGFloat = {
        let m = NSMenu()
        m.addItem(withTitle: "A", action: nil, keyEquivalent: "")
        let one = m.size.height
        m.addItem(withTitle: "B", action: nil, keyEquivalent: "")
        return max(18, m.size.height - one)
    }()

    static let inset: CGFloat = 5       // the highlight's gap from the menu's edges
    static let textX: CGFloat = 30      // where item titles start, after the checkmark column
    static let playSize: CGFloat = 16

    private let title: String
    private let checked: Bool
    private let onChoose: () -> Void
    private let onPreview: (() -> Void)?
    private var overPlay = false

    init(title: String, checked: Bool, onChoose: @escaping () -> Void, onPreview: (() -> Void)?) {
        self.title = title
        self.checked = checked
        self.onChoose = onChoose
        self.onPreview = onPreview
        let font = NSFont.menuFont(ofSize: 0)
        let textW = (title as NSString).size(withAttributes: [.font: font]).width
        let w = Self.textX + ceil(textW) + 24 + (onPreview == nil ? 0 : Self.playSize + 8)
        super.init(frame: NSRect(x: 0, y: 0, width: w, height: Self.rowHeight))
        autoresizingMask = [.width]
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.menuItem)
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private var highlighted: Bool { enclosingMenuItem?.isHighlighted ?? false }

    private var playRect: NSRect {
        guard onPreview != nil else { return .zero }
        let s = Self.playSize
        return NSRect(x: bounds.maxX - 15 - s, y: (bounds.height - s) / 2, width: s, height: s)
    }

    override func draw(_ dirtyRect: NSRect) {
        let lit = highlighted
        if lit {
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: Self.inset, dy: 0), xRadius: 6, yRadius: 6).fill()
        }
        let ink: NSColor = lit ? .selectedMenuItemTextColor : .labelColor
        let font = NSFont.menuFont(ofSize: 0)
        if checked, let check = Self.symbol("checkmark", ink, pointSize: font.pointSize - 1, weight: .semibold) {
            check.draw(in: NSRect(x: Self.textX - 4 - check.size.width, y: (bounds.height - check.size.height) / 2,
                                  width: check.size.width, height: check.size.height))
        }
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
        let size = (title as NSString).size(withAttributes: attrs)
        (title as NSString).draw(at: NSPoint(x: Self.textX, y: ((bounds.height - size.height) / 2).rounded()), withAttributes: attrs)
        if onPreview != nil {
            let r = playRect
            let tint: NSColor = lit ? .selectedMenuItemTextColor : .secondaryLabelColor
            if let play = Self.symbol(overPlay ? "play.circle.fill" : "play.circle", tint, pointSize: r.width - 2, weight: .regular) {
                play.draw(in: NSRect(x: r.midX - play.size.width / 2, y: r.midY - play.size.height / 2,
                                     width: play.size.width, height: play.size.height))
            }
        }
    }

    private static func symbol(_ name: String, _ color: NSColor, pointSize: CGFloat, weight: NSFont.Weight) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: weight).applying(.init(paletteColors: [color])))
    }

    private func updateOverPlay(_ e: NSEvent?) {
        let over = e.map { playRect.insetBy(dx: -4, dy: -3).contains(convert($0.locationInWindow, from: nil)) } ?? false
        if over != overPlay {
            overPlay = over
            needsDisplay = true
        }
    }

    override func mouseMoved(with e: NSEvent) { updateOverPlay(e) }
    override func mouseEntered(with e: NSEvent) { updateOverPlay(e) }
    override func mouseExited(with e: NSEvent) { updateOverPlay(nil) }
    override func mouseDown(with e: NSEvent) {}

    override func mouseUp(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        guard bounds.contains(p) else { return }
        if let onPreview, playRect.insetBy(dx: -4, dy: -3).contains(p) {
            onPreview()
        } else {
            choose()
        }
    }

    override func accessibilityPerformPress() -> Bool {
        choose()
        return true
    }

    private func choose() {
        var root = enclosingMenuItem?.menu
        while let up = root?.supermenu { root = up }
        root?.cancelTracking()
        onChoose()
    }
}
