import AppKit

final class InlineMarkdownDisplay: NSObject, NSLayoutManagerDelegate {
    private var hiddenCharacters = IndexSet()
    private var isRestyling = false
    private var imageRows: [Int: MarkdownEditorView.ImageRow] = [:]
    private var imageReferences: [MarkdownImage.Reference] = []
    private var images: [(range: NSRange, image: NSImage)] = []
    private var embeds: [(range: NSRange, embed: MarkdownHTMLEmbed)] = []
    private var htmlRows: [Int: [MarkdownHTMLEmbed]] = [:]

    func prepareMedia(source: String, parsed: AttributedString, documentURL: URL?) {
        imageReferences = MarkdownImage.references(in: source, parsed: parsed)
        reloadMedia(documentURL: documentURL)
    }

    @discardableResult
    func reloadMedia(documentURL: URL?) -> Bool {
        let updated = imageReferences.compactMap { reference in
            MarkdownImage.load(reference.url, documentURL: documentURL).map { (range: reference.range, image: $0) }
        }
        let updatedEmbeds = imageReferences.compactMap { reference in
            MarkdownHTMLEmbed(reference.url, documentURL: documentURL).map { (range: reference.range, embed: $0) }
        }
        let changed = !images.elementsEqual(updated, by: { $0.range == $1.range && $0.image === $1.image }) ||
            !embeds.elementsEqual(updatedEmbeds, by: { $0.range == $1.range && $0.embed == $1.embed })
        images = updated
        embeds = updatedEmbeds
        return changed
    }

    private static let headingSizes: [CGFloat] = [37, 28, 23, 20, 18, 16]
    private static let headingPrefix = #"^[ ]{0,3}#{1,6}[ \t]+"#
    private static let listPrefix = #"^[ \t]*(?:[-+*]|[0-9]{1,9}[.)])[ \t]+"#
    private static let linkSyntax = try! NSRegularExpression(
        pattern: #"(?<!!)\[(?:\\.|[^\]\n])+\](?:\((?:\\.|[^()\n]|\([^()\n]*\))*\)|\[[^\]\n]*\])|<[^<>\s]+>"#
    )
    private static let bareLinks = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    func update(_ view: MarkdownEditorView, parsed: AttributedString, codeBlocks: [MarkdownCodeBlock], enabled: Bool, focus: Bool) {
        guard !isRestyling, !view.hasMarkedText(), let storage = view.textStorage,
              let layout = view.layoutManager else { return }
        isRestyling = true
        defer { isRestyling = false }
        let length = storage.length
        let all = NSRange(location: 0, length: length)
        let source = storage.string as NSString
        let activeLine = source.lineRange(for: view.selectedRange())
        let editingLine = view.revealsSyntax ? activeLine : NSRange(location: 0, length: 0)
        let font = enabled ? NSFont.systemFont(ofSize: 16) : .monospacedSystemFont(ofSize: 14, weight: .regular)
        var base: [NSAttributedString.Key: Any] = [.font: font,
                                                    .foregroundColor: enabled ? EditorPalette.ink : NSColor.labelColor]
        if enabled { base[.paragraphStyle] = Self.paragraph(height: 26) }
        view.typingAttributes = base
        guard length > 0 else {
            hiddenCharacters = []
            imageRows = [:]
            htmlRows = [:]
            view.htmlRows = [:]
            view.decorations = []
            view.codeBlocks = []
            return
        }
        var nextHidden = IndexSet()
        var decorations: [MarkdownEditorView.Decoration] = []
        view.codeBlocks = enabled ? codeBlocks : []
        imageRows = [:]
        htmlRows = [:]
        storage.beginEditing()
        storage.setAttributes(base, range: all)
        if enabled {
            let ranges = MarkdownSourceRanges(storage.string)
            var styledHeadings: Set<Int> = []
            var styledListItems: Set<Int> = []
            var linkedText = IndexSet()
            var codeText = IndexSet()
            var lineStart = 0
            while lineStart < length {
                var end = 0
                var contentsEnd = 0
                source.getLineStart(nil, end: &end, contentsEnd: &contentsEnd,
                                    for: NSRange(location: lineStart, length: 0))
                let contents = source.substring(with: NSRange(location: lineStart, length: contentsEnd - lineStart))
                if contents.trimmingCharacters(in: .whitespaces).isEmpty {
                    storage.addAttribute(.paragraphStyle, value: Self.paragraph(height: 12),
                                         range: NSRange(location: lineStart, length: end - lineStart))
                }
                lineStart = end
            }
            for run in parsed.runs {
                guard let position = run.markdownSourcePosition,
                      let range = ranges.range(at: position) else { continue }
                let start = range.location
                let end = NSMaxRange(range)
                let components = run.presentationIntent?.components ?? []
                let inline = run.inlinePresentationIntent ?? []
                var size: CGFloat = 16
                var weight = NSFont.Weight.regular
                var color = EditorPalette.ink
                let monospaced = inline.contains(.code)
                if case let .header(level) = components.first?.kind, (1...6).contains(level) {
                    size = Self.headingSizes[level - 1]
                    weight = .bold
                    if styledHeadings.insert(components[0].identity).inserted, let line = ranges.line(position.startLine) {
                        let headingEnd = ranges.line(position.endLine).map(NSMaxRange) ?? NSMaxRange(line)
                        let heading = NSRange(location: line.location, length: headingEnd - line.location)
                        storage.addAttributes([.font: NSFont.systemFont(ofSize: size, weight: weight),
                                               .paragraphStyle: Self.paragraph(height: size + 8)], range: heading)
                        let prefix = source.range(of: Self.headingPrefix, options: .regularExpression, range: line)
                        if NSIntersectionRange(heading, editingLine).length == 0 {
                            if prefix.location != NSNotFound {
                                nextHidden.insert(integersIn: prefix.location..<NSMaxRange(prefix))
                                let closing = source.range(of: #"[ \t]+#+[ \t]*(?=\r?\n?$)"#,
                                                           options: .regularExpression, range: line)
                                if closing.location != NSNotFound {
                                    nextHidden.insert(integersIn: closing.location..<NSMaxRange(closing))
                                }
                            } else if let underline = ranges.line(position.endLine + 1),
                                      NSIntersectionRange(underline, editingLine).length == 0,
                                      source.range(of: #"^[ ]{0,3}(?:=+|-+)[ \t]*(?=\r?\n?$)"#,
                                                   options: .regularExpression, range: underline).location != NSNotFound {
                                nextHidden.insert(integersIn: underline.location..<NSMaxRange(underline))
                                storage.addAttributes([.font: NSFont.systemFont(ofSize: 1),
                                                       .paragraphStyle: Self.paragraph(height: 1)], range: underline)
                            }
                        }
                        if level <= 2 { decorations.append(.init(range: heading, kind: .headingRule)) }
                    }
                }
                if case .codeBlock = components.first?.kind { continue }
                if monospaced { codeText.insert(integersIn: start..<end) }
                let list = components.compactMap { component -> (identity: Int, ordinal: Int)? in
                    if case let .listItem(ordinal) = component.kind { return (component.identity, ordinal) }
                    return nil
                }
                if let item = list.first, let line = ranges.line(position.startLine),
                   styledListItems.insert(item.identity).inserted {
                    let marker = source.range(of: Self.listPrefix, options: .regularExpression, range: line)
                    if marker.location != NSNotFound {
                        let ordered = components.first { $0.kind == .orderedList || $0.kind == .unorderedList }?
                            .kind == .orderedList
                        let isEditing = NSIntersectionRange(line, editingLine).length > 0
                        let indent = CGFloat(list.count * 30)
                        storage.addAttribute(.paragraphStyle,
                                             value: Self.paragraph(height: ordered ? 33 : 26, indent: indent,
                                                                   firstLineIndent: isEditing ? indent - 30 : indent),
                                             range: line)
                        if !isEditing {
                            nextHidden.insert(integersIn: marker.location..<NSMaxRange(marker))
                            decorations.append(.init(range: range, kind: .listMarker(ordered ? "\(item.ordinal)." : "•")))
                        }
                    }
                }
                if components.contains(where: { $0.kind == .blockQuote }) { color = .secondaryLabelColor }
                if inline.contains(.stronglyEmphasized) { weight = .bold }
                if let url = run.link, Self.isOpenable(url),
                   NSIntersectionRange(range, editingLine).length == 0 {
                    color = EditorPalette.link
                    linkedText.insert(integersIn: start..<end)
                    Self.styleLink(url, storage: storage, range: range)
                }
                var styledFont = monospaced ? NSFont.monospacedSystemFont(ofSize: size - 1, weight: weight)
                    : NSFont.systemFont(ofSize: size, weight: weight)
                if inline.contains(.emphasized) {
                    styledFont = NSFontManager.shared.convert(styledFont, toHaveTrait: .italicFontMask)
                }
                storage.addAttributes([.font: styledFont, .foregroundColor: color], range: range)
                if inline.contains(.strikethrough) {
                    storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
                }
                if inline.contains(.code) {
                    storage.addAttribute(.backgroundColor, value: NSColor.quaternaryLabelColor, range: range)
                }

                guard position.startLine == position.endLine,
                      NSIntersectionRange(range, editingLine).length == 0 else { continue }
                let markers: [String]
                if inline.contains([.stronglyEmphasized, .emphasized]) {
                    markers = ["***", "___"]
                } else if inline.contains(.stronglyEmphasized) {
                    markers = ["**", "__"]
                } else if inline.contains(.emphasized) {
                    markers = ["*", "_"]
                } else if inline.contains(.strikethrough) {
                    markers = ["~~"]
                } else if inline.contains(.code) {
                    markers = ["``", "`"]
                } else {
                    markers = []
                }
                for marker in markers {
                    let count = marker.utf16.count
                    let prefix = start - count
                    guard prefix >= 0, end + count <= length,
                          source.substring(with: NSRange(location: prefix, length: count)) == marker,
                          source.substring(with: NSRange(location: end, length: count)) == marker else { continue }
                    nextHidden.insert(integersIn: prefix..<start)
                    nextHidden.insert(integersIn: end..<(end + count))
                    break
                }
            }

            var imageRangesByLine: [Int: [NSRange]] = [:]
            for (range, image) in images where NSIntersectionRange(range, editingLine).length == 0 {
                let line = source.lineRange(for: range)
                let end = NSMaxRange(line) - 1
                nextHidden.insert(integersIn: range.location..<NSMaxRange(range))
                imageRangesByLine[end, default: []].append(range)
                if var row = imageRows[end] {
                    row.images.append(image)
                    imageRows[end] = row
                } else {
                    imageRows[end] = MarkdownEditorView.ImageRow(range: line, images: [image])
                }
            }
            for (end, row) in imageRows {
                let visibleText = NSMutableString(string: source.substring(with: row.range))
                for range in (imageRangesByLine[end] ?? []).reversed() {
                    visibleText.deleteCharacters(in: NSRange(location: range.location - row.range.location,
                                                            length: range.length))
                }
                if (visibleText as String).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    storage.addAttributes([.font: NSFont.systemFont(ofSize: 1),
                                           .paragraphStyle: Self.paragraph(height: 1)], range: row.range)
                }
                decorations.append(.init(range: row.range, kind: .imageRow(row)))
            }

            for (range, embed) in embeds {
                let line = source.lineRange(for: range)
                htmlRows[NSMaxRange(line) - 1, default: []].append(embed)
            }

            for block in codeBlocks {
                codeText.insert(integersIn: block.range.location..<NSMaxRange(block.range))
                storage.setAttributes([.font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular),
                                       .foregroundColor: EditorPalette.ink,
                                       .paragraphStyle: Self.paragraph(height: 22, indent: 13)], range: block.range)
                for token in CodeHighlight.tokens(in: source.substring(with: block.body), language: block.language) {
                    let range = NSRange(location: block.body.location + token.range.location, length: token.range.length)
                    storage.addAttribute(.foregroundColor, value: token.kind.color, range: range)
                }
                for (fence, height) in [(block.opening, CGFloat(32)), (block.closing, CGFloat(9))] {
                    guard let fence, NSIntersectionRange(fence, editingLine).length == 0 else { continue }
                    var end = 0
                    source.getLineStart(nil, end: nil, contentsEnd: &end, for: NSRange(location: fence.location, length: 0))
                    nextHidden.insert(integersIn: fence.location..<end)
                    storage.addAttribute(.paragraphStyle, value: Self.paragraph(height: height, indent: 13),
                                         range: fence)
                }
            }

            for match in Self.linkSyntax.matches(in: storage.string, range: all) {
                let linkRange = match.range
                guard NSIntersectionRange(linkRange, editingLine).length == 0,
                      let start = linkedText.integerGreaterThanOrEqualTo(linkRange.location),
                      start < NSMaxRange(linkRange),
                      let last = linkedText.integerLessThan(NSMaxRange(linkRange)) else { continue }
                let end = last + 1
                nextHidden.insert(integersIn: linkRange.location..<start)
                nextHidden.insert(integersIn: end..<NSMaxRange(linkRange))
            }
            for match in Self.bareLinks?.matches(in: storage.string, range: all) ?? [] {
                let range = match.range
                guard let url = match.url, Self.isOpenable(url),
                      NSIntersectionRange(range, editingLine).length == 0,
                      !nextHidden.intersects(integersIn: range.location..<NSMaxRange(range)),
                      !codeText.intersects(integersIn: range.location..<NSMaxRange(range)),
                      !linkedText.intersects(integersIn: range.location..<NSMaxRange(range)) else { continue }
                Self.styleLink(url, storage: storage, range: range)
                storage.addAttribute(.foregroundColor, value: EditorPalette.link, range: range)
            }
        }
        if focus {
            if activeLine.location > 0 {
                storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor,
                                     range: NSRange(location: 0, length: activeLine.location))
            }
            let trailing = NSMaxRange(activeLine)
            if trailing < length {
                storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor,
                                     range: NSRange(location: trailing, length: length - trailing))
            }
        }
        hiddenCharacters = nextHidden
        storage.endEditing()
        view.decorations = decorations
        view.htmlRows = htmlRows
        layout.invalidateGlyphs(forCharacterRange: all, changeInLength: 0, actualCharacterRange: nil)
    }

    private static func paragraph(height: CGFloat, indent: CGFloat = 0, firstLineIndent: CGFloat? = nil)
        -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = height
        style.maximumLineHeight = height
        style.headIndent = indent
        style.firstLineHeadIndent = firstLineIndent ?? indent
        return style
    }

    private static func isOpenable(_ url: URL) -> Bool {
        ["https", "http", "mailto"].contains(url.scheme?.lowercased() ?? "")
    }

    private static func styleLink(_ url: URL, storage: NSTextStorage, range: NSRange) {
        storage.addAttributes([.link: url, .underlineStyle: NSUnderlineStyle.single.rawValue], range: range)
    }

    func layoutManager(_ layoutManager: NSLayoutManager,
                       shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
                       lineFragmentUsedRect: UnsafeMutablePointer<NSRect>,
                       baselineOffset: UnsafeMutablePointer<CGFloat>, in textContainer: NSTextContainer,
                       forGlyphRange glyphRange: NSRange) -> Bool {
        guard (!imageRows.isEmpty || !htmlRows.isEmpty), glyphRange.length > 0 else { return false }
        let characters = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        let anchor = NSMaxRange(characters) - 1
        let imageHeight = imageRows[anchor]?.height(maximumWidth: lineFragmentRect.pointee.width) ?? 0
        let htmlHeight = CGFloat(htmlRows[anchor]?.count ?? 0) * (MarkdownHTMLEmbed.height + MarkdownHTMLEmbed.spacing)
        let height = imageHeight + htmlHeight
        guard height > 0 else { return false }
        lineFragmentRect.pointee.size.height += height
        lineFragmentUsedRect.pointee.size.height += height
        return true
    }

    func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
        properties props: UnsafePointer<NSLayoutManager.GlyphProperty>,
        characterIndexes indexes: UnsafePointer<Int>,
        font: NSFont,
        forGlyphRange glyphRange: NSRange
    ) -> Int {
        guard !hiddenCharacters.isEmpty,
              (0..<glyphRange.length).contains(where: { hiddenCharacters.contains(indexes[$0]) }) else { return 0 }
        let properties = (0..<glyphRange.length).map { index in
            hiddenCharacters.contains(indexes[index]) ? NSLayoutManager.GlyphProperty.null : props[index]
        }
        properties.withUnsafeBufferPointer { rewritten in
            if let base = rewritten.baseAddress {
                layoutManager.setGlyphs(glyphs, properties: base, characterIndexes: indexes,
                                        font: font, forGlyphRange: glyphRange)
            }
        }
        return glyphRange.length
    }
}

private extension NSRange {
    var validRange: NSRange? { location == NSNotFound ? nil : self }
}

struct MarkdownSourceRanges {
    private let lineStarts: [Int]
    private let utf16Offsets: [Int]

    init(_ text: String) {
        var starts = [0]
        var offsets: [Int] = []
        offsets.reserveCapacity(text.utf8.count + 1)
        var utf16Offset = 0
        for scalar in text.unicodeScalars {
            offsets.append(contentsOf: repeatElement(utf16Offset, count: scalar.utf8.count))
            utf16Offset += scalar.utf16.count
        }
        offsets.append(utf16Offset)
        var previousWasCR = false
        for (index, byte) in text.utf8.enumerated() {
            if byte == 13 {
                starts.append(index + 1)
            } else if byte == 10 && previousWasCR {
                starts[starts.count - 1] = index + 1
            } else if byte == 10 {
                starts.append(index + 1)
            }
            previousWasCR = byte == 13
        }
        lineStarts = starts
        utf16Offsets = offsets
    }

    func range(at position: AttributedString.MarkdownSourcePosition) -> NSRange? {
        guard lineStarts.indices.contains(position.startLine - 1),
              lineStarts.indices.contains(position.endLine - 1),
              position.startColumn > 0, position.endColumn > 0 else { return nil }
        let start = lineStarts[position.startLine - 1] + position.startColumn - 1
        let end = lineStarts[position.endLine - 1] + position.endColumn
        guard utf16Offsets.indices.contains(start), utf16Offsets.indices.contains(end),
              utf16Offsets[end] > utf16Offsets[start] else { return nil }
        return NSRange(location: utf16Offsets[start], length: utf16Offsets[end] - utf16Offsets[start])
    }

    func line(_ number: Int) -> NSRange? {
        guard lineStarts.indices.contains(number - 1) else { return nil }
        let start = utf16Offsets[lineStarts[number - 1]]
        let end = lineStarts.indices.contains(number) ? utf16Offsets[lineStarts[number]] : utf16Offsets.last ?? start
        return NSRange(location: start, length: end - start)
    }
}
