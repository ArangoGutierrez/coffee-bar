// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing

/// `scripts/check-published-release.sh`, which stands between a change of the site and its
/// deploy. Every installed copy reads `latest.json` from the site, so a version named there
/// before its image can be downloaded sends all of them to a page that does not exist.
struct PublishedReleaseTests {

    /// SHA-256 of the five bytes `image`, from `printf image | shasum -a 256`.
    private static let digest = "6105d6cc76af400325e94d588ce511be5bfdbb73b437dc51eca43917d7a43e3d"
    private static let older = String(repeating: "a", count: 64)

    /// A checkout that announces 9.9.9, and a place that publishes `images`, name to content.
    private func check(latest: String = #"{"version": "9.9.9"}"#, stated: String? = digest,
                       install: String = "", size: String = "5 bytes",
                       images: [String: String] = [:], curl: String? = nil, marks: String = "`") throws -> (run: ScriptRun, base: String) {
        try withTemporaryFolder { folder in
            let site = folder.appending(path: "site")
            try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
            try Data(latest.utf8).write(to: site.appending(path: "latest.json"))
            try Data(install.utf8).write(to: site.appending(path: "install.html"))
            let row = stated.map { "| SHA-256 | \(marks)\($0)\(marks) |\n" } ?? ""
            try Data("""
                # Changelog

                ## [9.9.9] \u{2013} 2026-12-25

                | Fact | Value |
                |---|---|
                | File | `coffee-bar-9.9.9.dmg` |
                | Size | \(size) |
                \(row)
                ## [9.9.8] \u{2013} 2026-12-24

                | File | `coffee-bar-9.9.8.dmg` |
                | SHA-256 | `\(Self.older)` |

                """.utf8).write(to: folder.appending(path: "CHANGELOG.md"))
            for (name, content) in images {
                let image = folder.appending(path: "published/\(name)")
                try FileManager.default.createDirectory(at: image.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                try Data(content.utf8).write(to: image)
            }
            let base = "file://\(folder.path)/published"
            let temporary = folder.appending(path: "tmp")
            try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
            var tools: URL?
            if let curl {
                let made = folder.appending(path: "tools")
                try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
                try Data("#!/bin/bash\n\(curl)\n".utf8).write(to: made.appending(path: "curl"))
                try FileManager.default.setAttributes([.posixPermissions: 0o755],
                                                      ofItemAtPath: made.appending(path: "curl").path)
                tools = made
            }
            let run = try runScript("check-published-release.sh", [folder.path, base], temporary: temporary, tools: tools)
            #expect(try FileManager.default.contentsOfDirectory(atPath: temporary.path) == [], "the image was left behind")
            return (run, base)
        }
    }

    @Test func thePublishedImageLetsTheSiteDeploy() throws {
        let run = try check(images: ["v9.9.9/coffee-bar-9.9.9.dmg": "image"]).run
        #expect(run.output == "published: coffee-bar-9.9.9.dmg matches CHANGELOG.md\n")
        #expect(run.status == 0)
    }

    @Test func aVersionWithoutAPublishedImageIsNotAnnounced() throws {
        let (run, base) = try check(images: ["v9.9.8/coffee-bar-9.9.8.dmg": "image"])
        #expect(run.output == "error: coffee-bar-9.9.9.dmg is not published at \(base)/v9.9.9/coffee-bar-9.9.9.dmg\n")
        #expect(run.status == 1)
    }

    /// An empty answer is an answer without the image, not an image with another digest.
    @Test func anEmptyAnswerIsNotAnImage() throws {
        let (run, base) = try check(images: ["v9.9.9/coffee-bar-9.9.9.dmg": ""])
        #expect(run.output == "error: coffee-bar-9.9.9.dmg is not published at \(base)/v9.9.9/coffee-bar-9.9.9.dmg\n")
        #expect(run.status == 1)
    }

    /// What GitHub answers for a draft and for a release that is not there.
    @Test func aPageThatDoesNotExistIsNotPublished() throws {
        let (run, base) = try check(curl: "echo 'curl: (22) The requested URL returned error: 404' >&2; printf 404; exit 22")
        #expect(run.output == "error: coffee-bar-9.9.9.dmg is not published at \(base)/v9.9.9/coffee-bar-9.9.9.dmg\n")
        #expect(run.status == 1)
    }

    /// Whoever reads "not published" looks at the release, and nothing is wrong there.
    @Test(arguments: [("503", 22, "curl: (22) The requested URL returned error: 503"),
                      ("000", 6, "curl: (6) Could not resolve host: github.com"),
                      ("200", 28, "curl: (28) Operation timed out")])
    func aDownloadThatFailsSaysWhy(answer: String, status: Int, reason: String) throws {
        // As the real one does, which says nothing under --silent alone.
        let (run, base) = try check(curl: """
            case " $* " in *" --show-error "*) echo '\(reason)' >&2 ;; esac
            printf \(answer); exit \(status)
            """)
        #expect(run.output == "error: could not download \(base)/v9.9.9/coffee-bar-9.9.9.dmg: \(reason)\n")
        #expect(run.status == 1)
    }

    @Test func anImageThatIsNotTheStatedOneIsNotAnnounced() throws {
        let run = try check(stated: String(repeating: "b", count: 64),
                            images: ["v9.9.9/coffee-bar-9.9.9.dmg": "image"]).run
        #expect(run.output == """
            error: the published coffee-bar-9.9.9.dmg has SHA-256 \(Self.digest), \
            CHANGELOG.md states \(String(repeating: "b", count: 64))

            """)
        #expect(run.status == 1)
    }

    /// Whoever fills in the digest may leave out the marks around it.
    @Test func theDigestIsReadWithoutTheMarksAroundIt() throws {
        let images = ["v9.9.9/coffee-bar-9.9.9.dmg": "image"]
        #expect(try check(images: images, marks: "").run.output == "published: coffee-bar-9.9.9.dmg matches CHANGELOG.md\n")
        let longer = try check(stated: Self.digest + "0", images: images, marks: "").run
        #expect(longer.output == "error: CHANGELOG.md states no SHA-256 for 9.9.9\n")
    }

    /// The entry below has a digest, and it belongs to another image.
    @Test func aVersionWithoutAStatedDigestIsNotAnnounced() throws {
        let run = try check(stated: nil, images: ["v9.9.9/coffee-bar-9.9.9.dmg": "image"]).run
        #expect(run.output == "error: CHANGELOG.md states no SHA-256 for 9.9.9\n")
        #expect(run.status == 1)
    }

    /// The pages are written before the image exists. What only the image can tell has this
    /// word in its place until then.
    @Test func aFactThatIsNotFilledInIsNotAnnounced() throws {
        let images = ["v9.9.9/coffee-bar-9.9.9.dmg": "image"]
        let page = try check(install: "<p>SET-AT-RELEASE KB</p>", images: images).run
        #expect(page.output == "error: SET-AT-RELEASE is still in: site/install.html\n")
        #expect(page.status == 1)
        let both = try check(install: "SET-AT-RELEASE", size: "SET-AT-RELEASE", images: images).run
        #expect(both.output == "error: SET-AT-RELEASE is still in: CHANGELOG.md site/install.html\n")
        #expect(both.status == 1)
    }

    @Test(arguments: [#"{"version": "../9"}"#, #"{"version": ""}"#, "{}", ""])
    func whatIsNotAVersionIsRefused(latest: String) throws {
        let run = try check(latest: latest, images: [:]).run
        #expect(run.output == "error: site/latest.json states no version\n")
        #expect(run.status == 1)
    }

    /// Read as text, because the workflow runs only at GitHub.
    @Test func theSiteWorkflowAsksBeforeItDeploys() throws {
        let workflow = try String(contentsOf: repoRoot().appending(path: ".github/workflows/pages.yml"),
                                  encoding: .utf8)
        let lines = workflow.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let asks = try #require(lines.firstIndex(of: "run: scripts/check-published-release.sh"),
                                "pages.yml does not run the check")
        let deploys = try #require(lines.firstIndex { $0.contains("uses: actions/configure-pages@") })
        #expect(asks < deploys)
        #expect(lines.contains { $0.hasPrefix("- id: deployment") })
        #expect(!workflow.contains("continue-on-error"))
        #expect(!workflow.contains("always()"))
    }
}
