import AppKit

final class EditorTabBar: NSView {
    static let height: CGFloat = 36

    struct Tab: Equatable {
        let title: String
        let edited: Bool
    }

    var onSelect: ((Int) -> Void)?
    var onClose: ((Int) -> Void)?
    var onDetach: ((Int, NSPoint) -> Void)?
    var onReorder: ((Int, Int) -> Void)?
    var onNewTab: (() -> Void)?

    private let scroll = NSScrollView()
    private let track = NSView()
    private let items = NSStackView()
    private var tabs: [Tab] = []
    private var selected = 0
    private var revealSelection = false
    private var pendingScrollX: CGFloat?

    init() {
        super.init(frame: .zero)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel("文稿标签页")
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false
        scroll.horizontalLineScroll = 48
        scroll.documentView = track
        scroll.autoresizingMask = [.width, .height]
        addSubview(scroll)
        items.orientation = .horizontal
        items.alignment = .centerY
        items.spacing = 4
        track.addSubview(items)
    }

    required init?(coder: NSCoder) { fatalError("LuType builds tabs programmatically.") }

    override var isOpaque: Bool { true }

    func update(_ tabs: [Tab], selected: Int) {
        guard self.tabs != tabs || self.selected != selected else { return }
        revealSelection = self.selected != selected || self.tabs.count != tabs.count
        self.tabs = tabs
        self.selected = selected
        for item in items.arrangedSubviews { item.removeFromSuperview() }
        for (index, tab) in tabs.enumerated() {
            let title = tab.edited ? "\(tab.title) •" : tab.title
            let button = TabButton(title: title, target: self, action: #selector(selectTab(_:)))
            button.tag = index
            button.toolTip = title
            button.setAccessibilityRole(.radioButton)
            button.setAccessibilityLabel(tab.edited ? "\(tab.title)，已编辑" : tab.title)
            button.setAccessibilityValue(index == selected ? 1 : 0)
            button.font = .systemFont(ofSize: 12, weight: index == selected ? .semibold : .regular)
            button.alignment = .left
            button.lineBreakMode = .byTruncatingTail
            button.isBordered = false
            button.bar = self
            let close = icon("xmark", label: "关闭 \(tab.title)", action: #selector(closeTab(_:)))
            close.tag = index
            close.contentTintColor = .secondaryLabelColor
            let item = NSView()
            item.wantsLayer = true
            item.layer?.cornerRadius = 5
            item.layer?.masksToBounds = true
            if index == selected {
                effectiveAppearance.performAsCurrentDrawingAppearance {
                    item.layer?.backgroundColor = EditorPalette.codePanel.cgColor
                }
            }
            button.translatesAutoresizingMaskIntoConstraints = false
            close.translatesAutoresizingMaskIntoConstraints = false
            item.addSubview(button)
            item.addSubview(close)
            let labelWidth = (title as NSString).size(withAttributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold)
            ]).width
            let width = min(200, max(82, ceil(labelWidth) + 31))
            NSLayoutConstraint.activate([
                item.widthAnchor.constraint(equalToConstant: width),
                item.heightAnchor.constraint(equalToConstant: 26),
                button.leadingAnchor.constraint(equalTo: item.leadingAnchor, constant: 9),
                button.topAnchor.constraint(equalTo: item.topAnchor),
                button.bottomAnchor.constraint(equalTo: item.bottomAnchor),
                button.trailingAnchor.constraint(equalTo: close.leadingAnchor, constant: -2),
                close.trailingAnchor.constraint(equalTo: item.trailingAnchor, constant: -3),
                close.centerYAnchor.constraint(equalTo: item.centerYAnchor),
                close.widthAnchor.constraint(equalToConstant: 20),
                close.heightAnchor.constraint(equalToConstant: 24)
            ])
            items.addArrangedSubview(item)
        }
        let add = icon("plus", label: "新建文稿标签页", action: #selector(newTab))
        add.widthAnchor.constraint(equalToConstant: 25).isActive = true
        add.heightAnchor.constraint(equalToConstant: 26).isActive = true
        items.addArrangedSubview(add)
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        let width = items.fittingSize.width
        track.frame.size = NSSize(width: max(bounds.width, width + 16), height: bounds.height)
        items.frame = NSRect(x: 8, y: 4, width: width, height: 26)
        items.layoutSubtreeIfNeeded()
        if let x = pendingScrollX {
            let clip = scroll.contentView
            var viewport = clip.bounds
            viewport.origin.x = x
            clip.scroll(to: clip.constrainBoundsRect(viewport).origin)
            scroll.reflectScrolledClipView(clip)
            pendingScrollX = nil
        }
        if revealSelection, items.arrangedSubviews.indices.contains(selected) {
            let item = items.arrangedSubviews[selected]
            let extent = selected == items.arrangedSubviews.count - 2
                ? item.frame.union(items.arrangedSubviews[selected + 1].frame) : item.frame
            track.scrollToVisible(items.convert(extent, to: track).insetBy(dx: -8, dy: 0))
            revealSelection = false
        }
    }

    func inheritScrollPosition(from previous: EditorTabBar) {
        guard !previous.isHidden, previous.track.bounds.width > previous.scroll.contentSize.width else { return }
        pendingScrollX = previous.scroll.contentView.bounds.minX
        revealSelection = true
        needsLayout = true
    }

    override func draw(_ dirtyRect: NSRect) {
        EditorPalette.paper.setFill()
        bounds.fill()
        EditorPalette.rule.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1 / (window?.backingScaleFactor ?? 2)).fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if items.arrangedSubviews.indices.contains(selected) {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                items.arrangedSubviews[selected].layer?.backgroundColor = EditorPalette.codePanel.cgColor
            }
        }
    }

    private func icon(_ name: String, label: String, action: Selector) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: name, accessibilityDescription: label) ?? NSImage(),
                              target: self, action: action)
        button.title = ""
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.symbolConfiguration = .init(pointSize: 11, weight: .medium)
        button.toolTip = label
        button.setAccessibilityLabel(label)
        return button
    }

    @objc private func selectTab(_ sender: NSButton) { onSelect?(sender.tag) }
    @objc private func closeTab(_ sender: NSButton) { onClose?(sender.tag) }
    @objc private func newTab() { onNewTab?() }

    private final class TabButton: NSButton {
        weak var bar: EditorTabBar?
        private var pressed = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            pressed = true
            highlight(true)
        }

        override func mouseDragged(with event: NSEvent) {
            highlight(bounds.contains(convert(event.locationInWindow, from: nil)))
        }

        override func mouseUp(with event: NSEvent) {
            guard pressed else { return }
            pressed = false
            highlight(false)
            guard let bar, let window else { return }
            let drop = bar.convert(event.locationInWindow, from: nil)
            if !bar.bounds.insetBy(dx: -40, dy: -32).contains(drop) {
                bar.onDetach?(tag, window.convertPoint(toScreen: event.locationInWindow))
            } else if bounds.contains(convert(event.locationInWindow, from: nil)) {
                sendAction(action, to: target)
            } else if bar.bounds.contains(drop) {
                let position = bar.items.convert(drop, from: bar)
                if let index = bar.items.arrangedSubviews.prefix(bar.tabs.count).firstIndex(where: {
                    $0.frame.contains(position)
                }), index != tag {
                    bar.onReorder?(tag, index)
                }
            }
        }
    }
}
