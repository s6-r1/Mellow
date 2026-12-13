import Foundation
import UniformTypeIdentifiers

nonisolated struct DownloadedModuleFile: Sendable, Equatable {
    let localURL: URL
    let fileName: String
    let mimeType: String?
    let resolvedRemoteURL: URL
}

nonisolated enum MoodleFileDownloadError: LocalizedError, Sendable, Equatable {
    case missingDownloadURL
    case emptyResponse
    case unsupportedWebResource(URL)
    case unauthorized

    var errorDescription: String? {
        switch self {
        case .missingDownloadURL:
            return "This Moodle item does not provide a downloadable file URL."
        case .emptyResponse:
            return "The Moodle server returned an empty file."
        case .unsupportedWebResource:
            return "This Moodle resource renders as a web page rather than a direct file."
        case .unauthorized:
            return "Your Moodle session expired. Reconnect your account and try again."
        }
    }
}

nonisolated enum MoodleFileDownloadHelper: Sendable {
    static let sessionCacheDirectoryName = "MellowSessionCache"

    static func sessionCacheRoot(baseDirectory: URL? = nil) -> URL {
        (baseDirectory ?? FileManager.default.temporaryDirectory)
            .appending(path: sessionCacheDirectoryName)
    }

    static func cacheDirectory(for accountID: String, baseDirectory: URL? = nil) -> URL {
        let root = sessionCacheRoot(baseDirectory: baseDirectory)
        let sanitizedAccount = accountID
            .replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression)
        return root.appending(path: sanitizedAccount)
    }

    static func clearSessionCache(baseDirectory: URL? = nil) {
        let root = sessionCacheRoot(baseDirectory: baseDirectory)
        let rootPath = root.path(percentEncoded: false)
        if FileManager.default.fileExists(atPath: rootPath) {
            try? FileManager.default.removeItem(atPath: rootPath)
        }

        if baseDirectory == nil,
           let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let legacyCachePath = appSupport.appending(path: "Mellow/Cache").path(percentEncoded: false)
            if FileManager.default.fileExists(atPath: legacyCachePath) {
                try? FileManager.default.removeItem(atPath: legacyCachePath)
            }
        }
    }

    static func cacheDestinationURL(
        accountID: String,
        moduleID: Int,
        fileName: String,
        mimeType: String? = nil,
        baseDirectory: URL? = nil
    ) -> URL {
        let dir = cacheDirectory(for: accountID, baseDirectory: baseDirectory)
        let sanitizedName = sanitizeFileName(fileName, mimeType: mimeType)
        return dir.appending(path: "\(moduleID)_\(sanitizedName)")
    }

    static func sanitizeFileName(_ rawName: String, mimeType: String? = nil) -> String {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        var cleaned = trimmed
            .replacingOccurrences(of: "[/:\\\\*?\"<>|]", with: "_", options: .regularExpression)
        if cleaned.isEmpty {
            cleaned = "resource"
        }

        let currentExt = (cleaned as NSString).pathExtension
        if currentExt.isEmpty,
           let mimeType,
           let utType = UTType(mimeType: mimeType),
           let preferredExt = utType.preferredFilenameExtension {
            cleaned += ".\(preferredExt)"
        }
        return cleaned
    }

    static func extractDirectPluginFileURL(fromResourceHTML html: String, baseURL: URL) -> URL? {
        let patterns = [
            #"<div[^>]*class="[^"]*resourceworkaround[^"]*"[^>]*>[\s\S]*?<a\b[^>]*href=["']([^"']+)["']"#,
            #"<object\b[^>]*data=["']([^"']*pluginfile\.php[^"']*)["']"#,
            #"<embed\b[^>]*src=["']([^"']*pluginfile\.php[^"']*)["']"#,
            #"<iframe\b[^>]*src=["']([^"']*pluginfile\.php[^"']*)["']"#,
            #"<a\b[^>]*href=["']([^"']*pluginfile\.php[^"']*)["']"#,
            #"<meta\b[^>]*http-equiv=["']refresh["'][^>]*content=["'][^"']*url=([^"'\s>]+)"#,
            #"(?:window\.)?location(?:\.href)?\s*=\s*["']([^"']*pluginfile\.php[^"']*)["']"#,
            #"((?:https?:)?//[^\s"'<>]*pluginfile\.php[^\s"'<>]+|/pluginfile\.php[^\s"'<>]+)"#
        ]

        let nsHTML = html as NSString
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                continue
            }
            if let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: nsHTML.length)),
               match.numberOfRanges >= 2 {
                let rawHref = RichTextLinkFormatter.decodeHTMLEntities(nsHTML.substring(with: match.range(at: 1)))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if let resolved = URL(string: rawHref, relativeTo: baseURL)?.absoluteURL {
                    return resolved
                }
            }
        }
        return nil
    }
}

actor MoodleFileDownloader {
    func downloadModuleFile(
        accountID: String,
        moduleID: Int,
        moduleName: String,
        preferredFileName: String?,
        preferredMimeType: String?,
        fileURLString: String?,
        webURLString: String?,
        credentials: KeychainCredentials,
        onProgress: @escaping @Sendable (Double, Int64?) -> Void
    ) async throws -> DownloadedModuleFile {
        let rawTargetString = fileURLString ?? webURLString
        guard let rawTargetString,
              let rawTargetURL = URL(string: rawTargetString) else {
            throw MoodleFileDownloadError.missingDownloadURL
        }

        switch credentials.authKind {
        case .mobileToken:
            let authenticatedURL: URL
            if rawTargetURL.path.contains("pluginfile.php") {
                authenticatedURL = MoodleEndpoint.authenticatedFileURL(
                    from: rawTargetURL,
                    token: credentials.token
                ) ?? rawTargetURL
            } else {
                authenticatedURL = rawTargetURL
            }

            let session = URLSession(configuration: .ephemeral)
            defer { session.finishTasksAndInvalidate() }

            let request = URLRequest(url: authenticatedURL)
            return try await streamDownload(
                request: request,
                session: session,
                accountID: accountID,
                moduleID: moduleID,
                fallbackName: preferredFileName ?? moduleName,
                preferredMimeType: preferredMimeType,
                onProgress: onProgress
            )

        case .webSession:
            let cookies = credentials.cookies ?? []
            let (session, storage) = makeCookieSession(cookies: cookies, siteURL: credentials.siteURL)
            defer { session.finishTasksAndInvalidate() }

            return try await downloadWithWebSession(
                targetURL: rawTargetURL,
                session: session,
                cookies: cookies,
                storage: storage,
                accountID: accountID,
                moduleID: moduleID,
                fallbackName: preferredFileName ?? moduleName,
                preferredMimeType: preferredMimeType,
                allowHTMLResolution: true,
                onProgress: onProgress
            )
        }
    }

    private func downloadWithWebSession(
        targetURL: URL,
        session: URLSession,
        cookies: [CodableHTTPCookie],
        storage: HTTPCookieStorage,
        accountID: String,
        moduleID: Int,
        fallbackName: String,
        preferredMimeType: String?,
        allowHTMLResolution: Bool,
        onProgress: @escaping @Sendable (Double, Int64?) -> Void
    ) async throws -> DownloadedModuleFile {
        let request = authorizedRequest(for: targetURL, cookies: cookies, storage: storage)
        let (bytes, response) = try await session.bytes(for: request)

        guard let http = response as? HTTPURLResponse else {
            throw MoodleFileDownloadError.emptyResponse
        }
        if !(200...299).contains(http.statusCode) {
            throw MoodleAPIError.httpError(statusCode: http.statusCode)
        }

        let finalURL = response.url ?? targetURL
        if finalURL.path.contains("/login/") {
            throw MoodleFileDownloadError.unauthorized
        }

        let responseMime = http.mimeType?.lowercased()
        if let responseMime, responseMime.contains("text/html") {
            var htmlData = Data()
            for try await byte in bytes {
                htmlData.append(byte)
                if htmlData.count > 2_000_000 { break }
            }
            let html = String(data: htmlData, encoding: .utf8) ?? ""
            if MoodleWebSessionHTMLParser.isLoginHTML(html) {
                throw MoodleFileDownloadError.unauthorized
            }

            if allowHTMLResolution {
                if let resolvedPluginFile = MoodleFileDownloadHelper.extractDirectPluginFileURL(
                    fromResourceHTML: html,
                    baseURL: finalURL
                ) {
                    return try await downloadWithWebSession(
                        targetURL: resolvedPluginFile,
                        session: session,
                        cookies: cookies,
                        storage: storage,
                        accountID: accountID,
                        moduleID: moduleID,
                        fallbackName: fallbackName,
                        preferredMimeType: preferredMimeType,
                        allowHTMLResolution: false,
                        onProgress: onProgress
                    )
                }

                if finalURL.path.lowercased().contains("/mod/resource/view.php"),
                   var components = URLComponents(url: finalURL, resolvingAgainstBaseURL: false),
                   !(components.queryItems?.contains(where: { $0.name == "redirect" }) ?? false) {
                    var items = components.queryItems ?? []
                    items.append(URLQueryItem(name: "redirect", value: "1"))
                    components.queryItems = items
                    if let redirectURL = components.url {
                        return try await downloadWithWebSession(
                            targetURL: redirectURL,
                            session: session,
                            cookies: cookies,
                            storage: storage,
                            accountID: accountID,
                            moduleID: moduleID,
                            fallbackName: fallbackName,
                            preferredMimeType: preferredMimeType,
                            allowHTMLResolution: false,
                            onProgress: onProgress
                        )
                    }
                }
            }
            throw MoodleFileDownloadError.unsupportedWebResource(finalURL)
        }

        let expectedLength = http.expectedContentLength > 0 ? http.expectedContentLength : nil
        let effectiveMime = responseMime ?? preferredMimeType
        let resolvedName = resolveFileName(
            preferred: fallbackName,
            suggestedFilename: http.suggestedFilename,
            remoteURL: finalURL,
            mimeType: effectiveMime
        )

        let destinationURL = MoodleFileDownloadHelper.cacheDestinationURL(
            accountID: accountID,
            moduleID: moduleID,
            fileName: resolvedName,
            mimeType: effectiveMime
        )

        _ = try await writeDownloadedBytes(
            bytes,
            expectedLength: expectedLength,
            to: destinationURL,
            onProgress: onProgress
        )

        return DownloadedModuleFile(
            localURL: destinationURL,
            fileName: destinationURL.lastPathComponent,
            mimeType: effectiveMime,
            resolvedRemoteURL: finalURL
        )
    }

    private func streamDownload(
        request: URLRequest,
        session: URLSession,
        accountID: String,
        moduleID: Int,
        fallbackName: String,
        preferredMimeType: String?,
        onProgress: @escaping @Sendable (Double, Int64?) -> Void
    ) async throws -> DownloadedModuleFile {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw MoodleFileDownloadError.emptyResponse
        }
        if !(200...299).contains(http.statusCode) {
            throw MoodleAPIError.httpError(statusCode: http.statusCode)
        }

        guard let finalURL = response.url ?? request.url else {
            throw MoodleFileDownloadError.missingDownloadURL
        }
        let effectiveMime = http.mimeType?.lowercased() ?? preferredMimeType
        let expectedLength = http.expectedContentLength > 0 ? http.expectedContentLength : nil

        if let effectiveMime, effectiveMime.contains("application/json") {
            var jsonData = Data()
            for try await byte in bytes {
                jsonData.append(byte)
                if jsonData.count > 131_072 { break }
            }
            try MoodleResponseDecoder().interceptMoodleErrorIfPresent(in: jsonData)
            throw MoodleFileDownloadError.emptyResponse
        }

        let resolvedName = resolveFileName(
            preferred: fallbackName,
            suggestedFilename: http.suggestedFilename,
            remoteURL: finalURL,
            mimeType: effectiveMime
        )

        let destinationURL = MoodleFileDownloadHelper.cacheDestinationURL(
            accountID: accountID,
            moduleID: moduleID,
            fileName: resolvedName,
            mimeType: effectiveMime
        )

        _ = try await writeDownloadedBytes(
            bytes,
            expectedLength: expectedLength,
            to: destinationURL,
            onProgress: onProgress
        )

        return DownloadedModuleFile(
            localURL: destinationURL,
            fileName: destinationURL.lastPathComponent,
            mimeType: effectiveMime,
            resolvedRemoteURL: finalURL
        )
    }

    private func writeDownloadedBytes(
        _ bytes: URLSession.AsyncBytes,
        expectedLength: Int64?,
        to destinationURL: URL,
        onProgress: @escaping @Sendable (Double, Int64?) -> Void
    ) async throws -> Int64 {
        try ensureCacheDirectory(for: destinationURL)
        let tempURL = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).part")
        FileManager.default.createFile(atPath: tempURL.path(percentEncoded: false), contents: nil)
        let handle = try FileHandle(forWritingTo: tempURL)

        var receivedBytes: Int64 = 0
        var buffer = Data()
        buffer.reserveCapacity(65_536)

        do {
            for try await byte in bytes {
                buffer.append(byte)
                receivedBytes += 1
                if buffer.count >= 65_536 {
                    try handle.write(contentsOf: buffer)
                    buffer.removeAll(keepingCapacity: true)
                    let progress = expectedLength.map { min(Double(receivedBytes) / Double($0), 0.99) } ?? 0.5
                    onProgress(progress, expectedLength)
                }
            }
            if !buffer.isEmpty {
                try handle.write(contentsOf: buffer)
            }
            try handle.close()
        } catch {
            try? handle.close()
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        }

        guard receivedBytes > 0 else {
            try? FileManager.default.removeItem(at: tempURL)
            throw MoodleFileDownloadError.emptyResponse
        }

        try placeDownloadedFile(from: tempURL, to: destinationURL)
        onProgress(1.0, receivedBytes)
        return receivedBytes
    }

    private func resolveFileName(
        preferred: String,
        suggestedFilename: String?,
        remoteURL: URL,
        mimeType: String?
    ) -> String {
        if let suggestedFilename,
           !suggestedFilename.isEmpty,
           suggestedFilename != "view.php",
           suggestedFilename != "pluginfile.php" {
            return MoodleFileDownloadHelper.sanitizeFileName(suggestedFilename, mimeType: mimeType)
        }
        let remoteLast = remoteURL.lastPathComponent
        if !remoteLast.isEmpty,
           remoteLast != "view.php",
           remoteLast != "pluginfile.php",
           !(remoteLast as NSString).pathExtension.isEmpty {
            return MoodleFileDownloadHelper.sanitizeFileName(remoteLast, mimeType: mimeType)
        }
        return MoodleFileDownloadHelper.sanitizeFileName(preferred, mimeType: mimeType)
    }

    private func ensureCacheDirectory(for destinationURL: URL) throws {
        let dir = destinationURL.deletingLastPathComponent()
        let dirPath = dir.path(percentEncoded: false)
        if !FileManager.default.fileExists(atPath: dirPath) {
            try FileManager.default.createDirectory(atPath: dirPath, withIntermediateDirectories: true)
        }
    }

    private func placeDownloadedFile(from tempURL: URL, to destinationURL: URL) throws {
        let destinationPath = destinationURL.path(percentEncoded: false)
        if FileManager.default.fileExists(atPath: destinationPath) {
            try FileManager.default.removeItem(atPath: destinationPath)
        }
        do {
            try FileManager.default.moveItem(at: tempURL, to: destinationURL)
        } catch {
            if FileManager.default.fileExists(atPath: destinationPath) {
                _ = try FileManager.default.replaceItemAt(destinationURL, withItemAt: tempURL)
            } else {
                try? FileManager.default.removeItem(at: tempURL)
                throw error
            }
        }
    }

    private func makeCookieSession(
        cookies: [CodableHTTPCookie],
        siteURL: URL
    ) -> (URLSession, HTTPCookieStorage) {
        let configuration = URLSessionConfiguration.ephemeral
        let storage = HTTPCookieStorage()
        let httpCookies = cookies.compactMap { $0.toHTTPCookie() }
        storage.setCookies(httpCookies, for: siteURL, mainDocumentURL: siteURL)
        for cookie in httpCookies {
            storage.setCookie(cookie)
        }
        configuration.httpCookieStorage = storage
        configuration.httpShouldSetCookies = true
        let delegate = FileDownloaderRedirectDelegate(cookies: cookies, storage: storage)
        return (URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil), storage)
    }

    private func authorizedRequest(
        for url: URL,
        cookies: [CodableHTTPCookie],
        storage: HTTPCookieStorage
    ) -> URLRequest {
        Self.makeAuthorizedRequest(for: url, cookies: cookies, storage: storage)
    }

    nonisolated static func makeAuthorizedRequest(
        for url: URL,
        cookies: [CodableHTTPCookie],
        storage: HTTPCookieStorage
    ) -> URLRequest {
        var request = URLRequest(url: url)
        let host = url.host()?.lowercased() ?? ""
        let path = url.path.isEmpty ? "/" : url.path
        let storedNames = Set((storage.cookies(for: url) ?? []).map(\.name))

        let fallbackCookies = cookies.filter { cookie in
            guard !storedNames.contains(cookie.name) else { return false }
            let cookieDomain = cookie.domain
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
                .lowercased()
            let domainMatches = !cookieDomain.isEmpty &&
                (host == cookieDomain || host.hasSuffix("." + cookieDomain))
            let pathMatches = path.hasPrefix(cookie.path) || cookie.path == "/"
            return domainMatches && pathMatches
        }

        if !fallbackCookies.isEmpty {
            let storedPairs = (storage.cookies(for: url) ?? []).map { "\($0.name)=\($0.value)" }
            let extraPairs = fallbackCookies.map { "\($0.name)=\($0.value)" }
            request.setValue((storedPairs + extraPairs).joined(separator: "; "), forHTTPHeaderField: "Cookie")
        }
        return request
    }
}

private nonisolated final class FileDownloaderRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    private let cookies: [CodableHTTPCookie]
    private let storage: HTTPCookieStorage

    init(cookies: [CodableHTTPCookie], storage: HTTPCookieStorage) {
        self.cookies = cookies
        self.storage = storage
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let targetURL = request.url else {
            completionHandler(request)
            return
        }
        var updated = MoodleFileDownloader.makeAuthorizedRequest(for: targetURL, cookies: cookies, storage: storage)
        updated.httpMethod = request.httpMethod
        completionHandler(updated)
    }
}
