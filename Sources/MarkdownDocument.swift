import AppKit
import UniformTypeIdentifiers

@objc(MarkdownDocument)
final class MarkdownDocument: NSDocument {
    var markdown = ""
    private var includesByteOrderMark = false

    override class var autosavesInPlace: Bool { true }

    override var fileURL: URL? {
        didSet {
            guard fileURL != oldValue else { return }
            for case let controller as EditorWindowController in windowControllers {
                controller.documentLocationChanged()
            }
        }
    }

    override func makeWindowControllers() {
        addWindowController(EditorWindowController(document: self))
    }

    override func updateChangeCount(_ change: NSDocument.ChangeType) {
        super.updateChangeCount(change)
        for controller in windowControllers {
            controller.window?.isDocumentEdited = isDocumentEdited
            controller.synchronizeWindowTitleWithDocumentName()
        }
    }

    func exportHTML() {
        chooseExportDestination(type: .html, extension: "html") { [weak self] url in
            guard let self else { return }
            let html = MarkdownHTML.document(source: self.markdown, title: self.displayName, baseURL: self.fileURL)
            do {
                try html.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                self.presentError(error)
            }
        }
    }

    func exportRichText(asWord: Bool) {
        let type = asWord ? UTType(importedAs: "org.openxmlformats.wordprocessingml.document") : .rtf
        chooseExportDestination(type: type, extension: asWord ? "docx" : "rtf") { [weak self] url in
            guard let self else { return }
            do {
                let rtf = try Self.richTextData(from: self.markdown, baseURL: self.fileURL)
                if asWord {
                    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                        do {
                            let word = try Self.convertToWord(rtf)
                            try word.write(to: url, options: .atomic)
                        } catch {
                            DispatchQueue.main.async { [weak self] in self?.presentError(error) }
                        }
                    }
                } else {
                    try rtf.write(to: url, options: .atomic)
                }
            } catch {
                self.presentError(error)
            }
        }
    }

    private func chooseExportDestination(type: UTType, extension fileExtension: String, action: @escaping (URL) -> Void) {
        guard let window = windowForSheet else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = (fileURL?.deletingPathExtension().lastPathComponent ?? displayName) + "." + fileExtension
        panel.beginSheetModal(for: window) { response in
            if response == .OK, let url = panel.url { action(url) }
        }
    }

    static func richTextData(from markdown: String, baseURL: URL? = nil) throws -> Data {
        let content = NSMutableAttributedString(attributedString: MarkdownPreview.render(markdown, baseURL: baseURL))
        let range = NSRange(location: 0, length: content.length)
        content.addAttribute(.foregroundColor, value: NSColor.black, range: range)
        return try content.data(from: range, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
    }

    nonisolated static func convertToWord(_ richText: Data) throws -> Data {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: directory) }
        let input = directory.appendingPathComponent("source.rtf")
        let output = directory.appendingPathComponent("export.docx")
        try richText.write(to: input)
        let conversion = Process()
        conversion.executableURL = URL(fileURLWithPath: "/usr/bin/textutil")
        conversion.arguments = ["-convert", "docx", "-output", output.path, input.path]
        conversion.standardOutput = FileHandle.nullDevice
        conversion.standardError = FileHandle.nullDevice
        try conversion.run()
        conversion.waitUntilExit()
        if conversion.terminationStatus == 0, let result = try? Data(contentsOf: output), !result.isEmpty {
            return result
        }
        throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                      userInfo: [NSLocalizedDescriptionKey: "无法生成 Word 文档。"])
    }

    override func printOperation(withSettings printSettings: [NSPrintInfo.AttributeKey: Any]) throws -> NSPrintOperation {
        let info = printInfo.copy() as! NSPrintInfo
        info.dictionary().addEntries(from: printSettings)
        info.isVerticallyCentered = false
        let width = max(100, info.paperSize.width - info.leftMargin - info.rightMargin)
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 1))
        view.isEditable = false
        view.isVerticallyResizable = true
        view.maxSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = true
        let content = NSMutableAttributedString(attributedString: MarkdownPreview.render(markdown, baseURL: fileURL))
        content.addAttribute(.foregroundColor, value: NSColor.black, range: NSRange(location: 0, length: content.length))
        view.textStorage?.setAttributedString(content)
        if let layout = view.layoutManager, let container = view.textContainer {
            layout.ensureLayout(for: container)
            view.setFrameSize(NSSize(width: width, height: max(1, ceil(layout.usedRect(for: container).height))))
        }
        return NSPrintOperation(view: view, printInfo: info)
    }

    override func data(ofType typeName: String) throws -> Data {
        let content = Data(markdown.utf8)
        guard includesByteOrderMark else { return content }
        return Data([0xEF, 0xBB, 0xBF]) + content
    }

    override func read(from data: Data, ofType typeName: String) throws {
        let byteOrderMark = Data([0xEF, 0xBB, 0xBF])
        let hasByteOrderMark = data.starts(with: byteOrderMark)
        let content = hasByteOrderMark ? data.dropFirst(byteOrderMark.count) : data
        guard let decoded = String(data: content, encoding: .utf8) else {
            throw NSError(
                domain: NSCocoaErrorDomain,
                code: NSFileReadInapplicableStringEncodingError,
                userInfo: [NSLocalizedDescriptionKey: "LuType 无法读取此文件。请使用 UTF-8 编码的 Markdown 文件。"]
            )
        }

        markdown = decoded
        includesByteOrderMark = hasByteOrderMark
        for case let controller as EditorWindowController in windowControllers {
            controller.reloadDocument()
        }
    }
}
