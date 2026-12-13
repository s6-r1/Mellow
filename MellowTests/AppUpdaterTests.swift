import Foundation
import Testing
@testable import Mellow

struct AppUpdaterTests {
    @Test("Parses semantic versions and orders numerically")
    func parsesAndOrdersVersions() {
        let v100 = SemanticVersion(parsing: "1.0")
        let v101 = SemanticVersion(parsing: "v1.0.1")
        let v102 = SemanticVersion(parsing: "1.0.2")
        let v1010 = SemanticVersion(parsing: "V1.0.10")
        let v102Beta = SemanticVersion(parsing: "1.0.2-beta.1")

        #expect(v100 != nil)
        #expect(v101 != nil)
        #expect(v102 != nil)
        #expect(v1010 != nil)
        #expect(v102Beta != nil)

        #expect(v100! < v101!)
        #expect(v101! < v102!)
        #expect(v102! < v1010!)
        #expect(v102Beta! < v102!)
        #expect(SemanticVersion(parsing: "v1.0.0") == SemanticVersion(parsing: "1.0"))
        #expect(SemanticVersion(parsing: "invalid") == nil)
    }

    @Test("Extracts newer GitHub release and selects macOS DMG asset")
    func parsesNewerGitHubRelease() throws {
        let json = """
        {
          "tag_name": "v1.0.2",
          "name": "Mellow v1.0.2",
          "body": "- Added GitHub Releases updater",
          "html_url": "https://github.com/s6-r1/Mellow/releases/tag/v1.0.2",
          "published_at": "2026-12-14T00:00:00Z",
          "draft": false,
          "prerelease": false,
          "assets": [
            {
              "name": "checksums.txt",
              "browser_download_url": "https://github.com/s6-r1/Mellow/releases/download/v1.0.2/checksums.txt",
              "size": 128,
              "content_type": "text/plain"
            },
            {
              "name": "Mellow-1.0.2.dmg",
              "browser_download_url": "https://github.com/s6-r1/Mellow/releases/download/v1.0.2/Mellow-1.0.2.dmg",
              "size": 3260067,
              "content_type": "application/x-apple-diskimage"
            }
          ]
        }
        """

        let update = try GitHubReleaseParser.parseLatestUpdate(
            from: Data(json.utf8),
            currentVersionString: "1.0.1"
        )

        #expect(update != nil)
        #expect(update?.displayVersion == "1.0.2")
        #expect(update?.assetName == "Mellow-1.0.2.dmg")
        #expect(update?.dmgURL?.lastPathComponent == "Mellow-1.0.2.dmg")
        #expect(update?.assetSizeBytes == 3260067)
    }

    @Test("Returns nil when installed version is already up to date or release is draft")
    func ignoresCurrentOrDraftReleases() throws {
        let sameVersionJSON = """
        {
          "tag_name": "v1.0.1",
          "name": "Mellow v1.0.1",
          "body": "",
          "html_url": "https://github.com/s6-r1/Mellow/releases/tag/v1.0.1",
          "published_at": "2026-12-13T21:41:00Z",
          "draft": false,
          "prerelease": false,
          "assets": []
        }
        """
        #expect(try GitHubReleaseParser.parseLatestUpdate(from: Data(sameVersionJSON.utf8), currentVersionString: "1.0.1") == nil)

        let draftJSON = """
        {
          "tag_name": "v1.0.5",
          "name": "Mellow v1.0.5",
          "body": "",
          "html_url": "https://github.com/s6-r1/Mellow/releases/tag/v1.0.5",
          "published_at": "2026-12-14T00:00:00Z",
          "draft": true,
          "prerelease": false,
          "assets": []
        }
        """
        #expect(try GitHubReleaseParser.parseLatestUpdate(from: Data(draftJSON.utf8), currentVersionString: "1.0.1") == nil)
    }
}
