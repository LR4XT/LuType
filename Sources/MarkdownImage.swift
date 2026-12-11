import AppKit
import ImageIO

enum MarkdownImage {
    struct Reference {
        let range: NSRange
        let url: URL
    }

    private static let syntax = try! NSRegularExpression(
        pattern: #"!\[((?:\\.|[^\[\]\\\r\n]|\[[^\[\]\r\n]*\])*)\](?:\((?:\\.|[^()\r\n]|\([^()\r\n]*\))*\)|\[[^\]\r\n]*\])?"#
    )
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 48 * 1024 * 1024
        cache.countLimit = 64
        return cache
    }()

    static func references(in source: String, parsed: AttributedString) -> [Reference] {
        guard parsed.runs.contains(where: { $0.imageURL != nil }) else { return [] }
        let matches = syntax.matches(in: source, range: NSRange(location: 0, length: source.utf16.count))
        guard !matches.isEmpty else { return [] }
        let emptyLabels = matches.map { $0.range(at: 1) }.filter { $0.length == 0 }
        var indexedSource = source
        var indexedMarkdown = parsed
        var indexedMatches = matches
        if !emptyLabels.isEmpty {
            // Foundation reports no source position for an image with an empty alt label.
            let indexed = NSMutableString(string: source)
            for label in emptyLabels.reversed() { indexed.insert("x", at: label.location) }
            indexedSource = indexed as String
            indexedMarkdown = MarkdownAnalysis.parse(indexedSource)
            indexedMatches = syntax.matches(in: indexedSource, range: NSRange(location: 0, length: indexed.length))
        }

        let sourceRanges = MarkdownSourceRanges(indexedSource)
        var candidates = zip(matches, indexedMatches).makeIterator()
        var candidate = candidates.next()
        var result: [Reference] = []
        for run in indexedMarkdown.runs {
            guard let url = run.imageURL, let position = run.markdownSourcePosition,
                  let label = sourceRanges.range(at: position) else { continue }
            while let current = candidate, NSMaxRange(current.1.range) <= label.location {
                candidate = candidates.next()
            }
            guard let current = candidate, NSIntersectionRange(current.1.range(at: 1), label).length > 0 else { continue }
            result.append(Reference(range: current.0.range, url: url))
            candidate = candidates.next()
        }
        return result
    }

    static func localURL(for reference: URL, documentURL: URL?) -> URL? {
        guard reference.scheme == nil || reference.isFileURL, (reference.host ?? "").isEmpty || reference.host == "localhost" else {
            return nil
        }
        var candidates: [URL] = []
        if reference.isFileURL {
            candidates.append(reference)
        } else if let documentURL, let resolved = URL(string: reference.relativeString, relativeTo: documentURL),
                  resolved.isFileURL {
            candidates.append(resolved)
        } else if reference.path.hasPrefix("/") {
            candidates.append(URL(fileURLWithPath: reference.path))
        }

        let paths = [reference.pathComponents, decodedComponents(reference.pathComponents)]
        for direct in candidates {
            let components = decodedComponents(direct.pathComponents)
            if components != direct.pathComponents {
                let decoded = NSString.path(withComponents: components)
                candidates.append(URL(fileURLWithPath: decoded))
            }
        }
        if let documentURL {
            let directory = documentURL.deletingLastPathComponent()
            for path in paths {
                if path.count == 1, let filename = path.last, filename != ".", filename != ".." {
                    let assets = documentURL.deletingPathExtension().lastPathComponent + ".assets"
                    candidates.append(directory.appendingPathComponent(assets).appendingPathComponent(filename))
                    candidates.append(directory.appendingPathComponent("assets").appendingPathComponent(filename))
                } else if let assetFolder = path.lastIndex(where: { $0 == "assets" || $0.hasSuffix(".assets") }),
                          !path[assetFolder...].contains("..") {
                    candidates.append(path[assetFolder...].reduce(directory) { result, component in
                        result.appendingPathComponent(component)
                    })
                }
            }
        }

        return candidates.lazy.map { $0.standardizedFileURL }.first { url in
            guard let attributes = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]) else { return false }
            return attributes.isRegularFile == true && (attributes.fileSize ?? Int.max) <= 20_000_000
        }
    }

    private static func decodedComponents(_ components: [String]) -> [String] {
        components.map { component in
            guard let decoded = component.removingPercentEncoding, !decoded.contains("/"),
                  decoded != ".", decoded != ".." else { return component }
            return decoded
        }
    }

    static func load(_ reference: URL, documentURL: URL?) -> NSImage? {
        guard let url = localURL(for: reference, documentURL: documentURL) else { return nil }
        let attributes = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let timestamp = attributes?.contentModificationDate?.timeIntervalSince1970 ?? 0
        let key = "\(url.absoluteString)\n\(timestamp)\n\(attributes?.fileSize ?? 0)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let pixels = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = NSImage(cgImage: pixels, size: NSSize(width: pixels.width, height: pixels.height))
        cache.setObject(image, forKey: key, cost: pixels.bytesPerRow * pixels.height)
        return image
    }

    static func displaySize(of image: NSImage, maximumWidth: CGFloat) -> NSSize {
        let scale = min(1, max(1, maximumWidth) / image.size.width)
        return NSSize(width: image.size.width * scale, height: image.size.height * scale)
    }
}
