import AppKit

struct MarkdownCodeBlock {
    let range: NSRange
    let opening: NSRange?
    let closing: NSRange?
    let body: NSRange
    let languageRange: NSRange?
    let languageTag: String
    let code: String

    var language: CodeLanguage { CodeLanguage(tag: languageTag) }

    private static let openingFence = try! NSRegularExpression(pattern: #"^(`{3,}|~{3,})[ \t]*([^ \t\r\n]*)"#)
    private static let closingFence = try! NSRegularExpression(pattern: #"^[ \t]*(`{3,}|~{3,})[ \t]*$"#)
    private static let quotePrefix = try! NSRegularExpression(pattern: #"^(?:[ \t]*>[ \t]?)+"#)
    private static let emptyFence = try! NSRegularExpression(
        pattern: #"(?m)^[ ]{0,3}(`{3,}|~{3,})[^\r\n]*(?:\r\n|\n|\r)[ ]{0,3}\1[ \t]*(?=\r?$)"#
    )

    static func blocks(in markdown: String, parsed: AttributedString) -> [Self] {
        let source = markdown as NSString
        let ranges = MarkdownSourceRanges(markdown)
        var seen: Set<Int> = []
        var blocks: [Self] = []
        var occupied = IndexSet()
        for run in parsed.runs {
            guard let position = run.markdownSourcePosition, let range = ranges.range(at: position) else { continue }
            occupied.insert(integersIn: range.location..<NSMaxRange(range))
            guard let block = run.presentationIntent?.components.first,
                  case let .codeBlock(info) = block.kind, seen.insert(block.identity).inserted else { continue }
            let code = String(parsed[run.range].characters)
            blocks.append(makeBlock(in: source, at: range, info: info, code: code))
        }
        for match in emptyFence.matches(in: markdown, range: NSRange(location: 0, length: source.length))
            where !occupied.intersects(integersIn: match.range.location..<NSMaxRange(match.range)) {
            let firstFence = match.range(at: 1).location
            let range = NSRange(location: firstFence, length: NSMaxRange(match.range) - firstFence)
            blocks.append(makeBlock(in: source, at: range, info: nil, code: ""))
        }
        return blocks.sorted { $0.range.location < $1.range.location }
    }

    private static func makeBlock(in source: NSString, at range: NSRange, info: String?, code: String) -> Self {
        let first = source.lineRange(for: NSRange(location: range.location, length: 0))
        let last = source.lineRange(for: NSRange(location: NSMaxRange(range) - 1, length: 0))
        let full = NSUnionRange(first, last)
        let start = NSRange(location: range.location, length: NSMaxRange(first) - range.location)
        let openingText = source.substring(with: start)
        let firstCodeLine = code.prefix { !$0.isNewline }.trimmingCharacters(in: .whitespaces)
        guard info != nil || openingText.trimmingCharacters(in: .whitespacesAndNewlines) != firstCodeLine,
              let match = openingFence.firstMatch(in: openingText,
                                                   range: NSRange(location: 0, length: start.length)) else {
            return Self(range: full, opening: nil, closing: nil, body: full, languageRange: nil,
                        languageTag: CodeLanguage.tag(from: info), code: code)
        }
        let marker = source.substring(with: NSRange(location: start.location, length: match.range(at: 1).length))
        let token = match.range(at: 2)
        let tagRange = NSRange(location: start.location + token.location, length: token.length)
        let firstPrefix = source.substring(with: NSRange(location: first.location, length: start.location - first.location))
        let quoteDepth = firstPrefix.filter { $0 == ">" }.count
        var lastContent = source.substring(with: last).trimmingCharacters(in: .newlines)
        if quoteDepth > 0, let prefix = quotePrefix.firstMatch(in: lastContent,
                                                               range: NSRange(location: 0, length: lastContent.utf16.count)),
           (lastContent as NSString).substring(with: prefix.range).filter({ $0 == ">" }).count == quoteDepth {
            lastContent = (lastContent as NSString).substring(from: NSMaxRange(prefix.range))
        }
        let closing = last.location != first.location &&
            closingFence.firstMatch(in: lastContent, range: NSRange(location: 0, length: lastContent.utf16.count)).map {
                let fence = (lastContent as NSString).substring(with: $0.range(at: 1))
                return fence.first == marker.first && fence.count >= marker.count
            } == true ? last : nil
        let bodyStart = NSMaxRange(first)
        let bodyEnd = closing?.location ?? NSMaxRange(full)
        return Self(range: full, opening: first, closing: closing,
                    body: NSRange(location: bodyStart, length: bodyEnd - bodyStart),
                    languageRange: tagRange, languageTag: source.substring(with: tagRange), code: code)
    }
}

enum CodeLanguage: String, CaseIterable {
    case text, java, kotlin, swift, python, javascript, typescript, go, rust, c, cpp, csharp
    case shell, sql, json, yaml, html, css

    static func tag(from info: String?) -> String {
        info?.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
    }

    init(tag: String) {
        let aliases: [String: Self] = ["plain": .text, "plaintext": .text, "txt": .text, "kt": .kotlin,
                                       "py": .python, "js": .javascript, "jsx": .javascript, "ts": .typescript,
                                       "tsx": .typescript, "golang": .go, "rs": .rust, "c++": .cpp,
                                       "cs": .csharp, "c#": .csharp, "sh": .shell, "bash": .shell, "zsh": .shell,
                                       "yml": .yaml, "xml": .html]
        let key = tag.lowercased()
        self = Self(rawValue: key) ?? aliases[key] ?? .text
    }

    var title: String {
        switch self {
        case .text: "纯文本"
        case .java: "Java"
        case .kotlin: "Kotlin"
        case .swift: "Swift"
        case .python: "Python"
        case .javascript: "JavaScript"
        case .typescript: "TypeScript"
        case .go: "Go"
        case .rust: "Rust"
        case .c: "C"
        case .cpp: "C++"
        case .csharp: "C#"
        case .shell: "Shell"
        case .sql: "SQL"
        case .json: "JSON"
        case .yaml: "YAML"
        case .html: "HTML / XML"
        case .css: "CSS"
        }
    }

    fileprivate var keywords: String {
        switch self {
        case .text, .html, .css: ""
        case .json, .yaml: "true false null"
        case .java: "abstract assert boolean break byte case catch char class continue default do double else enum extends final finally float for if implements import instanceof int interface long native new non-sealed package permits private protected public record return sealed short static super switch synchronized this throw throws transient try var void volatile while yield true false null"
        case .kotlin: "as break class companion continue data do else enum for fun if import in interface is object open override package private protected public return sealed super suspend this throw try typealias val var when while true false null"
        case .swift: "actor any as async await break case catch class continue default defer deinit do else enum extension fallthrough fileprivate for func guard if import in init inout internal is let mutating nonisolated open operator private protocol public repeat rethrows return self some static struct subscript super switch throw throws try typealias var where while true false nil"
        case .python: "and as assert async await break case class continue def del elif else except finally for from global if import in is lambda match nonlocal not or pass raise return try while with yield True False None"
        case .javascript, .typescript: "abstract as async await break case catch class const continue debugger declare default delete do else enum export extends finally for from function get if implements import in instanceof interface keyof let new of package private protected public readonly return set static super switch this throw try type typeof var void while with yield true false null undefined"
        case .go: "break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var true false nil iota"
        case .rust: "as async await break const continue crate dyn else enum extern fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait type unsafe use where while true false"
        case .c, .cpp, .csharp: "abstract auto bool break case catch char class const constexpr continue default delete do double else enum extern fixed float for foreach if include int interface lock long namespace new noexcept nullptr operator override private protected public readonly record ref return short signed sizeof static struct switch template this throw try typedef typename union unsigned using virtual void volatile while true false null"
        case .shell: "case do done elif else esac export fi for function if in local readonly return select set then until while"
        case .sql: "add alter and as asc begin between by case check commit create cross database default delete desc distinct drop else end exists false from full group having in index inner insert into is join left like limit not null offset on or order outer primary references right rollback select set table then true union unique update using values view when where with"
        }
    }
}

enum CodeHighlight {
    enum Kind: String, CaseIterable {
        case comment, string, keyword, number, symbol

        var color: NSColor {
            switch self {
            case .comment: EditorPalette.codeColor(light: "#556575", dark: "#9AAAB9")
            case .string: EditorPalette.codeColor(light: "#267050", dark: "#8AD2A8")
            case .keyword: EditorPalette.codeColor(light: "#783DA0", dark: "#D8A7F4")
            case .number: EditorPalette.codeColor(light: "#9A4A18", dark: "#F1B480")
            case .symbol: EditorPalette.codeColor(light: "#205D9D", dark: "#8DC3F6")
            }
        }
    }

    struct Token {
        let range: NSRange
        let kind: Kind
    }

    private static let grammars: [CodeLanguage: NSRegularExpression] = {
        var result: [CodeLanguage: NSRegularExpression] = [:]
        for language in CodeLanguage.allCases where language != .text {
            let cStyle: Set<CodeLanguage> = [.java, .kotlin, .swift, .javascript, .typescript, .go, .rust, .c, .cpp, .csharp, .css]
            let hashStyle: Set<CodeLanguage> = [.python, .shell, .yaml]
            let rawStrings: Set<CodeLanguage> = [.javascript, .typescript, .go, .shell]
            var comments = #"(?!)"#
            if cStyle.contains(language) {
                comments = language == .css ? #"/\*[\s\S]*?(?:\*/|\z)"# : #"//[^\r\n]*|/\*[\s\S]*?(?:\*/|\z)"#
            } else if hashStyle.contains(language) {
                comments = #"[#][^\r\n]*"#
            } else if language == .sql {
                comments = #"--[^\r\n]*|/\*[\s\S]*?(?:\*/|\z)"#
            } else if language == .html {
                comments = #"<!--[\s\S]*?(?:-->|\z)"#
            }

            var strings = #""(?:\\[^\r\n]|[^"\\\r\n])*"|'(?:\\[^\r\n]|[^'\\\r\n])*'"#
            if rawStrings.contains(language) { strings += #"|`(?:\\[\s\S]|[^`\\])*`"# }
            if language == .python || language == .kotlin || language == .swift || language == .java {
                strings = #""""[\s\S]*?"""|"# + strings
                if language == .python { strings = #"'''[\s\S]*?'''|"# + strings }
            }
            let keywordAlternatives = language.keywords.split(separator: " ").joined(separator: "|")
            let keywords = keywordAlternatives.isEmpty ? #"(?!)"# : "\\b(?:\(keywordAlternatives))\\b"
            let numbers = #"\b(?:0[xX][\da-fA-F_]+|0[bB][01_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d+)?)\b"#
            let symbols: String
            switch language {
            case .html: symbols = #"</?[a-zA-Z][\w:-]*|/?>|\b[\w:-]+(?=\s*=)"#
            case .yaml, .css: symbols = #"(?m)\b[\w-]+(?=[ \t]*:)"#
            case .java, .kotlin, .swift, .csharp: symbols = #"@[a-zA-Z_][\w.]*"#
            case .shell: symbols = #"\$\{[^}\r\n]*\}|\$[a-zA-Z_]\w*|\$[0-9?]"#
            default: symbols = #"(?!)"#
            }
            let pattern = [comments, strings, keywords, numbers, symbols].map { "(\($0))" }.joined(separator: "|")
            result[language] = try! NSRegularExpression(pattern: pattern, options: language == .sql ? .caseInsensitive : [])
        }
        return result
    }()

    static func tokens(in code: String, language: CodeLanguage) -> [Token] {
        guard let regex = grammars[language] else { return [] }
        return regex.matches(in: code, range: NSRange(location: 0, length: code.utf16.count)).compactMap { match in
            for (index, kind) in Kind.allCases.enumerated() {
                let range = match.range(at: index + 1)
                if range.location != NSNotFound { return Token(range: range, kind: kind) }
            }
            return nil
        }
    }
}
