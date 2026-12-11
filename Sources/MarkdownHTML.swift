import Foundation

enum MarkdownHTML {
    static func document(source: String, title: String, baseURL: URL?) -> String {
        let parsed = MarkdownAnalysis.parse(source)
        var html = """
        <!doctype html>
        <html lang="zh-CN">
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>\(escape(title))</title>
        <style>
        :root { color-scheme: light dark; }
        body { max-width: 48rem; margin: 3rem auto; padding: 0 1.5rem; font: 1rem/1.7 system-ui, sans-serif; }
        pre { overflow: auto; padding: 1rem; background: color-mix(in srgb, CanvasText 8%, Canvas); border-radius: .4em; }
        code { font-family: ui-monospace, monospace; }
        .syntax-comment { color: #556575; }
        .syntax-string { color: #267050; }
        .syntax-keyword { color: #783da0; }
        .syntax-number { color: #9a4a18; }
        .syntax-symbol { color: #205d9d; }
        @media (prefers-color-scheme: dark) {
            .syntax-comment { color: #9aaab9; }
            .syntax-string { color: #8ad2a8; }
            .syntax-keyword { color: #d8a7f4; }
            .syntax-number { color: #f1b480; }
            .syntax-symbol { color: #8dc3f6; }
        }
        img { max-width: 100%; height: auto; }
        table { border-collapse: collapse; }
        th, td { padding: .35rem .75rem; border: 1px solid GrayText; }
        blockquote { margin-inline: 0; padding-inline: 1rem; border-inline-start: .2rem solid GrayText; }
        </style>
        <body><main>

        """
        var stack: [PresentationIntent.IntentType] = []
        for run in parsed.runs {
            let path = Array((run.presentationIntent?.components ?? []).reversed())
            let prefix = zip(stack, path).prefix { $0.identity == $1.identity }.count
            for block in stack.dropFirst(prefix).reversed() { html += tags(for: block, in: stack).close }
            for block in path.dropFirst(prefix) { html += tags(for: block, in: path).open }
            stack = path
            if case .thematicBreak = stack.last?.kind { continue }

            let sourceText = String(parsed[run.range].characters)
            if case let .codeBlock(info) = stack.last?.kind {
                html += highlighted(sourceText, language: CodeLanguage(tag: CodeLanguage.tag(from: info)))
                continue
            }
            var text = escape(sourceText)
            if let image = run.imageURL,
               let embed = MarkdownHTMLEmbed(image, documentURL: baseURL),
               let frame = embed.frameHTML(title: sourceText == "\u{FFFC}" ? "" : sourceText) {
                html += frame
                continue
            } else if let image = run.imageURL, let url = allowedURL(image, baseURL: baseURL, image: true) {
                text = "<img src=\"\(escape(url))\" alt=\"\(sourceText == "\u{FFFC}" ? "" : text)\">"
            } else if let link = run.link, let url = allowedURL(link, baseURL: baseURL, image: false) {
                text = "<a href=\"\(escape(url))\">\(text)</a>"
            }
            let inline = run.inlinePresentationIntent ?? []
            if inline.contains(.code) { text = "<code>\(text)</code>" }
            if inline.contains(.stronglyEmphasized) { text = "<strong>\(text)</strong>" }
            if inline.contains(.emphasized) { text = "<em>\(text)</em>" }
            if inline.contains(.strikethrough) { text = "<del>\(text)</del>" }
            if inline.contains(.lineBreak) { text = "<br>\n" }
            html += text
        }
        for block in stack.reversed() { html += tags(for: block, in: stack).close }
        return html + "\n</main></body></html>\n"
    }

    private static func highlighted(_ code: String, language: CodeLanguage) -> String {
        let source = code as NSString
        var output = ""
        var location = 0
        for token in CodeHighlight.tokens(in: code, language: language) {
            output += escape(source.substring(with: NSRange(location: location, length: token.range.location - location)))
            output += "<span class=\"syntax-\(token.kind.rawValue)\">\(escape(source.substring(with: token.range)))</span>"
            location = NSMaxRange(token.range)
        }
        return output + escape(source.substring(from: location))
    }

    private static func allowedURL(_ url: URL, baseURL: URL?, image: Bool) -> String? {
        if image, let local = MarkdownImage.localURL(for: url, documentURL: baseURL) {
            return local.absoluteString
        }
        let allowed = image ? ["http", "https", "file"] : ["http", "https", "mailto", "file"]
        if let scheme = url.scheme?.lowercased() {
            return allowed.contains(scheme) ? url.absoluteString : nil
        }
        if url.relativeString.hasPrefix("#") { return url.relativeString }
        if let baseURL, let absolute = URL(string: url.relativeString, relativeTo: baseURL) {
            guard let scheme = absolute.scheme?.lowercased(), allowed.contains(scheme) else { return nil }
            return absolute.absoluteString
        }
        return url.relativeString
    }

    private static func tags(
        for block: PresentationIntent.IntentType,
        in path: [PresentationIntent.IntentType]
    ) -> (open: String, close: String) {
        switch block.kind {
        case .paragraph: return ("<p>", "</p>\n")
        case let .header(level):
            let tag = "h\(min(max(level, 1), 6))"
            return ("<\(tag)>", "</\(tag)>\n")
        case .orderedList: return ("<ol>\n", "</ol>\n")
        case .unorderedList: return ("<ul>\n", "</ul>\n")
        case .listItem: return ("<li>", "</li>\n")
        case let .codeBlock(language):
            let tag = CodeLanguage.tag(from: language)
            let type = tag.isEmpty ? "" : " class=\"language-\(escape(tag))\""
            return ("<pre><code\(type)>", "</code></pre>\n")
        case .blockQuote: return ("<blockquote>\n", "</blockquote>\n")
        case .thematicBreak: return ("<hr>\n", "")
        case .table: return ("<table>\n", "</table>\n")
        case .tableHeaderRow: return ("<thead><tr>", "</tr></thead>\n")
        case .tableRow: return ("<tr>", "</tr>\n")
        case let .tableCell(column):
            let tag = path.contains { $0.kind == .tableHeaderRow } ? "th" : "td"
            let alignment = path.lazy.compactMap { item -> String? in
                guard case let .table(columns) = item.kind, columns.indices.contains(column) else { return nil }
                switch columns[column].alignment {
                case .left: return "left"
                case .center: return "center"
                case .right: return "right"
                @unknown default: return nil
                }
            }.first
            let style = alignment.map { " style=\"text-align:\($0)\"" } ?? ""
            return ("<\(tag)\(style)>", "</\(tag)>")
        @unknown default: return ("", "")
        }
    }

    static func escape(_ input: String) -> String {
        input.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
