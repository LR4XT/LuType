import AppKit
import ImageIO
import UniformTypeIdentifiers

struct MarkdownAsset {
    private let filename: String
    private let data: Data

    private enum ImportError: LocalizedError {
        case tooLarge(String)
        case invalid(String)

        var errorDescription: String? {
            switch self {
            case let .tooLarge(name): "「\(name)」超过 LuType 可预览的 20 MB 文件大小。"
            case let .invalid(name): "无法读取「\(name)」。请使用可预览的图片或 UTF-8 HTML 文件。"
            }
        }
    }

    static func directory(for document: URL) -> URL {
        document.deletingPathExtension().appendingPathExtension("assets")
    }

    static func canRead(_ pasteboard: NSPasteboard) -> Bool {
        let types = pasteboard.types ?? []
        return types.contains(.fileURL) || types.contains(where: isImageType) || hasHTMLOnly(types)
    }

    static func read(from pasteboard: NSPasteboard) throws -> [Self] {
        if let files = pasteboard.readObjects(forClasses: [NSURL.self],
                                              options: [.urlReadingFileURLsOnly: true]) as? [URL], !files.isEmpty {
            guard files.allSatisfy({ MarkdownHTMLEmbed.isHTMLFile($0) ||
                UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) == true }) else { return [] }
            return try files.map { url in
                let name = url.lastPathComponent
                let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard attributes.isRegularFile == true else { throw ImportError.invalid(name) }
                if let size = attributes.fileSize, size > MarkdownImage.maximumLocalFileSize {
                    throw ImportError.tooLarge(name)
                }
                let data = try Data(contentsOf: url)
                if MarkdownHTMLEmbed.isHTMLFile(url) {
                    guard String(data: data, encoding: .utf8) != nil else { throw ImportError.invalid(name) }
                } else {
                    guard imageType(for: data) != nil else { throw ImportError.invalid(name) }
                }
                return try makeAsset(name, data: data)
            }
        }

        return try (pasteboard.pasteboardItems ?? []).compactMap { item in
            let images = item.types.filter(isImageType)
            for type in [.png] + images.filter({ $0 != .png }) {
                guard images.contains(type), let data = item.data(forType: type),
                      let suffix = imageType(for: data)?.preferredFilenameExtension else { continue }
                return try makeAsset("图片.\(suffix)", data: data)
            }
            if !images.isEmpty { throw ImportError.invalid("剪贴板图片") }
            if hasHTMLOnly(item.types), let data = item.data(forType: .html) {
                guard String(data: data, encoding: .utf8) != nil else { throw ImportError.invalid("剪贴板 HTML") }
                return try makeAsset("内嵌页面.html", data: data)
            }
            return nil
        }
    }

    private static func isImageType(_ type: NSPasteboard.PasteboardType) -> Bool {
        UTType(type.rawValue)?.conforms(to: .image) == true
    }

    private static func hasHTMLOnly(_ types: [NSPasteboard.PasteboardType]) -> Bool {
        types.contains(.html) && !types.contains(.string) && !types.contains(.rtf) && !types.contains(.rtfd)
    }

    private static func imageType(for data: Data) -> UTType? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0, let type = CGImageSourceGetType(source) else { return nil }
        return UTType(type as String)
    }

    private static func makeAsset(_ name: String, data: Data) throws -> Self {
        guard data.count <= MarkdownImage.maximumLocalFileSize else { throw ImportError.tooLarge(name) }
        return Self(filename: name, data: data)
    }

    static func write(_ assets: [Self], for document: URL) throws -> String {
        let files = FileManager.default
        let directory = directory(for: document)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let staging = directory.appendingPathComponent(".\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: staging) }
        var written: [URL] = []
        do {
            for asset in assets {
                let temporary = staging.appendingPathComponent(asset.filename)
                try asset.data.write(to: temporary)
                let name = asset.filename as NSString
                let stem = name.deletingPathExtension
                var number = 1
                while true {
                    let filename = number == 1 ? asset.filename : "\(stem)-\(number).\(name.pathExtension)"
                    let destination = directory.appendingPathComponent(filename)
                    do {
                        try files.moveItem(at: temporary, to: destination)
                        written.append(destination)
                        break
                    } catch let error as CocoaError where error.code == .fileWriteFileExists {
                        number += 1
                    }
                }
            }
        } catch {
            for url in written { try? files.removeItem(at: url) }
            throw error
        }
        return written.map { url in
            let label = url.deletingPathExtension().lastPathComponent
                .components(separatedBy: .newlines).joined(separator: " ")
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "[", with: "\\[")
                .replacingOccurrences(of: "]", with: "\\]")
            let path = [directory.lastPathComponent, url.lastPathComponent].map { component in
                component.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed
                    .subtracting(CharacterSet(charactersIn: "%:/()[]"))) ?? component
            }.joined(separator: "/")
            return "![\(label)](\(path))"
        }.joined(separator: "\n\n")
    }
}
