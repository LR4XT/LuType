import AppKit
import WebKit

struct MarkdownHTMLEmbed: Hashable {
    static let height: CGFloat = 560
    static let spacing: CGFloat = 8

    let url: URL
    private let modified: Date?
    private let fileSize: Int?

    static func isHTMLFile(_ url: URL) -> Bool {
        ["html", "htm"].contains(url.pathExtension.lowercased())
    }

    init?(_ reference: URL, documentURL: URL?) {
        guard Self.isHTMLFile(reference),
              let url = MarkdownImage.localURL(for: reference, documentURL: documentURL),
              let metadata = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        else { return nil }
        self.url = url
        modified = metadata.contentModificationDate
        fileSize = metadata.fileSize
    }

    func frameHTML(title: String) -> String? {
        guard var source = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let policy = """
        <meta http-equiv="Content-Security-Policy" content="default-src https: data: blob: 'unsafe-inline' 'unsafe-eval';
        object-src 'none'; base-uri 'none'; form-action 'none'">
        """
        // Keep a leading doctype in place so the embedded page retains its layout mode.
        let prefix = source.range(of: #"^(?:\s|<!--[\s\S]*?-->)*<!doctype\s+[^>]+>"#,
                                  options: [.regularExpression, .caseInsensitive])
        source.insert(contentsOf: policy, at: prefix?.upperBound ?? source.startIndex)
        let label = title.isEmpty ? url.lastPathComponent : title
        return """
        <iframe sandbox="allow-scripts" referrerpolicy="no-referrer" title="\(MarkdownHTML.escape(label))"
          style="display:block;width:100%;height:\(Int(Self.height))px;border:0"
          srcdoc="\(MarkdownHTML.escape(source))"></iframe>
        """
    }
}

final class MarkdownHTMLView: WKWebView, WKNavigationDelegate {
    init(embed: MarkdownHTMLEmbed) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        super.init(frame: .zero, configuration: configuration)
        navigationDelegate = self
        setAccessibilityLabel(embed.url.lastPathComponent)
        let frame = embed.frameHTML(title: "") ?? "<p>无法读取 HTML 文件。请使用 UTF-8 编码。</p>"
        loadHTMLString("""
        <!doctype html><meta charset="utf-8">
        <style>:root{color-scheme:light dark}body{margin:0}iframe{height:100vh!important}</style>
        \(frame)
        """, baseURL: nil)
    }

    required init?(coder: NSCoder) { fatalError("LuType builds HTML embeds programmatically.") }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let url = action.request.url?.absoluteString
        let internalPage = url == "about:blank" || url == "about:srcdoc"
        decisionHandler(internalPage && action.targetFrame != nil ? .allow : .cancel)
    }
}
