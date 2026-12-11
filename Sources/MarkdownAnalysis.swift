import Foundation

struct MarkdownHeading: Equatable {
    let title: String
    let level: Int
    let line: Int
}

enum MarkdownAnalysis {
    static func parse(_ source: String) -> AttributedString {
        (try? AttributedString(markdown: source, options: .init(appliesSourcePositionAttributes: true)))
            ?? AttributedString(source)
    }

    static func headings(in parsed: AttributedString) -> [MarkdownHeading] {
        var result: [MarkdownHeading] = []
        var headingID: Int?
        var text = ""
        var level = 1
        var line = 1

        for run in parsed.runs {
            guard let block = run.presentationIntent?.components.first,
                  case let .header(nextLevel) = block.kind,
                  let position = run.markdownSourcePosition else { continue }
            if headingID != block.identity {
                if headingID != nil {
                    result.append(MarkdownHeading(title: text, level: level, line: line))
                }
                headingID = block.identity
                text = ""
                level = nextLevel
                line = position.startLine
            }
            text.append(contentsOf: parsed[run.range].characters)
        }
        if headingID != nil {
            result.append(MarkdownHeading(title: text, level: level, line: line))
        }
        return result
    }

    static func wordCount(in text: String) -> Int {
        var count = 0
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: [.byWords, .substringNotRequired]) {
            _, _, _, _ in count += 1
        }
        return count
    }
}
