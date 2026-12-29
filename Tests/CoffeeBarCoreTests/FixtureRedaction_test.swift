// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Testing
import Foundation
@testable import CoffeeBarCore

// This repository is public. `Tests/Fixtures/claude-hooks/` holds payloads
// captured from a live Claude Code session, so every value in them is a
// candidate leak until somebody scrubs it.
//
// `scripts/redact-hook-fixtures.py` scrubs by KEY: identifiers get stable fakes
// and the keys it lists in CONTENT_KEYS get the literal "REDACTED". That pass
// handled paths and identifiers. It missed free prose, because `reason` is not
// in CONTENT_KEYS — and 599 characters of real session text reached `origin/main`
// inside `permission-denied.json`.
//
// The guards below are the second line of defence. They scan the corpus for the
// content markers that leak carried, so the same class of miss fails here rather
// than shipping.
//
// Why markers and not length: `transcript_path` is 121 characters in all six
// fixtures and is a legitimate synthetic path. A pure length rule flags every
// fixture and gets switched off.

private var fixtureDirectory: URL {
    URL(fileURLWithPath: #filePath)     // …/Tests/CoffeeBarCoreTests/FixtureRedaction_test.swift
        .deletingLastPathComponent()    // …/Tests/CoffeeBarCoreTests
        .deletingLastPathComponent()    // …/Tests
        .appending(path: "Fixtures/claude-hooks")
}

private func fixtureNames() throws -> [String] {
    try FileManager.default
        .contentsOfDirectory(atPath: fixtureDirectory.path)
        .filter { $0.hasSuffix(".json") }
        .sorted()
}

private func fixtureText(_ name: String) throws -> String {
    try String(contentsOf: fixtureDirectory.appending(path: name), encoding: .utf8)
}

/// Substrings taken from the prose that leaked. Each one names live session
/// content, so none of them belongs in a public fixture.
private let forbiddenContentMarkers = [
    "capture.jsonl",
    "Sensitive-Source Provenance",
    "assistant message text",
    "tool inputs/responses",
]

/// The real username. `scripts/redact-hook-fixtures.py` refuses to emit a
/// fixture containing it; the two guards below refuse to let it sit in a
/// fixture, or anywhere else git tracks.
///
/// This is the only place in the tree that writes the name out. That is load
/// bearing, not incidental: `noTrackedFileCarriesLiveSessionProse` scans every
/// tracked file for this string and exempts exactly one path, its own.
private let forbiddenUsername = "eduardoa"

/// The marker that says `permission-denied.json` carries the synthetic reason
/// rather than a recaptured one. No real payload contains it.
private let syntheticReasonSentinel = "SYNTHETIC-FIXTURE-REASON-1f4a9c"

@Test func noFixtureCarriesLiveSessionProse() throws {
    // Named bug this catches: a re-capture, or a new event kind, whose free-prose
    // field is not in the redaction script's CONTENT_KEYS. That is exactly how
    // 599 characters of live session text reached a public repository once.
    let names = try fixtureNames()

    // The count guard comes first and is not decoration. A scan over an empty
    // or misresolved directory finds zero matches and reads as success.
    #expect(names.count >= 13,
            "scanned \(names.count) fixtures at \(fixtureDirectory.path); the corpus shrank and this scan is weaker than it looks")

    for name in names {
        let text = try fixtureText(name)
        for marker in forbiddenContentMarkers {
            #expect(!text.contains(marker),
                    "\(name) contains \(marker); that is live session content in a public repository")
        }
        #expect(!text.contains(forbiddenUsername),
                "\(name) contains the real username; re-run scripts/redact-hook-fixtures.py")
    }
}

@Test func theDenialReasonIsSynthetic() throws {
    // The one free-text value in the corpus that is not "REDACTED". It stands in
    // for prose that once leaked, and `PrivacyBoundary_test` uses it to prove
    // that a denial's text reaches nothing.
    let text = try fixtureText("permission-denied.json")
    #expect(text.contains(syntheticReasonSentinel),
            "permission-denied.json lost its synthetic marker; its reason may be recaptured prose")
}

/// `git ls-files` did not run, so the tracked-file scan has no corpus.
///
/// Reported as a THROW and not as an empty list: outside a git checkout — a
/// source tarball, for example — an empty list would fail the count assert with
/// a message blaming the repo root, which sends the reader to the wrong place.
///
/// Private even though `trackedTextFiles()` below is not: untyped `throws`
/// erases this to `any Error` at the call site, and no caller names the type.
private struct GitListingFailed: Error, CustomStringConvertible {
    let status: Int32
    var description: String {
        "git ls-files exited \(status); this is not a git checkout, so the tracked-file scan cannot run"
    }
}

/// Every file git TRACKS, as repo-relative paths.
///
/// `git ls-files` and not a directory walk: the leak this catches reached a
/// public repository by being COMMITTED, and an untracked scratch file with the
/// same markers is nobody's problem. Binary files are excluded by extension
/// rather than by sniffing, because the corpus is text.
///
/// Internal rather than private, so `ReleaseDmg_test.swift` — same target —
/// shares this one definition for its own tracked-file scan. The trade is the
/// one `repoRoot()` in `DocsClaims_test.swift` records: a second copy of the
/// corpus resolver is a second thing to get wrong, and two copies would not
/// have to drift far to disagree about which files count as scanned.
func trackedTextFiles() throws -> [String] {
    let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()    // …/Tests/CoffeeBarCoreTests
        .deletingLastPathComponent()    // …/Tests
        .deletingLastPathComponent()    // repo root

    let git = Process()
    git.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    git.arguments = ["git", "-C", repoRoot.path, "ls-files"]
    let out = Pipe()
    git.standardOutput = out
    git.standardError = FileHandle.nullDevice
    try git.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    git.waitUntilExit()

    guard git.terminationStatus == 0 else {
        throw GitListingFailed(status: git.terminationStatus)
    }

    // `.bin` is a captured metrics message. Its own check is
    // `noCapturedMessageCarriesAPersonOrASession`. `.car` is the compiled accent colour, and
    // `theCompiledAccentNamesNobody` is its own.
    let skip = [".png", ".jpg", ".jpeg", ".gif", ".icns", ".pdf", ".zip", ".bin", ".car"]
    return String(decoding: data, as: UTF8.self)
        .split(separator: "\n")
        .map(String.init)
        .filter { name in !skip.contains(where: { name.hasSuffix($0) }) }
        .sorted()
}

@Test func noCapturedMessageCarriesAPersonOrASession() throws {
    // The messages are protobuf and not text, so the scan of tracked files skips
    // them. Named bug this catches: a re-capture committed as it came. Each one
    // carries the address, the account and the machine of whoever made it.
    let folder = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Fixtures/otlp")
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        .filter { $0.hasSuffix(".bin") }
    #expect(names.count >= 2, "read \(names.count) messages at \(folder.path)")

    func found(_ pattern: String, in text: String) throws -> Set<String> {
        let matches = try NSRegularExpression(pattern: pattern)
            .matches(in: text, range: NSRange(text.startIndex..., in: text))
        return Set(matches.compactMap { Range($0.range, in: text).map { String(text[$0]) } })
    }
    for name in names {
        // One character for each byte, so nothing is unreadable.
        let text = try #require(String(data: Data(contentsOf: folder.appending(path: name)),
                                       encoding: .isoLatin1))
        // Bound first, for the reason the scan below gives.
        let carriesUsername = text.contains(forbiddenUsername)
        #expect(carriesUsername == false, "\(name) carries the real username")
        let others = try found("[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+\\.[A-Za-z.]+", in: text)
            .subtracting(["person@example.com"]).count
        #expect(others == 0, "\(name) carries \(others) address(es) that are not the example")
        let ids = try found("[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", in: text)
            .subtracting(["11111111-2222-3333-4444-555555555555"]).count
        #expect(ids == 0, "\(name) carries \(ids) identifier(s) that are not the example")
    }
}

@Test func noTrackedFileCarriesLiveSessionProse() throws {
    // Named bug this catches: the leaked prose being re-published somewhere the
    // fixtures-only scan cannot see. That is exactly what happened once — a
    // commit put the session path, a description of its contents, and a verbatim
    // user quote into a TRACKED plan document while the fixture guard stayed
    // green. That commit was rewritten out of this branch. It is deliberately
    // not cited: its SHA does not resolve in a clone, and the commit that
    // replaced it carries the redacted file, so naming that one would be false.
    let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let files = try trackedTextFiles()

    // The count guard is not decoration. A scan that resolved the wrong root
    // finds zero files and reads as success.
    #expect(files.count >= 50,
            "scanned \(files.count) tracked files at \(repoRoot.path); this scan is weaker than it looks")

    // This guard file NAMES the markers, so it must be exempt or it reports
    // itself. Derived from #filePath rather than written out, so moving or
    // renaming this file cannot leave a stale literal behind. Both sides come
    // from #filePath, so the prefix strip is exact.
    let selfPath = String(#filePath.dropFirst(repoRoot.path.count + 1))

    // A file the scan could not READ is a file the scan did not CHECK. Silently
    // skipping it would shrink the corpus without shrinking the count, so the
    // count assert above would not notice. Measured today: 0 files skip here.
    var unreadable: [String] = []

    for name in files where name != selfPath {
        let url = repoRoot.appending(path: name)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            unreadable.append(name)
            continue
        }
        for (index, marker) in forbiddenContentMarkers.enumerated() {
            // Bind the result to a Bool BEFORE the expectation, and interpolate
            // NEITHER the file text NOR the marker into the message.
            //
            // swift-testing captures and prints every subexpression inside
            // `#expect`, so the obvious `#expect(!text.contains(marker))` dumps
            // the ENTIRE offending file — and the marker itself — into the test
            // log, and from there into a public CI build log. A guard against
            // re-publishing live session content must not re-publish it while
            // reporting. Measured: that form printed all 979 lines of the
            // offending document, four times over.
            //
            // The index names the offender without quoting it. `forbiddenContentMarkers`
            // is right here in this file for anyone who needs to look it up.
            let carriesMarker = text.contains(marker)
            #expect(carriesMarker == false,
                    "\(name) carries forbidden content marker #\(index); that is live session content in a public repository")
        }

        // The username scan is deliberately the BARE name and not "/Users/<name>".
        // The leak this repository actually suffered arrived in the slugified
        // alphabet — `-Users-<name>-src-` inside a transcript filename — which a
        // "/Users/" form sails past. `scripts/redact-hook-fixtures.py` documents
        // that same pair of alphabets, and its own refusal check is the bare name
        // for the same reason.
        //
        // Bound to a Bool before the expectation, and neither the text nor the
        // name is interpolated into the message, exactly as above: a guard
        // against re-publishing an identifier must not re-publish it in a public
        // CI log while reporting.
        let carriesUsername = text.contains(forbiddenUsername)
        #expect(carriesUsername == false,
                "\(name) carries the real username; write $HOME or ~ instead of the absolute home path")
    }

    #expect(unreadable.isEmpty, """
        \(unreadable.count) tracked file(s) could not be read as UTF-8, so this \
        scan never checked them: \(unreadable.sorted())
        Add the extension to the skip list if the file is binary, or fix the \
        encoding. An unread file is an unguarded file.
        """)
}
