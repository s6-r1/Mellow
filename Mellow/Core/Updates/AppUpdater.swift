import AppKit
import Foundation
import Observation
import Security

nonisolated struct SemanticVersion: Comparable, Sendable, Equatable, Hashable {
    let major: Int
    let minor: Int
    let patch: Int
    let prerelease: String?
    let normalizedText: String

    init?(parsing raw: String) {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }

        if let plusIndex = trimmed.firstIndex(of: "+") {
            trimmed = String(trimmed[..<plusIndex])
        }

        let parts = trimmed.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let corePart = String(parts[0])
        let prePart = parts.count > 1 && !parts[1].isEmpty ? String(parts[1]) : nil

        let rawNumbers = corePart.split(separator: ".", omittingEmptySubsequences: false)
        guard !rawNumbers.isEmpty, rawNumbers.count <= 4 else { return nil }

        var numbers: [Int] = []
        for segment in rawNumbers {
            guard let value = Int(segment), value >= 0 else { return nil }
            numbers.append(value)
        }

        self.major = numbers[0]
        self.minor = numbers.count > 1 ? numbers[1] : 0
        self.patch = numbers.count > 2 ? numbers[2] : 0
        self.prerelease = prePart
        self.normalizedText = trimmed
    }

    static func == (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        lhs.major == rhs.major &&
        lhs.minor == rhs.minor &&
        lhs.patch == rhs.patch &&
        lhs.prerelease == rhs.prerelease
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(major)
        hasher.combine(minor)
        hasher.combine(patch)
        hasher.combine(prerelease)
    }

    static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil):
            return false
        case (.some, nil):
            return true
        case (nil, .some):
            return false
        case (.some(let left), .some(let right)):
            return left.compare(right, options: .numeric) == .orderedAscending
        }
    }
}

nonisolated struct GitHubReleaseAssetDTO: Decodable, Sendable, Equatable {
    let name: String
    let browserDownloadURL: URL
    let size: Int64
    let contentType: String?

    private enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
        case size
        case contentType = "content_type"
    }
}

nonisolated struct GitHubReleaseDTO: Decodable, Sendable, Equatable {
    let tagName: String
    let name: String?
    let body: String?
    let htmlURL: URL
    let publishedAt: String?
    let draft: Bool
    let prerelease: Bool
    let assets: [GitHubReleaseAssetDTO]

    private enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case publishedAt = "published_at"
        case draft
        case prerelease
        case assets
    }
}

nonisolated struct UpdateReleaseInfo: Sendable, Equatable, Identifiable {
    var id: String { tagName }
    let version: SemanticVersion
    let displayVersion: String
    let tagName: String
    let title: String
    let releaseNotes: String
    let publishedAt: Date?
    let dmgURL: URL?
    let assetName: String?
    let assetSizeBytes: Int64?
    let htmlURL: URL
}

nonisolated enum AppUpdaterError: LocalizedError, Sendable {
    case invalidResponse
    case httpError(Int)
    case missingDMGAsset(URL)
    case downloadFailed(String)
    case mountFailed(String)
    case appBundleNotFoundInDMG
    case bundleIdentifierMismatch(expected: String, actual: String?)
    case codeSignatureInvalid(String)
    case installationFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "GitHub returned an unexpected response while checking for updates."
        case .httpError(let status):
            return "GitHub Releases returned HTTP \(status)."
        case .missingDMGAsset:
            return "The latest GitHub release does not contain a macOS .dmg installer yet."
        case .downloadFailed(let message):
            return "Could not download the update: \(message)"
        case .mountFailed(let message):
            return "Could not open the downloaded disk image: \(message)"
        case .appBundleNotFoundInDMG:
            return "Mellow.app was not found inside the downloaded disk image."
        case .bundleIdentifierMismatch(let expected, let actual):
            return "Downloaded app bundle identifier (\(actual ?? "unknown")) does not match \(expected)."
        case .codeSignatureInvalid(let detail):
            return "Update signature verification failed: \(detail)"
        case .installationFailed(let message):
            return "Could not install the update: \(message)"
        }
    }
}

nonisolated enum GitHubReleaseParser {
    static func parseLatestUpdate(
        from data: Data,
        currentVersionString: String,
        includePrereleases: Bool = false
    ) throws -> UpdateReleaseInfo? {
        let release = try JSONDecoder().decode(GitHubReleaseDTO.self, from: data)
        guard !release.draft else { return nil }
        if !includePrereleases && release.prerelease {
            return nil
        }

        guard let latestVersion = SemanticVersion(parsing: release.tagName),
              let currentVersion = SemanticVersion(parsing: currentVersionString),
              latestVersion > currentVersion else {
            return nil
        }

        let dmgAsset = release.assets.first {
            $0.name.lowercased().hasSuffix(".dmg")
        }

        let trimmedTitle = release.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (trimmedTitle?.isEmpty == false) ? trimmedTitle! : "Mellow \(latestVersion.normalizedText)"
        let notes = release.body?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let publishedDate: Date? = release.publishedAt.flatMap { raw in
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let parsed = iso.date(from: raw) { return parsed }
            iso.formatOptions = [.withInternetDateTime]
            return iso.date(from: raw)
        }

        return UpdateReleaseInfo(
            version: latestVersion,
            displayVersion: latestVersion.normalizedText,
            tagName: release.tagName,
            title: title,
            releaseNotes: notes,
            publishedAt: publishedDate,
            dmgURL: dmgAsset?.browserDownloadURL,
            assetName: dmgAsset?.name,
            assetSizeBytes: dmgAsset?.size,
            htmlURL: release.htmlURL
        )
    }
}

enum UpdateState: Sendable, Equatable {
    case idle
    case checking
    case upToDate(checkedAt: Date, currentVersion: String)
    case available(UpdateReleaseInfo)
    case downloading(UpdateReleaseInfo, progress: Double, bytesWritten: Int64, totalBytes: Int64)
    case readyToInstall(UpdateReleaseInfo, dmgURL: URL)
    case installing(UpdateReleaseInfo)
    case failed(String)
}

@MainActor
@Observable
final class AppUpdater {
    static let owner = "s6-r1"
    static let repo = "Mellow"
    static let latestReleaseEndpoint = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/releases/latest")!
    static let releasesPageURL = URL(string: "https://github.com/\(owner)/\(repo)/releases")!

    private static let autoCheckKey = "updates.automaticallyChecksForUpdates"
    private static let autoDownloadKey = "updates.automaticallyDownloadsUpdates"
    private static let lastCheckedKey = "updates.lastCheckedAt"
    private static let checkInterval: TimeInterval = 86_400

    private(set) var state: UpdateState = .idle
    private(set) var lastCheckedAt: Date?

    var automaticallyChecksForUpdates: Bool {
        didSet {
            userDefaults.set(automaticallyChecksForUpdates, forKey: Self.autoCheckKey)
        }
    }

    var automaticallyDownloadsUpdates: Bool {
        didSet {
            userDefaults.set(automaticallyDownloadsUpdates, forKey: Self.autoDownloadKey)
        }
    }

    private let userDefaults: UserDefaults
    private let session: URLSession
    private var didRunLaunchCheck = false
    private var downloadTask: Task<Void, Never>?

    var currentVersionString: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "1.0.1"
    }

    var currentBuildString: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "1"
    }

    var readyToInstallInfo: (release: UpdateReleaseInfo, dmgURL: URL)? {
        if case .readyToInstall(let release, let dmgURL) = state {
            return (release, dmgURL)
        }
        return nil
    }

    var readyToInstallVersion: String? {
        readyToInstallInfo?.release.displayVersion
    }

    var availableRelease: UpdateReleaseInfo? {
        switch state {
        case .available(let release),
             .downloading(let release, _, _, _),
             .readyToInstall(let release, _),
             .installing(let release):
            return release
        case .idle, .checking, .upToDate, .failed:
            return nil
        }
    }

    var isBusy: Bool {
        switch state {
        case .checking, .downloading, .installing:
            return true
        case .idle, .upToDate, .available, .readyToInstall, .failed:
            return false
        }
    }

    static func restartTitle(forVersion version: String) -> String {
        "Restart to Update to Mellow \(version)"
    }

    init(userDefaults: UserDefaults = .standard, session: URLSession = .shared) {
        self.userDefaults = userDefaults
        self.session = session

        if userDefaults.object(forKey: Self.autoCheckKey) == nil {
            userDefaults.set(true, forKey: Self.autoCheckKey)
        }
        if userDefaults.object(forKey: Self.autoDownloadKey) == nil {
            userDefaults.set(true, forKey: Self.autoDownloadKey)
        }

        self.automaticallyChecksForUpdates = userDefaults.bool(forKey: Self.autoCheckKey)
        self.automaticallyDownloadsUpdates = userDefaults.bool(forKey: Self.autoDownloadKey)
        self.lastCheckedAt = userDefaults.object(forKey: Self.lastCheckedKey) as? Date
    }

    func checkOnLaunchIfNeeded() async {
        guard !didRunLaunchCheck else { return }
        didRunLaunchCheck = true

        let env = ProcessInfo.processInfo.environment
        guard env["XCTestConfigurationFilePath"] == nil,
              env["XCODE_RUNNING_FOR_PREVIEWS"] != "1" else {
            return
        }

        guard automaticallyChecksForUpdates else { return }

        if let lastCheckedAt,
           Date.now.timeIntervalSince(lastCheckedAt) < Self.checkInterval {
            return
        }

        await checkForUpdates(userInitiated: false)
    }

    func checkForUpdates(userInitiated: Bool) async {
        if case .checking = state { return }
        if case .downloading = state { return }
        if case .installing = state { return }

        let previousState = state
        state = .checking

        do {
            var request = URLRequest(url: Self.latestReleaseEndpoint)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 20
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
            request.setValue("Mellow/\(currentVersionString)", forHTTPHeaderField: "User-Agent")

            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw AppUpdaterError.invalidResponse
            }
            guard (200...299).contains(http.statusCode) else {
                throw AppUpdaterError.httpError(http.statusCode)
            }

            let checkedAt = Date.now
            lastCheckedAt = checkedAt
            userDefaults.set(checkedAt, forKey: Self.lastCheckedKey)

            guard let update = try GitHubReleaseParser.parseLatestUpdate(
                from: data,
                currentVersionString: currentVersionString
            ) else {
                state = .upToDate(checkedAt: checkedAt, currentVersion: currentVersionString)
                return
            }

            if let cachedDMG = cachedDMGURLIfComplete(for: update) {
                state = .readyToInstall(update, dmgURL: cachedDMG)
                return
            }

            state = .available(update)

            if automaticallyDownloadsUpdates, update.dmgURL != nil {
                await downloadUpdate(update)
            }
        } catch {
            if userInitiated {
                state = .failed(error.localizedDescription)
            } else {
                state = previousState
            }
        }
    }

    func downloadUpdate(_ release: UpdateReleaseInfo) async {
        guard let remoteDMGURL = release.dmgURL else {
            NSWorkspace.shared.open(release.htmlURL)
            state = .failed("This release does not have a .dmg installer attached. Opened GitHub Releases.")
            return
        }

        if let cachedDMG = cachedDMGURLIfComplete(for: release) {
            state = .readyToInstall(release, dmgURL: cachedDMG)
            return
        }

        downloadTask?.cancel()

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let expectedBytes = release.assetSizeBytes ?? 0
            self.state = .downloading(release, progress: 0, bytesWritten: 0, totalBytes: expectedBytes)

            do {
                let destinationURL = try self.dmgCacheURL(for: release)
                try FileManager.default.createDirectory(
                    at: destinationURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )

                let downloadedTempURL = try await DMGDownloader.download(
                    from: remoteDMGURL,
                    expectedTotalBytes: expectedBytes,
                    userAgent: "Mellow/\(self.currentVersionString)"
                ) { [weak self] progress, written, total in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if case .downloading(let currentRelease, _, _, _) = self.state,
                           currentRelease.tagName == release.tagName {
                            self.state = .downloading(
                                release,
                                progress: progress,
                                bytesWritten: written,
                                totalBytes: total
                            )
                        }
                    }
                }

                if FileManager.default.fileExists(atPath: destinationURL.path) {
                    try? FileManager.default.removeItem(at: destinationURL)
                }
                try FileManager.default.moveItem(at: downloadedTempURL, to: destinationURL)

                self.state = .readyToInstall(release, dmgURL: destinationURL)
            } catch is CancellationError {
                self.state = .available(release)
            } catch {
                self.state = .failed(error.localizedDescription)
            }
        }

        downloadTask = task
        await task.value
    }

    func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
        if case .downloading(let release, _, _, _) = state {
            state = .available(release)
        }
    }

    func installReadyUpdate() async {
        guard case .readyToInstall(let release, let dmgURL) = state else {
            if case .available(let available) = state {
                await downloadUpdate(available)
                if case .readyToInstall = state {
                    await installReadyUpdate()
                }
            }
            return
        }

        state = .installing(release)

        do {
            let currentBundleURL = Bundle.main.bundleURL
            let currentBundleID = Bundle.main.bundleIdentifier ?? "sa.Mellow"
            let currentTeamID = try? await Self.readCodeSigningTeamIdentifier(at: currentBundleURL)

            let stagedAppURL = try await Task.detached(priority: .userInitiated) {
                try Self.stageVerifiedApp(
                    fromDMG: dmgURL,
                    expectedBundleID: currentBundleID,
                    expectedTeamID: currentTeamID
                )
            }.value

            let targetAppURL = Self.resolveTargetInstallURL(currentBundleURL: currentBundleURL)
            try Self.scheduleReplaceAndRelaunch(
                stagedAppURL: stagedAppURL,
                targetAppURL: targetAppURL,
                currentPID: ProcessInfo.processInfo.processIdentifier
            )

            NSApplication.shared.terminate(nil)
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    private func dmgCacheURL(for release: UpdateReleaseInfo) throws -> URL {
        let appSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let safeTag = release.tagName.replacingOccurrences(of: "/", with: "_")
        let fileName = release.assetName ?? "Mellow-\(release.displayVersion).dmg"
        return appSupport
            .appendingPathComponent("Mellow", isDirectory: true)
            .appendingPathComponent("Updates", isDirectory: true)
            .appendingPathComponent(safeTag, isDirectory: true)
            .appendingPathComponent(fileName, isDirectory: false)
    }

    private func cachedDMGURLIfComplete(for release: UpdateReleaseInfo) -> URL? {
        guard let url = try? dmgCacheURL(for: release),
              FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let fileSize = attrs[.size] as? Int64,
              fileSize > 0 else {
            return nil
        }
        if let expectedSize = release.assetSizeBytes, expectedSize > 0, fileSize != expectedSize {
            return nil
        }
        return url
    }

    private nonisolated static func resolveTargetInstallURL(currentBundleURL: URL) -> URL {
        if currentBundleURL.path.hasPrefix("/Volumes/") {
            return URL(fileURLWithPath: "/Applications/Mellow.app", isDirectory: true)
        }
        return currentBundleURL
    }

    private nonisolated static func stageVerifiedApp(
        fromDMG dmgURL: URL,
        expectedBundleID: String,
        expectedTeamID: String?
    ) throws -> URL {
        let mountResult = try runProcess(
            executable: "/usr/bin/hdiutil",
            arguments: ["attach", dmgURL.path, "-nobrowse", "-readonly", "-noverify", "-plist"]
        )
        guard mountResult.status == 0 else {
            let errText = String(data: mountResult.stderr, encoding: .utf8) ?? "hdiutil attach failed"
            throw AppUpdaterError.mountFailed(errText.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        let mountPoint = try parseMountPoint(from: mountResult.stdout)
        let mountURL = URL(fileURLWithPath: mountPoint, isDirectory: true)
        defer {
            _ = try? runProcess(executable: "/usr/bin/hdiutil", arguments: ["detach", mountURL.path, "-quiet"])
        }

        let sourceAppURL = mountURL.appendingPathComponent("Mellow.app", isDirectory: true)
        guard FileManager.default.fileExists(atPath: sourceAppURL.path) else {
            throw AppUpdaterError.appBundleNotFoundInDMG
        }

        guard let bundle = Bundle(url: sourceAppURL),
              let bundleID = bundle.bundleIdentifier,
              bundleID == expectedBundleID else {
            let actual = Bundle(url: sourceAppURL)?.bundleIdentifier
            throw AppUpdaterError.bundleIdentifierMismatch(expected: expectedBundleID, actual: actual)
        }

        let verifyResult = try runProcess(
            executable: "/usr/bin/codesign",
            arguments: ["--verify", "--deep", "--strict", sourceAppURL.path]
        )
        guard verifyResult.status == 0 else {
            let detail = String(data: verifyResult.stderr, encoding: .utf8) ?? "Invalid signature"
            throw AppUpdaterError.codeSignatureInvalid(detail.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        if let expectedTeamID, !expectedTeamID.isEmpty {
            let candidateTeamID = try readCodeSigningTeamIdentifierSync(at: sourceAppURL)
            if candidateTeamID != expectedTeamID {
                throw AppUpdaterError.codeSignatureInvalid(
                    "Team ID mismatch (expected \(expectedTeamID), got \(candidateTeamID ?? "none"))."
                )
            }
        }

        let appSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let stagedRoot = appSupport
            .appendingPathComponent("Mellow", isDirectory: true)
            .appendingPathComponent("Updates", isDirectory: true)
            .appendingPathComponent("Staged", isDirectory: true)
        if FileManager.default.fileExists(atPath: stagedRoot.path) {
            try FileManager.default.removeItem(at: stagedRoot)
        }
        try FileManager.default.createDirectory(at: stagedRoot, withIntermediateDirectories: true)

        let stagedAppURL = stagedRoot.appendingPathComponent("Mellow.app", isDirectory: true)
        let dittoResult = try runProcess(
            executable: "/usr/bin/ditto",
            arguments: [sourceAppURL.path, stagedAppURL.path]
        )
        guard dittoResult.status == 0 else {
            let err = String(data: dittoResult.stderr, encoding: .utf8) ?? "ditto failed"
            throw AppUpdaterError.installationFailed(err.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        _ = try? runProcess(
            executable: "/usr/bin/xattr",
            arguments: ["-dr", "com.apple.quarantine", stagedAppURL.path]
        )

        return stagedAppURL
    }

    private nonisolated static func parseMountPoint(from plistData: Data) throws -> String {
        let plist = try PropertyListSerialization.propertyList(from: plistData, format: nil)
        guard let dict = plist as? [String: Any],
              let entities = dict["system-entities"] as? [[String: Any]] else {
            throw AppUpdaterError.mountFailed("Missing mount metadata.")
        }
        for entity in entities {
            if let mountPoint = entity["mount-point"] as? String, !mountPoint.isEmpty {
                return mountPoint
            }
        }
        throw AppUpdaterError.mountFailed("No mounted volume path found.")
    }

    private static func readCodeSigningTeamIdentifier(at bundleURL: URL) async throws -> String? {
        try await Task.detached(priority: .utility) {
            try readCodeSigningTeamIdentifierSync(at: bundleURL)
        }.value
    }

    private nonisolated static func readCodeSigningTeamIdentifierSync(at bundleURL: URL) throws -> String? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundleURL as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode else {
            return nil
        }
        var infoCF: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &infoCF) == errSecSuccess,
              let info = infoCF as? [String: Any] else {
            return nil
        }
        return info[kSecCodeInfoTeamIdentifier as String] as? String
    }

    private nonisolated static func scheduleReplaceAndRelaunch(
        stagedAppURL: URL,
        targetAppURL: URL,
        currentPID: Int32
    ) throws {
        let targetParent = targetAppURL.deletingLastPathComponent()
        let needsAdmin = !FileManager.default.isWritableFile(atPath: targetParent.path)

        let scriptDir = stagedAppURL.deletingLastPathComponent()
        let scriptURL = scriptDir.appendingPathComponent("apply_update.sh")
        let backupURL = scriptDir.appendingPathComponent("Mellow.backup.app")

        let stagedPath = shellQuoted(stagedAppURL.path)
        let targetPath = shellQuoted(targetAppURL.path)
        let targetDirPath = shellQuoted(targetParent.path)
        let backupPath = shellQuoted(backupURL.path)

        if needsAdmin {
            let swapCommand = """
            mkdir -p \(targetDirPath) && \
            rm -rf \(targetPath) && \
            ditto \(stagedPath) \(targetPath) && \
            xattr -dr com.apple.quarantine \(targetPath) || true
            """
            let escapedForAppleScript = swapCommand
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            let appleScriptSource = "do shell script \"\(escapedForAppleScript)\" with administrator privileges"

            var errorDict: NSDictionary?
            let script = NSAppleScript(source: appleScriptSource)
            guard script?.executeAndReturnError(&errorDict) != nil else {
                let message = (errorDict?[NSAppleScript.errorMessage] as? String) ?? "Administrator authorization was cancelled."
                throw AppUpdaterError.installationFailed(message)
            }

            let relaunchScript = """
            #!/bin/sh
            PID=\(currentPID)
            ATTEMPTS=0
            while kill -0 "$PID" 2>/dev/null && [ "$ATTEMPTS" -lt 40 ]; do
              sleep 0.25
              ATTEMPTS=$((ATTEMPTS + 1))
            done
            /usr/bin/open -n \(targetPath)
            """
            try relaunchScript.write(to: scriptURL, atomically: true, encoding: .utf8)
        } else {
            let scriptBody = """
            #!/bin/sh
            set -e
            PID=\(currentPID)
            ATTEMPTS=0
            while kill -0 "$PID" 2>/dev/null && [ "$ATTEMPTS" -lt 40 ]; do
              sleep 0.25
              ATTEMPTS=$((ATTEMPTS + 1))
            done
            rm -rf \(backupPath)
            mkdir -p \(targetDirPath)
            if [ -e \(targetPath) ]; then
              mv \(targetPath) \(backupPath)
            fi
            if mv \(stagedPath) \(targetPath); then
              rm -rf \(backupPath)
            else
              if [ -e \(backupPath) ]; then
                mv \(backupPath) \(targetPath)
              fi
              exit 1
            fi
            /usr/bin/xattr -dr com.apple.quarantine \(targetPath) >/dev/null 2>&1 || true
            /usr/bin/open -n \(targetPath)
            """
            try scriptBody.write(to: scriptURL, atomically: true, encoding: .utf8)
        }

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/bin/sh")
        launcher.arguments = ["-c", "/usr/bin/nohup /bin/sh \(shellQuoted(scriptURL.path)) >/dev/null 2>&1 &"]
        launcher.standardInput = FileHandle.nullDevice
        launcher.standardOutput = FileHandle.nullDevice
        launcher.standardError = FileHandle.nullDevice
        try launcher.run()
        launcher.waitUntilExit()
    }

    private nonisolated static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private nonisolated static func runProcess(
        executable: String,
        arguments: [String]
    ) throws -> (status: Int32, stdout: Data, stderr: Data) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = FileHandle.nullDevice

        try process.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        return (process.terminationStatus, outData, errData)
    }
}

private nonisolated enum DMGDownloader {
    static func download(
        from url: URL,
        expectedTotalBytes: Int64,
        userAgent: String,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void
    ) async throws -> URL {
        let stateBox = CancellationBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let delegate = DownloadSessionDelegate(
                    expectedTotalBytes: expectedTotalBytes,
                    onProgress: onProgress,
                    continuation: continuation
                )
                let config = URLSessionConfiguration.ephemeral
                config.timeoutIntervalForRequest = 30
                config.timeoutIntervalForResource = 600
                let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)

                var request = URLRequest(url: url)
                request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
                let task = session.downloadTask(with: request)
                delegate.attach(session: session, task: task)
                stateBox.set(task: task, delegate: delegate)
                task.resume()
            }
        } onCancel: {
            stateBox.cancel()
        }
    }

    private final class CancellationBox: @unchecked Sendable {
        private let lock = NSLock()
        private var task: URLSessionDownloadTask?
        private weak var delegate: DownloadSessionDelegate?
        private var cancelled = false

        func set(task: URLSessionDownloadTask, delegate: DownloadSessionDelegate) {
            lock.lock()
            let alreadyCancelled = cancelled
            self.task = task
            self.delegate = delegate
            lock.unlock()

            if alreadyCancelled {
                task.cancel()
            }
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let activeTask = task
            let activeDelegate = delegate
            lock.unlock()

            activeTask?.cancel()
            activeDelegate?.cancelWithCancellationError()
        }
    }

    private final class DownloadSessionDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private let expectedTotalBytes: Int64
        private let onProgress: @Sendable (Double, Int64, Int64) -> Void
        private var continuation: CheckedContinuation<URL, any Error>?
        private var session: URLSession?
        private var task: URLSessionDownloadTask?
        private var movedTempURL: URL?

        init(
            expectedTotalBytes: Int64,
            onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
            continuation: CheckedContinuation<URL, any Error>
        ) {
            self.expectedTotalBytes = expectedTotalBytes
            self.onProgress = onProgress
            self.continuation = continuation
        }

        func attach(session: URLSession, task: URLSessionDownloadTask) {
            lock.lock()
            self.session = session
            self.task = task
            lock.unlock()
        }

        func cancelWithCancellationError() {
            finish(with: .failure(CancellationError()))
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didWriteData bytesWritten: Int64,
            totalBytesWritten: Int64,
            totalBytesExpectedToWrite: Int64
        ) {
            let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : expectedTotalBytes
            let progress: Double
            if total > 0 {
                progress = min(max(Double(totalBytesWritten) / Double(total), 0), 1)
            } else {
                progress = 0
            }
            onProgress(progress, totalBytesWritten, total)
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didFinishDownloadingTo location: URL
        ) {
            let stableTemp = FileManager.default.temporaryDirectory
                .appendingPathComponent("mellow-update-\(UUID().uuidString).dmg")
            do {
                if FileManager.default.fileExists(atPath: stableTemp.path) {
                    try FileManager.default.removeItem(at: stableTemp)
                }
                try FileManager.default.moveItem(at: location, to: stableTemp)
                lock.lock()
                self.movedTempURL = stableTemp
                lock.unlock()
            } catch {
                finish(with: .failure(error))
            }
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            didCompleteWithError error: (any Error)?
        ) {
            if let error {
                finish(with: .failure(AppUpdaterError.downloadFailed(error.localizedDescription)))
                return
            }

            if let http = task.response as? HTTPURLResponse,
               !(200...299).contains(http.statusCode) {
                finish(with: .failure(AppUpdaterError.httpError(http.statusCode)))
                return
            }

            lock.lock()
            let fileURL = movedTempURL
            lock.unlock()

            if let fileURL {
                finish(with: .success(fileURL))
            } else {
                finish(with: .failure(AppUpdaterError.downloadFailed("Missing downloaded file.")))
            }
        }

        private func finish(with result: Result<URL, any Error>) {
            lock.lock()
            let cont = continuation
            continuation = nil
            let activeSession = session
            session = nil
            task = nil
            lock.unlock()

            activeSession?.finishTasksAndInvalidate()
            cont?.resume(with: result)
        }
    }
}
