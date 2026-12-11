import AppKit

enum MarkdownPreview {
    static func render(_ markdown: String, baseURL: URL? = nil) -> NSAttributedString {
        render(MarkdownAnalysis.parse(markdown), baseURL: baseURL)
    }

    static func render(_ parsed: AttributedString, baseURL: URL? = nil,
                       recordHeading: ((Int, Int) -> Void)? = nil,
                       recordEmbed: ((MarkdownHTMLEmbed, Int) -> Void)? = nil) -> NSAttributedString {
        let output = NSMutableAttributedString(string: "")
        var previousBlock: Int?
        var previousRow: Int?
        var startedListItems: Set<Int> = []

        for run in parsed.runs {
            let components = run.presentationIntent?.components ?? []
            let block = components.first
            let row = components.first { component in
                switch component.kind {
                case .tableHeaderRow, .tableRow: true
                default: false
                }
            }
            let list = components.compactMap { component -> (identity: Int, ordinal: Int)? in
                if case let .listItem(ordinal) = component.kind {
                    return (component.identity, ordinal)
                }
                return nil
            }
            let isQuote = components.contains { $0.kind == .blockQuote }
            let codeLanguage: CodeLanguage?
            if case let .codeBlock(info) = block?.kind {
                codeLanguage = CodeLanguage(tag: CodeLanguage.tag(from: info))
            } else {
                codeLanguage = nil
            }
            let isCode = codeLanguage != nil

            var size: CGFloat = 16
            var weight = NSFont.Weight.regular
            if case let .header(level) = block?.kind {
                size = [30, 25, 21, 18, 16, 15][min(max(level - 1, 0), 5)]
                weight = .semibold
            }
            if row?.kind == .tableHeaderRow { weight = .semibold }

            let inline = run.inlinePresentationIntent ?? []
            let usesMonospace = isCode || inline.contains(.code)
            if inline.contains(.stronglyEmphasized) { weight = .bold }
            var font = usesMonospace
                ? NSFont.monospacedSystemFont(ofSize: size - 1, weight: weight)
                : NSFont.systemFont(ofSize: size, weight: weight)
            if inline.contains(.emphasized) {
                font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
            }

            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 4
            paragraph.paragraphSpacing = isCode || row != nil ? 3 : 12
            paragraph.firstLineHeadIndent = CGFloat(list.count * 20 + (isQuote ? 18 : 0))
            if isCode {
                paragraph.firstLineHeadIndent += 12
                paragraph.defaultTabInterval = 33
            }
            paragraph.headIndent = paragraph.firstLineHeadIndent

            var attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: isQuote ? NSColor.secondaryLabelColor : NSColor.labelColor,
                .paragraphStyle: paragraph
            ]
            if inline.contains(.strikethrough) {
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            }
            if usesMonospace {
                attributes[.backgroundColor] = isCode ? EditorPalette.codePanel : NSColor.quaternaryLabelColor
            }
            if let url = run.link, let scheme = url.scheme?.lowercased(),
               ["https", "http", "mailto"].contains(scheme) {
                attributes[.link] = url
            }

            if previousBlock != block?.identity {
                if output.length > 0 {
                    let separator = row != nil && row?.identity == previousRow ? "    │    " : "\n"
                    if separator == "\n", output.mutableString.character(at: output.length - 1) != 0x000A,
                       let lastAttributes = output.attributes(at: output.length - 1, effectiveRange: nil)[.paragraphStyle] {
                        output.append(NSAttributedString(string: separator, attributes: [.paragraphStyle: lastAttributes]))
                    } else if separator != "\n" {
                        output.append(NSAttributedString(string: separator, attributes: [
                            .font: font, .foregroundColor: NSColor.tertiaryLabelColor, .paragraphStyle: paragraph
                        ]))
                    }
                }
                if case .header = block?.kind, let position = run.markdownSourcePosition {
                    recordHeading?(position.startLine, output.length)
                }
                if let firstItem = list.first, startedListItems.insert(firstItem.identity).inserted {
                    let ordered = components.first { $0.kind == .orderedList || $0.kind == .unorderedList }?.kind == .orderedList
                    let marker = ordered ? "\(firstItem.ordinal). " : "• "
                    output.append(NSAttributedString(string: marker, attributes: attributes))
                }
            }
            previousBlock = block?.identity
            previousRow = row?.identity
            if let codeLanguage {
                let code = NSMutableAttributedString(string: String(parsed[run.range].characters), attributes: attributes)
                for token in CodeHighlight.tokens(in: code.string, language: codeLanguage) {
                    code.addAttribute(.foregroundColor, value: token.kind.color, range: token.range)
                }
                output.append(code)
                continue
            }
            if let image = run.imageURL, let recordEmbed,
               let embed = MarkdownHTMLEmbed(image, documentURL: baseURL) {
                if output.length > 0, output.mutableString.character(at: output.length - 1) != 0x000A {
                    output.append(NSAttributedString(string: "\n", attributes: attributes))
                }
                recordEmbed(embed, output.length)
                let attachment = NSTextAttachment()
                attachment.attachmentCell = NSTextAttachmentCell(imageCell: NSImage(
                    size: NSSize(width: 1, height: MarkdownHTMLEmbed.height)
                ))
                output.append(NSAttributedString(attachment: attachment))
                output.append(NSAttributedString(string: "\n", attributes: attributes))
            } else if let image = run.imageURL, let attachment = localImage(image, relativeTo: baseURL) {
                let visual = NSMutableAttributedString(attachment: attachment)
                visual.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: visual.length))
                output.append(visual)
            } else {
                output.append(NSAttributedString(string: String(parsed[run.range].characters), attributes: attributes))
            }
        }
        return output
    }

    private static func localImage(_ url: URL, relativeTo baseURL: URL?) -> NSTextAttachment? {
        guard let original = MarkdownImage.load(url, documentURL: baseURL),
              let image = original.copy() as? NSImage else { return nil }
        image.size = MarkdownImage.displaySize(of: image, maximumWidth: 400)
        let attachment = NSTextAttachment()
        attachment.attachmentCell = NSTextAttachmentCell(imageCell: image)
        return attachment
    }
}
