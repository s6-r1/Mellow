import Foundation

nonisolated struct CourseHyperlink: Identifiable, Sendable, Equatable, Hashable {
    let title: String
    let url: URL

    var id: String { "\(url.absoluteString)|\(title)" }
}

nonisolated struct YouTubeVideoInfo: Identifiable, Sendable, Equatable, Hashable {
    let videoID: String
    let watchURL: URL
    let embedURL: URL
    let title: String?

    var id: String { videoID }
}

nonisolated enum YouTubeURLParser: Sendable {
    static func parse(_ url: URL, title: String? = nil) -> YouTubeVideoInfo? {
        guard let host = url.host()?.lowercased() else { return nil }
        let pathComponents = url.pathComponents.filter { $0 != "/" }

        var extractedID: String?
        if host == "youtu.be" || host == "www.youtu.be" {
            extractedID = pathComponents.first
        } else if host.contains("youtube.com") || host.contains("youtube-nocookie.com") {
            if let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
               let vParam = queryItems.first(where: { $0.name == "v" })?.value,
               !vParam.isEmpty {
                extractedID = vParam
            } else if pathComponents.count >= 2,
                      ["embed", "shorts", "live", "v"].contains(pathComponents[0].lowercased()) {
                extractedID = pathComponents[1]
            }
        }

        guard let rawID = extractedID?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              isValidVideoID(rawID) else {
            return nil
        }

        guard let watchURL = URL(string: "https://www.youtube.com/watch?v=\(rawID)"),
              let embedURL = URL(string: "https://www.youtube.com/embed/\(rawID)?playsinline=1&rel=0&fs=1") else {
            return nil
        }

        return YouTubeVideoInfo(
            videoID: rawID,
            watchURL: watchURL,
            embedURL: embedURL,
            title: title
        )
    }

    private static func isValidVideoID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count >= 6, id.count <= 24 else { return false }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")
        return id.unicodeScalars.allSatisfy { allowed.contains($0) }
    }
}

nonisolated private final class LockedLinkDetector: @unchecked Sendable {
    private let lock = NSLock()
    private let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    func matches(in text: String) -> [URL] {
        guard let detector else { return [] }
        lock.lock()
        defer { lock.unlock() }
        let nsText = text as NSString
        return detector.matches(in: text, range: NSRange(location: 0, length: nsText.length))
            .compactMap(\.url)
    }
}

nonisolated enum RichTextLinkFormatter: Sendable {
    private static let divTagRegex = try? NSRegularExpression(pattern: #"<(/?)div\b[^>]*>"#, options: [.caseInsensitive])
    private static let iframeRegex = try? NSRegularExpression(pattern: #"<iframe\b([^>]*)>[\s\S]*?</iframe>"#, options: [.caseInsensitive])
    private static let anchorRegex = try? NSRegularExpression(pattern: #"<a\b[^>]*href=["']([^"']+)["'][^>]*>([\s\S]*?)</a>"#, options: [.caseInsensitive])
    private static let markdownLinkRegex = try? NSRegularExpression(pattern: #"\[([^\]]+)\]\((https?://[^\s\)]+)\)"#, options: [.caseInsensitive])
    private static let linkDetector = LockedLinkDetector()

    /// Extracts the inner HTML of the first `<div>` whose `class` matches `classPattern`,
    /// balancing nested `<div>...</div>` tags so rich content (like Moodle `mediaplugin_youtube`) is never truncated.
    static func extractBalancedDivContent(in html: String, classPattern: String) -> String? {
        let openPattern = #"<div\b[^>]*class=["'][^"']*(?:\#(classPattern))[^"']*["'][^>]*>"#
        guard let openRegex = try? NSRegularExpression(pattern: openPattern, options: [.caseInsensitive]),
              let tagRegex = divTagRegex else {
            return nil
        }

        let nsHTML = html as NSString
        guard let openMatch = openRegex.firstMatch(in: html, range: NSRange(location: 0, length: nsHTML.length)) else {
            return nil
        }

        let contentStart = openMatch.range.location + openMatch.range.length
        let searchRange = NSRange(location: contentStart, length: nsHTML.length - contentStart)
        let tagMatches = tagRegex.matches(in: html, range: searchRange)

        var depth = 1
        for tagMatch in tagMatches {
            let isClosing = tagMatch.range(at: 1).length > 0
            depth += isClosing ? -1 : 1
            if depth == 0 {
                let length = tagMatch.range.location - contentStart
                guard length >= 0 else { return nil }
                return nsHTML.substring(with: NSRange(location: contentStart, length: length))
            }
        }

        return nsHTML.substring(from: contentStart)
    }

    static func htmlToPreservedMarkdown(_ raw: String, baseURL: URL? = nil) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        var working = trimmed

        // 1. Preserve embedded <iframe> media (such as Moodle's YouTube filter embeds).
        if let iframeRegex {
            let nsWorking = working as NSString
            let matches = iframeRegex.matches(in: working, range: NSRange(location: 0, length: nsWorking.length))
            if !matches.isEmpty {
                var rebuilt = ""
                var lastLocation = 0
                for match in matches where match.numberOfRanges >= 2 {
                    let prefixRange = NSRange(location: lastLocation, length: match.range.location - lastLocation)
                    rebuilt += nsWorking.substring(with: prefixRange)

                    let attrs = nsWorking.substring(with: match.range(at: 1))
                    if let rawSrc = firstCapture(in: attrs, pattern: #"src=["']([^"']+)["']"#),
                       let resolvedURL = resolveMeaningfulURL(decodeHTMLEntities(rawSrc), baseURL: baseURL) {
                        if let yt = YouTubeURLParser.parse(resolvedURL) {
                            let rawTitle = firstCapture(in: attrs, pattern: #"title=["']([^"']+)["']"#)
                            let cleanTitle = rawTitle.map { decodeHTMLEntities($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
                            let label = cleanTitle.isEmpty || cleanTitle.lowercased() == "youtube video player"
                                ? "YouTube Video"
                                : cleanTitle
                            let escaped = escapeMarkdownLabel(label)
                            rebuilt += "\n[\(escaped)](\(yt.watchURL.absoluteString))\n"
                        } else {
                            let rawTitle = firstCapture(in: attrs, pattern: #"title=["']([^"']+)["']"#)
                            let label = rawTitle.map { decodeHTMLEntities($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
                            let safeLabel = label.isEmpty ? (resolvedURL.host() ?? "Embedded Link") : label
                            rebuilt += "\n[\(escapeMarkdownLabel(safeLabel))](\(resolvedURL.absoluteString))\n"
                        }
                    }

                    lastLocation = match.range.location + match.range.length
                }
                if lastLocation < nsWorking.length {
                    rebuilt += nsWorking.substring(from: lastLocation)
                }
                working = rebuilt
            }
        }

        // 2. Preserve <a href="..."> anchor tags as Markdown links before stripping HTML tags.
        if let regex = anchorRegex {
            let nsWorking = working as NSString
            let matches = regex.matches(in: working, range: NSRange(location: 0, length: nsWorking.length))
            if !matches.isEmpty {
                var rebuilt = ""
                var lastLocation = 0
                for match in matches where match.numberOfRanges >= 3 {
                    let prefixRange = NSRange(location: lastLocation, length: match.range.location - lastLocation)
                    rebuilt += nsWorking.substring(with: prefixRange)

                    let rawHref = decodeHTMLEntities(nsWorking.substring(with: match.range(at: 1)))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let rawLabel = nsWorking.substring(with: match.range(at: 2))
                    let cleanLabel = stripTagsAndDecodeEntities(rawLabel)
                        .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                        .trimmingCharacters(in: .whitespacesAndNewlines)

                    if let resolvedURL = resolveMeaningfulURL(rawHref, baseURL: baseURL) {
                        let normalizedURL = YouTubeURLParser.parse(resolvedURL)?.watchURL ?? resolvedURL
                        let safeLabel = cleanLabel.isEmpty ? (normalizedURL.host() ?? normalizedURL.absoluteString) : cleanLabel
                        rebuilt += "[\(escapeMarkdownLabel(safeLabel))](\(normalizedURL.absoluteString))"
                    } else if !cleanLabel.isEmpty {
                        rebuilt += cleanLabel
                    }

                    lastLocation = match.range.location + match.range.length
                }
                if lastLocation < nsWorking.length {
                    rebuilt += nsWorking.substring(from: lastLocation)
                }
                working = rebuilt
            }
        }

        // 3. Preserve logical line breaks around block elements.
        working = working
            .replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"</(?:p|div|li|h[1-6]|tr)>"#, with: "\n", options: [.regularExpression, .caseInsensitive])

        let plainWithLinks = stripTagsAndDecodeEntities(working)
        let lines = plainWithLinks
            .components(separatedBy: .newlines)
            .map { line in
                line
                    .replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .filter { !$0.isEmpty }

        return lines.joined(separator: "\n")
    }

    static func extractLinks(
        from text: String,
        excluding excludedURLStrings: Set<String> = []
    ) -> [CourseHyperlink] {
        guard !text.isEmpty, text.localizedCaseInsensitiveContains("http") else { return [] }

        var results: [CourseHyperlink] = []
        var seenURLs: Set<String> = excludedURLStrings

        // 1. Markdown links: [title](url)
        if let mdRegex = markdownLinkRegex {
            let nsText = text as NSString
            let matches = mdRegex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
            for match in matches where match.numberOfRanges >= 3 {
                let rawTitle = nsText.substring(with: match.range(at: 1))
                    .replacingOccurrences(of: "\\[", with: "[")
                    .replacingOccurrences(of: "\\]", with: "]")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let urlString = nsText.substring(with: match.range(at: 2))
                if let url = URL(string: urlString), !seenURLs.contains(url.absoluteString) {
                    seenURLs.insert(url.absoluteString)
                    results.append(CourseHyperlink(title: rawTitle.isEmpty ? url.absoluteString : rawTitle, url: url))
                }
            }
        }

        // 2. Bare URLs not already captured inside Markdown syntax.
        for url in linkDetector.matches(in: text) {
            guard let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  !seenURLs.contains(url.absoluteString) else {
                continue
            }
            seenURLs.insert(url.absoluteString)
            results.append(CourseHyperlink(title: url.host() ?? url.absoluteString, url: url))
        }

        return results
    }

    static func attributedString(from markdownText: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        if let parsed = try? AttributedString(markdown: markdownText, options: options) {
            return parsed
        }
        return AttributedString(markdownText)
    }

    static func resolveMeaningfulURL(_ rawHref: String, baseURL: URL?) -> URL? {
        var trimmed = rawHref.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("#"),
              !trimmed.lowercased().hasPrefix("javascript:"),
              !trimmed.lowercased().hasPrefix("mailto:") else {
            return nil
        }
        if trimmed.hasPrefix("//") {
            trimmed = "https:" + trimmed
        }
        guard let url = URL(string: trimmed, relativeTo: baseURL)?.absoluteURL,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        let lowerPath = url.path.lowercased()
        if lowerPath.contains("/course/mod.php") || lowerPath.contains("completion.php") {
            return nil
        }
        return url
    }

    private static func escapeMarkdownLabel(_ label: String) -> String {
        label
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
    }

    private static func firstCapture(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let nsText = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: nsText.length)),
              match.numberOfRanges >= 2 else {
            return nil
        }
        return nsText.substring(with: match.range(at: 1))
    }

    private static func stripTagsAndDecodeEntities(_ raw: String) -> String {
        let stripped = raw.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        return decodeHTMLEntities(stripped)
    }

    static func decodeHTMLEntities(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#039;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }
}
