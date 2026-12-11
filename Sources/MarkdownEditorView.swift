import AppKit

enum EditorPalette {
    static let paper = color(light: 0.992, dark: 0.12)
    static let sidebar = color(light: 0.969, dark: 0.15)
    static let ink = color(light: 0.19, dark: 0.88)
    static let rule = color(light: 0.89, dark: 0.28)
    static let link = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua {
            return NSColor(srgbRed: 0.42, green: 0.67, blue: 0.96, alpha: 1)
        }
        return NSColor(srgbRed: 0.23, green: 0.49, blue: 0.80, alpha: 1)
    }

    static let codePanel = codeColor(light: "#F2F5F8", dark: "#222832")
    static let codeBorder = codeColor(light: "#DEE4EB", dark: "#3C4654")

    static func codeColor(light: String, dark: String) -> NSColor {
        NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            let rgb = Int(hex.dropFirst(), radix: 16) ?? 0
            return NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
    }

    private static func color(light: CGFloat, dark: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            NSColor(white: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light, alpha: 1)
        }
    }
}

final class MarkdownEditorView: NSTextView {
    struct Decoration {
        let range: NSRange
        let kind: Kind

        enum Kind {
            case headingRule
            case listMarker(String)
            case imageRow(ImageRow)
        }
    }

    struct ImageRow {
        let range: NSRange
        var images: [NSImage]
        static let spacing: CGFloat = 5

        func height(maximumWidth: CGFloat) -> CGFloat {
            images.reduce(0) { height, image in
                height + MarkdownImage.displaySize(of: image, maximumWidth: maximumWidth).height + Self.spacing
            }
        }
    }

    var codeBlocks: [MarkdownCodeBlock] = [] { didSet { needsDisplay = true } }
    var codeAction: ((MarkdownCodeBlock, Bool, NSPoint) -> Void)?
    var pasteAssets: ((NSPasteboard) -> Bool)?

    var decorations: [Decoration] = [] { didSet { needsDisplay = true } }
    var htmlRows: [Int: [MarkdownHTMLEmbed]] = [:] { didSet { needsLayout = true } }
    var htmlRowSpacing: CGFloat = 0
    private struct HTMLViewID: Hashable {
        let embed: MarkdownHTMLEmbed
        let occurrence: Int
    }
    private var htmlViews: [HTMLViewID: MarkdownHTMLView] = [:]
    private var positioningHTML = false
    var syntaxVisibilityDidChange: (() -> Void)?
    private(set) var revealsSyntax = false
    var preservesSyntaxOnResign = false

    static func makeScrollView() -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        let editor = MarkdownEditorView(frame: NSRect(origin: .zero, size: scroll.contentSize), textContainer: container)
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        scroll.documentView = editor
        return scroll
    }

    override func mouseDown(with event: NSEvent) {
        guard isEditable else {
            super.mouseDown(with: event)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        for block in visibleCodeBlocks(in: NSRect(origin: point, size: NSSize(width: 1, height: 1))) {
            guard let header = codeHeader(for: block), header.contains(point) else { continue }
            let buttons = codeButtons(in: header)
            if buttons.copy.contains(point) {
                codeAction?(block, true, point)
                return
            }
            if buttons.language.contains(point) {
                codeAction?(block, false, NSPoint(x: buttons.language.minX, y: buttons.language.maxY))
                return
            }
        }
        if let url = link(at: point) {
            if event.modifierFlags.contains(.option) {
                window?.makeFirstResponder(self)
                setSelectedRange(NSRange(location: characterIndexForInsertion(at: point), length: 0))
                setSyntaxVisible(true)
            } else {
                NSWorkspace.shared.open(url)
            }
            return
        }
        super.mouseDown(with: event)
        setSyntaxVisible(true)
    }

    override func keyDown(with event: NSEvent) {
        setSyntaxVisible(true)
        super.keyDown(with: event)
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), pasteAssets != nil, MarkdownAsset.canRead(.general) {
            return true
        }
        return super.validateUserInterfaceItem(item)
    }

    override func paste(_ sender: Any?) {
        if pasteAssets?(.general) == true { return }
        super.paste(sender)
    }

    func insertAssetReferences(_ references: String) {
        insertText(references, replacementRange: selectedRange())
        setSyntaxVisible(false)
    }

    override func didChangeText() {
        super.didChangeText()
        setSyntaxVisible(true)
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        if !preservesSyntaxOnResign { setSyntaxVisible(false) }
        return true
    }

    private func setSyntaxVisible(_ visible: Bool) {
        guard revealsSyntax != visible else { return }
        revealsSyntax = visible
        syntaxVisibilityDidChange?()
    }

    private func link(at point: NSPoint) -> URL? {
        guard let layout = layoutManager, let container = textContainer, let storage = textStorage else { return nil }
        let origin = textContainerOrigin
        let relativePoint = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
        let glyph = layout.glyphIndex(for: relativePoint, in: container)
        guard glyph < layout.numberOfGlyphs,
              layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
                .contains(relativePoint) else { return nil }
        let index = layout.characterIndexForGlyph(at: glyph)
        return storage.attribute(.link, at: index, effectiveRange: nil) as? URL
    }

    private func visibleCodeBlocks(in rect: NSRect) -> [MarkdownCodeBlock] {
        guard !codeBlocks.isEmpty, let layout = layoutManager, let container = textContainer else { return [] }
        let origin = textContainerOrigin
        let band = NSRect(x: 0, y: rect.minY - origin.y, width: container.containerSize.width, height: rect.height)
        let glyphs = layout.glyphRange(forBoundingRect: band, in: container)
        let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let length = (string as NSString).length
        return codeBlocks.filter { NSMaxRange($0.range) <= length && NSIntersectionRange($0.range, characters).length > 0 }
    }

    override func layout() {
        super.layout()
        guard !positioningHTML, !htmlRows.isEmpty || !htmlViews.isEmpty, let layout = layoutManager else { return }
        positioningHTML = true
        defer { positioningHTML = false }
        var occurrences: [MarkdownHTMLEmbed: Int] = [:]
        var used: Set<HTMLViewID> = []
        let length = (string as NSString).length
        let origin = textContainerOrigin
        let visible = visibleRect
        let rowHeight = MarkdownHTMLEmbed.height + htmlRowSpacing
        for (anchor, embeds) in htmlRows.sorted(by: { $0.key < $1.key }) where anchor < length {
            layout.ensureLayout(forCharacterRange: NSRange(location: anchor, length: 1))
            let glyph = layout.glyphIndexForCharacter(at: anchor)
            guard glyph < layout.numberOfGlyphs else { continue }
            let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            var y = origin.y + line.maxY - rowHeight * CGFloat(embeds.count)
            for embed in embeds {
                let occurrence = occurrences[embed, default: 0]
                occurrences[embed] = occurrence + 1
                let id = HTMLViewID(embed: embed, occurrence: occurrence)
                used.insert(id)
                let frame = NSRect(x: origin.x + line.minX, y: y, width: line.width,
                                   height: MarkdownHTMLEmbed.height)
                y += rowHeight
                guard !frame.isEmpty, frame.intersects(visible) else {
                    htmlViews[id]?.isHidden = true
                    continue
                }
                if let webView = htmlViews[id] {
                    webView.frame = frame
                    webView.isHidden = false
                } else {
                    let webView = MarkdownHTMLView(embed: embed)
                    webView.frame = frame
                    htmlViews[id] = webView
                    addSubview(webView)
                }
            }
        }
        for id in Set(htmlViews.keys).subtracting(used) {
            htmlViews.removeValue(forKey: id)?.removeFromSuperview()
        }
    }

    private func codeRect(for range: NSRange) -> NSRect? {
        guard range.length > 0, let layout = layoutManager, let container = textContainer else { return nil }
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        let first = layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
        let last = layout.lineFragmentRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil)
        return NSRect(x: textContainerOrigin.x, y: first.minY + textContainerOrigin.y,
                      width: container.containerSize.width, height: last.maxY - first.minY)
    }

    private func codeHeader(for block: MarkdownCodeBlock) -> NSRect? {
        guard let opening = block.opening else { return nil }
        if revealsSyntax, NSIntersectionRange((string as NSString).lineRange(for: selectedRange()), opening).length > 0 {
            return nil
        }
        return codeRect(for: opening)
    }

    private func codeButtons(in rect: NSRect) -> (language: NSRect, copy: NSRect) {
        let width = min(132, max(40, rect.width - 62))
        return (NSRect(x: rect.minX + 6, y: rect.minY + 4, width: width, height: rect.height - 8),
                NSRect(x: rect.maxX - 50, y: rect.minY + 4, width: 44, height: rect.height - 8))
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        for block in visibleCodeBlocks(in: rect) {
            guard let panel = codeRect(for: block.range), panel.intersects(rect) else { continue }
            let path = NSBezierPath(roundedRect: panel.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
            EditorPalette.codePanel.setFill()
            path.fill()
            EditorPalette.codeBorder.setStroke()
            path.stroke()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        for block in visibleCodeBlocks(in: dirtyRect) {
            guard let header = codeHeader(for: block), header.intersects(dirtyRect) else { continue }
            let buttons = codeButtons(in: header)
            let tag = block.language == .text && !block.languageTag.isEmpty &&
                !["text", "plain", "plaintext", "txt"].contains(block.languageTag.lowercased())
                ? block.languageTag : block.language.title
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .medium),
                                                              .foregroundColor: EditorPalette.ink]
            ("\(String(tag.prefix(15)))  ▾" as NSString).draw(in: buttons.language.insetBy(dx: 6, dy: 4),
                                                             withAttributes: attributes)
            ("复制" as NSString).draw(in: buttons.copy.insetBy(dx: 6, dy: 4), withAttributes: attributes)
            EditorPalette.codeBorder.setFill()
            NSRect(x: header.minX + 1, y: header.maxY - 1, width: header.width - 2, height: 1).fill()
        }
        guard !decorations.isEmpty, let layout = layoutManager, let container = textContainer else { return }
        let origin = textContainerOrigin
        let visibleGlyphs = layout.glyphRange(forBoundingRect: dirtyRect.offsetBy(dx: -origin.x, dy: -origin.y),
                                              in: container)
        let visibleText = layout.characterRange(forGlyphRange: visibleGlyphs, actualGlyphRange: nil)
        for decoration in decorations where NSIntersectionRange(decoration.range, visibleText).length > 0 {
            let glyphs = layout.glyphRange(forCharacterRange: decoration.range, actualCharacterRange: nil)
            guard glyphs.length > 0 else { continue }
            switch decoration.kind {
            case .headingRule:
                let lastLine = layout.lineFragmentRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil)
                EditorPalette.rule.setFill()
                let pixel = 1 / (window?.backingScaleFactor ?? 2)
                NSRect(x: origin.x, y: floor(lastLine.maxY + origin.y), width: container.containerSize.width,
                       height: pixel).fill()
            case let .imageRow(row):
                let line = layout.lineFragmentRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil)
                let width = line.width
                let htmlHeight = CGFloat(htmlRows[NSMaxRange(row.range) - 1]?.count ?? 0) *
                    (MarkdownHTMLEmbed.height + htmlRowSpacing)
                var y = origin.y + line.maxY - row.height(maximumWidth: width) - htmlHeight
                for image in row.images {
                    let size = MarkdownImage.displaySize(of: image, maximumWidth: width)
                    image.draw(in: NSRect(origin: NSPoint(x: origin.x + line.minX, y: y), size: size),
                               from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                    y += size.height + ImageRow.spacing
                }
            case let .listMarker(marker):
                let line = layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
                let text = layout.location(forGlyphAt: glyphs.location)
                let baseline = text.y + line.minY + origin.y
                let textStart = origin.x + line.minX + text.x
                if marker == "•" {
                    EditorPalette.ink.setFill()
                    NSBezierPath(ovalIn: NSRect(x: textStart - 18, y: baseline - 9, width: 6, height: 6)).fill()
                } else {
                    let font = NSFont.systemFont(ofSize: 16)
                    let label = NSAttributedString(string: marker, attributes: [
                        .font: font, .foregroundColor: EditorPalette.ink
                    ])
                    label.draw(at: NSPoint(x: textStart - 9 - label.size().width, y: baseline - font.ascender))
                }
            }
        }
    }
}
