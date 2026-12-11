import AppKit

enum MarkdownFormatting: Int, CaseIterable {
    case bold, emphasis, strike, code, link, image, htmlEmbed, quote, bullet, numbered, task, codeBlock, table
    case heading1, heading2, heading3, heading4, heading5, heading6

    var title: String {
        switch self {
        case .bold: "粗体"
        case .emphasis: "斜体"
        case .strike: "删除线"
        case .code: "行内代码"
        case .link: "链接"
        case .image: "图片"
        case .htmlEmbed: "内嵌 HTML"
        case .quote: "引用"
        case .bullet: "无序列表"
        case .numbered: "有序列表"
        case .task: "任务列表"
        case .codeBlock: "代码块"
        case .table: "表格"
        case .heading1, .heading2, .heading3, .heading4, .heading5, .heading6:
            "\(rawValue - Self.heading1.rawValue + 1) 级标题"
        }
    }

    var key: String {
        switch self {
        case .bold: "b"
        case .emphasis: "i"
        case .link: "k"
        default: ""
        }
    }

    func apply(to editor: NSTextView) {
        let selection = editor.selectedRange()
        let source = editor.string as NSString
        let selected = source.substring(with: selection)
        switch self {
        case .bold: wrap("**", selected: selected, range: selection, in: editor)
        case .emphasis: wrap("*", selected: selected, range: selection, in: editor)
        case .strike: wrap("~~", selected: selected, range: selection, in: editor)
        case .code:
            let longest = selected.split(whereSeparator: { $0 != "`" }).map(\.count).max() ?? 0
            wrap(String(repeating: "`", count: longest + 1), selected: selected, range: selection, in: editor)
        case .link, .image, .htmlEmbed:
            let placeholder: String
            let destination: String
            switch self {
            case .image: (placeholder, destination) = ("图片描述", "image.png")
            case .htmlEmbed: (placeholder, destination) = ("HTML 动画", "animation.html")
            default: (placeholder, destination) = ("链接文字", "https://")
            }
            let label = selected.isEmpty ? placeholder : selected
            let opening = self == .link ? "[" : "!["
            let prefix = opening + label + "]("
            replace(selection, with: prefix + destination + ")", selecting: NSRange(
                location: prefix.utf16.count, length: destination.utf16.count
            ), in: editor)
        case .codeBlock:
            let backticks = selected.split(whereSeparator: { $0 != "`" }).map(\.count).max() ?? 0
            let fence = String(repeating: "`", count: max(3, backticks + 1))
            let body = selected.isEmpty ? "代码" : selected
            let lead = selection.location == 0 ? "" : "\n\n"
            let prefix = lead + fence + "\n"
            replace(selection, with: prefix + body + "\n" + fence + "\n\n", selecting: NSRange(
                location: prefix.utf16.count, length: body.utf16.count
            ), in: editor)
        case .table:
            let header = "| 列 1 | 列 2 |\n"
            let table = "\n\n" + header + "| --- | --- |\n|     |     |\n\n"
            replace(selection, with: selected + table, selecting: NSRange(
                location: selected.utf16.count + 4, length: "列 1".utf16.count
            ), in: editor)
        case .quote, .bullet, .numbered, .task,
             .heading1, .heading2, .heading3, .heading4, .heading5, .heading6:
            let lines = source.lineRange(for: selection)
            let original = source.substring(with: lines)
            var result = ""
            var number = 0
            original.enumerateSubstrings(in: original.startIndex..<original.endIndex, options: [.byLines]) {
                line, _, enclosing, _ in
                number += 1
                result += self.prefix(line ?? "", index: number)
                let suffixLength = original[enclosing].utf16.count - (line?.utf16.count ?? 0)
                if suffixLength > 0 { result += String(decoding: original[enclosing].utf16.suffix(suffixLength), as: UTF16.self) }
            }
            if original.isEmpty { result = prefix("", index: 1) }
            let position = result.hasSuffix("\n") && !result.hasSuffix("\r\n") ? result.utf16.count - 1 : result.utf16.count
            replace(lines, with: result, selecting: NSRange(location: position, length: 0), in: editor)
        }
    }

    private func prefix(_ line: String, index: Int) -> String {
        switch self {
        case .quote: return "> " + line
        case .bullet: return "- " + line
        case .numbered: return "\(index). " + line
        case .task: return "- [ ] " + line
        default:
            let level = rawValue - Self.heading1.rawValue + 1
            let title = line.replacingOccurrences(of: #"^[ ]{0,3}#{1,6}[ \t]+"#, with: "", options: .regularExpression)
            return String(repeating: "#", count: level) + " " + title
        }
    }

    private func wrap(_ delimiter: String, selected: String, range: NSRange, in editor: NSTextView) {
        replace(range, with: delimiter + selected + delimiter, selecting: NSRange(
            location: delimiter.utf16.count, length: selected.utf16.count
        ), in: editor)
    }

    private func replace(_ range: NSRange, with value: String, selecting selection: NSRange, in editor: NSTextView) {
        editor.insertText(value, replacementRange: range)
        editor.setSelectedRange(NSRange(location: range.location + selection.location, length: selection.length))
    }
}
