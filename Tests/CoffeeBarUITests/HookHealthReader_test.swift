// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Testing
import Foundation
import CoffeeBarCore
@testable import CoffeeBarUI

// Design §6: coffee-bar PRINTS the hook snippet and NEVER writes
// `~/.claude/settings.json`. It READS that file so a clobbered snippet becomes
// visible failure instead of silent failure.
//
// Two of the checks below exist only to hold the "never writes" half of that
// sentence, from two directions: one runs the reader and proves the bytes on
// disk did not move, the other reads the sources and proves no write call is
// written anywhere near the path.

private var packageRoot: URL {
    URL(fileURLWithPath: #filePath)     // …/Tests/CoffeeBarUITests/HookHealthReader_test.swift
        .deletingLastPathComponent()    // …/Tests/CoffeeBarUITests
        .deletingLastPathComponent()    // …/Tests
        .deletingLastPathComponent()    // the package root
}

private var fixtures: URL {
    packageRoot.appending(path: "Tests/Fixtures/claude-settings")
}

/// A scratch copy of a fixture, so a check that writes would be caught here
/// rather than by corrupting a committed file.
private func scratchCopy(of fixture: String) throws -> URL {
    let scratch = URL(fileURLWithPath: NSTemporaryDirectory())
        .appending(path: "coffee-bar-health-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    let destination = scratch.appending(path: fixture)
    try Data(contentsOf: fixtures.appending(path: fixture)).write(to: destination)
    return destination
}

// MARK: - The four states, read from a real file

@Test func theReaderReportsWiredForARealFileOnDisk() {
    let reader = HookHealthReader(settingsURL: fixtures.appending(path: "wired.json"))
    #expect(reader.status() == .wired)
}

@Test func theReaderNamesTheMissingEventForARealFileOnDisk() {
    let reader = HookHealthReader(settingsURL: fixtures.appending(path: "missing-stop.json"))
    #expect(reader.status() == .missing(["Stop"]))
}

@Test func theReaderDoesNotCrashOnAMalformedFile() {
    let reader = HookHealthReader(settingsURL: fixtures.appending(path: "malformed.json"))
    #expect(reader.status() == .unreadable)
}

@Test func theReaderDoesNotCrashOnAnAbsentFile() {
    // A user who has never run Claude Code has no settings.json at all.
    let reader = HookHealthReader(
        settingsURL: fixtures.appending(path: "definitely-not-here.json"))
    #expect(reader.status() == .unreadable)
}

@Test func theReaderDoesNotCrashOnADirectory() {
    // `Data(contentsOf:)` on a directory throws rather than returning empty.
    let reader = HookHealthReader(settingsURL: fixtures)
    #expect(reader.status() == .unreadable)
}

@Test func theDefaultSettingsURLIsTheUsersClaudeSettings() {
    // Design §6 fixes the location. coffee-bar READS it and never writes it.
    //
    // The expected path is built from `NSHomeDirectory()`, which is a different
    // API from the `FileManager.homeDirectoryForCurrentUser` the reader uses.
    // Asserting a suffix alone would let a reader that resolved the wrong home
    // directory pass.
    #expect(HookHealthReader().settingsURL.path
            == NSHomeDirectory() + "/.claude/settings.json")
}

// MARK: - One file per tool

@Test func theDefaultHookFilesAreTheThreeToolsOwnFiles() {
    // Named bug this catches: a second tool's advisory measured against Claude
    // Code's file. `defaultSettingsURL` was the only location this type knew, so
    // a Codex user's verdict came from a file their tool never reads.
    //
    // Every path is a literal built from `NSHomeDirectory()`, a different API
    // from the `FileManager.homeDirectoryForCurrentUser` the reader uses, so a
    // reader that resolved the wrong home directory cannot pass.
    let files = HookHealthReader().hookFiles
    #expect(files.count == 3, "the reader covers \(files.count) tool(s): \(files.keys)")

    #expect(files[.claudeCode]?.path == NSHomeDirectory() + "/.claude/settings.json")
    #expect(files[.codex]?.path == NSHomeDirectory() + "/.codex/hooks.json")
    #expect(files[.cursor]?.path == NSHomeDirectory() + "/.cursor/hooks.json")
}

@Test func aReaderBuiltForClaudeCodeAloneReadsNoOtherToolsFile() throws {
    // Named bug this catches, and it would have been INVISIBLE in CI: a
    // `HookHealthReader(settingsURL:)` that quietly kept the real default paths
    // for the other two. Every check that injects a fixture would then read the
    // developer's own `~/.codex/hooks.json`, pass on a machine with no Codex
    // installed, and fail on one that has it.
    let reader = HookHealthReader(settingsURL: fixtures.appending(path: "wired.json"))

    #expect(reader.hookFiles.count == 1,
            "the single-file reader covers \(reader.hookFiles.keys)")
    #expect(reader.status(for: .codex) == nil, "it reached a Codex file")
    #expect(reader.status(for: .cursor) == nil, "it reached a Cursor file")
    #expect(reader.status(for: .claudeCode) == .wired)
}

@Test func aToolWithNoFileOnDiskGetsNoVerdictAtAll() throws {
    // Design decision this pins: an ABSENT hook file means the user does not run
    // that tool, so coffee-bar says nothing about it.
    //
    // Named bug this catches: a Claude-Code-only user being told to wire Cursor.
    // `.unreadable` is the wrong answer here — it is what the panel says when it
    // COULD NOT PARSE a file that exists, and it sends the user to a file that
    // is not theirs to fix.
    //
    // The gate is FILE EXISTENCE and never "has this tool ever posted an event".
    // That second rule is circular: a tool with no hooks wired never posts, so
    // it would never be advised, and the advisory exists for exactly that user.
    let scratch = URL(fileURLWithPath: NSTemporaryDirectory())
        .appending(path: "coffee-bar-health-\(UUID().uuidString)")
    let files = FileManager.default
    try files.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: scratch) }

    let present = scratch.appending(path: "cursor-hooks.json")
    try Data(contentsOf: packageRoot.appending(path: "Tests/Fixtures/cursor-settings/wired-with-turn-signals.json"))
        .write(to: present)
    let absent = scratch.appending(path: "definitely-not-here.json")
    #expect(files.fileExists(atPath: absent.path) == false)

    let reader = HookHealthReader(hookFiles: [.codex: absent, .cursor: present])

    #expect(reader.status(for: .codex) == nil,
            "an absent file produced a verdict; the user is told to fix a file they do not have")
    #expect(reader.status(for: .cursor) == .wired,
            "the file that IS on disk was not read; this check would pass on nothing")
}

@Test func statusReadsThisReadersOwnFileAndNeverTheRealHomeOne() throws {
    // Named bug this catches, and it was LATENT rather than theoretical:
    // `status()` read `settingsURL`, which falls back to the design §6 default
    // when this reader covers no Claude Code file. A reader built for Codex
    // alone therefore opened the DEVELOPER'S REAL `~/.claude/settings.json` —
    // the machine-dependent read that the `hookFiles` comment says this design
    // exists to prevent. Probed on a machine with a wired home file, a
    // Codex-only reader returned `.wired` while `statuses()` returned `[:]`.
    //
    // No production path called it, so nothing shipped wrong. It was a trap
    // laid for the next caller, and closing it costs nothing.
    //
    // `.unreadable` is the honest answer: this reader has no Claude Code file,
    // so it cannot confirm the entries are installed. That is what `.unreadable`
    // means everywhere else in this type.
    let root = packageRoot.appending(path: "Tests/Fixtures")
    let codexOnly = HookHealthReader(
        hookFiles: [.codex: root.appending(path: "codex-settings/wired.json")])

    #expect(codexOnly.status() == .unreadable,
            "status() reached a file this reader does not cover")

    // The discriminating pair. A reader that DOES cover Claude Code still reads
    // its own file, so the check above cannot pass by making `status()` inert.
    let claudeCode = HookHealthReader(
        settingsURL: root.appending(path: "claude-settings/wired.json"))
    #expect(claudeCode.status() == .wired,
            "status() stopped reading the file this reader was given")

    // LIMIT, stated rather than hidden: the first expectation discriminates
    // only where `~/.claude/settings.json` exists and is not itself
    // `.unreadable`. On a machine with no such file the old fallback also
    // returned `.unreadable`, so this would pass vacuously there. It is
    // strongest exactly where the hazard is real, and the mutation record for
    // this branch proves it red against the old fallback.
    // `statuses()` was always right here — it reads the map and never the
    // fallback — so it reports Codex and says nothing about Claude Code. That
    // is the contrast that made the old `status()` behaviour visible as a bug
    // rather than a choice: the two methods disagreed about which files this
    // reader covers.
    #expect(codexOnly.statuses() == [.codex: .wired],
            "statuses() reported \(codexOnly.statuses())")
    #expect(codexOnly.statuses()[.claudeCode] == nil,
            "statuses() reached a Claude Code file this reader does not cover")
}

@Test func theToolTheUserRunsIsExemptFromTheExistenceGateAndNoToolIsExemptByName() throws {
    // **Issue #51.** This check replaces `claudeCodeAloneIsExemptFromTheExistenceGate`,
    // whose subject — a hard-coded `tool == .claudeCode` branch in
    // `status(for:)` — this task deletes. It asserts the same PROPERTY the old
    // one did, from the signal that now supplies it: the user says which tools
    // they run, so an absent file for a tool they DO run still reaches a
    // verdict, and an absent file for a tool they do not run still reaches
    // none.
    //
    // Named bug the old check caught, and it shipped: the gate applied to every
    // tool, so a user who had never created `~/.claude/settings.json` got no
    // advisory at all. README says coffee-bar does nothing until those hooks
    // exist, so that user needs the advice most.
    //
    // Named bug THIS check adds: the exemption surviving as a special case on
    // `.claudeCode`. `advising: []` is the discriminator — with the old branch
    // still in place, Claude Code reaches `.unreadable` there and the first
    // expectation goes red.
    let scratch = URL(fileURLWithPath: NSTemporaryDirectory())
        .appending(path: "coffee-bar-health-\(UUID().uuidString)")
    let files = FileManager.default
    try files.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: scratch) }

    let absent = scratch.appending(path: "definitely-not-here.json")
    #expect(files.fileExists(atPath: absent.path) == false)
    #expect(try files.contentsOfDirectory(atPath: scratch.path) == [],
            "the scratch directory is not empty; this check would read a real file")

    let reader = HookHealthReader(hookFiles: [.claudeCode: absent,
                                              .codex: absent,
                                              .cursor: absent])

    // NOBODY named. No file, no verdict — for Claude Code exactly as for the
    // other two.
    #expect(reader.statuses(advising: []) == [:],
            "a tool nobody named reached a verdict with no file: \(reader.statuses(advising: []))")
    #expect(reader.status(for: .claudeCode) == nil,
            "Claude Code is still exempt by name; the exemption moved rather than went")

    // The tool the user RUNS, with no file: the first-run state, and the one
    // this reader must speak about. `.codex` rather than `.claudeCode`, so the
    // check cannot pass on the deleted branch.
    #expect(reader.statuses(advising: [.codex]) == [.codex: .unreadable],
            "statuses(advising: [.codex]) reported \(reader.statuses(advising: [.codex]))")
    #expect(reader.status(for: .cursor, advising: [.codex]) == nil,
            "naming one tool exempted another")

    // What an unset selection assumes, and the cohort the old exemption
    // protected: Claude Code, told about even with no file on disk.
    #expect(reader.statuses(advising: [.claudeCode]) == [.claudeCode: .unreadable],
            "statuses(advising: [.claudeCode]) reported \(reader.statuses(advising: [.claudeCode]))")
}

@Test func aToolWithAFileOnDiskIsReadWhetherOrNotItWasNamed() throws {
    // The other half of the gate, and the half that keeps issue #51 from
    // silencing an existing user: the file being there is still evidence, so a
    // reader told about nobody still reports what it can see.
    //
    // Named bug this catches: `selected.contains(tool)` replacing the existence
    // test rather than joining it. Every user who has never opened Preferences
    // would then hear nothing about the tool they actually run.
    let root = packageRoot.appending(path: "Tests/Fixtures")
    let reader = HookHealthReader(hookFiles: [
        .claudeCode: root.appending(path: "claude-settings/missing-stop.json"),
        .codex: root.appending(path: "codex-settings/wired.json"),
    ])

    #expect(reader.status(for: .claudeCode, advising: []) == .missing(["Stop"]))
    #expect(reader.status(for: .codex, advising: [.cursor]) == .wired,
            "a file on disk went unread because its tool was not named")
}

@Test func eachToolIsReadThroughItsOwnParserAndItsOwnFile() throws {
    // The whole point of the task, driven end to end from real files on disk.
    //
    // Named bug this catches: one parser for all three. Cursor nests one level
    // LESS than Claude Code, so the shared nested reader reports a fully wired
    // Cursor file as missing every entry — and the `.wired` expectation below
    // goes red the moment that happens.
    let root = packageRoot.appending(path: "Tests/Fixtures")
    let reader = HookHealthReader(hookFiles: [
        .claudeCode: root.appending(path: "claude-settings/missing-stop.json"),
        .codex: root.appending(path: "codex-settings/wired.json"),
        .cursor: root.appending(path: "cursor-settings/wired-with-turn-signals.json"),
    ])

    #expect(reader.status(for: .claudeCode) == .missing(["Stop"]))
    #expect(reader.status(for: .codex) == .wired)
    #expect(reader.status(for: .cursor) == .wired)

    #expect(reader.statuses().count == 3)
}

@Test func statusesReportsOnlyTheToolsWhoseFileIsOnDisk() throws {
    // `statuses()` is what the panel reads. Named bug this catches: reporting a
    // tool the user does not run, which is the whole complaint this task fixes,
    // arriving through the collection rather than through one lookup.
    let root = packageRoot.appending(path: "Tests/Fixtures")
    let reader = HookHealthReader(hookFiles: [
        .claudeCode: root.appending(path: "claude-settings/wired.json"),
        .codex: root.appending(path: "codex-settings/definitely-not-here.json"),
        .cursor: root.appending(path: "cursor-settings/no-hooks.json"),
    ])

    let statuses = reader.statuses()
    #expect(Set(statuses.keys) == [.claudeCode, .cursor],
            "statuses() reported \(statuses.keys.map(\.rawValue).sorted())")
    #expect(statuses[.claudeCode] == .wired)
    #expect(statuses[.cursor] == .missing(["afterFileEdit", "afterShellExecution",
                                           "beforeReadFile", "beforeShellExecution",
                                           "beforeSubmitPrompt", "sessionStart", "stop"]))
}

@Test func readingEveryToolsStatusLeavesEveryFileExactlyAsItWas() throws {
    // `readingTheStatusLeavesTheFileExactlyAsItWas` holds this line for Claude
    // Code. Named bug this catches: a per-tool reader that repairs, seeds or
    // touches one of the two files that check never opens. Design §6 forbids
    // writing any of them, and `~/.cursor/hooks.json` is shared territory in
    // exactly the way `~/.claude/settings.json` is.
    let files = FileManager.default
    let scratch = URL(fileURLWithPath: NSTemporaryDirectory())
        .appending(path: "coffee-bar-health-\(UUID().uuidString)")
    try files.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: scratch) }

    let root = packageRoot.appending(path: "Tests/Fixtures")
    var copies: [AgentTool: URL] = [:]
    for (tool, source) in [(AgentTool.claudeCode, "claude-settings/missing-stop.json"),
                           (AgentTool.codex, "codex-settings/missing-two.json"),
                           (AgentTool.cursor, "cursor-settings/captured.json")] {
        let destination = scratch.appending(path: "\(tool.rawValue).json")
        try Data(contentsOf: root.appending(path: source)).write(to: destination)
        copies[tool] = destination
    }

    let before = try copies.mapValues { try Data(contentsOf: $0) }
    let listingBefore = try files.contentsOfDirectory(atPath: scratch.path).sorted()
    // A scratch directory holding nothing would make every check below vacuous.
    #expect(listingBefore == ["claudeCode.json", "codex.json", "cursor.json"])

    let reader = HookHealthReader(hookFiles: copies)
    _ = reader.statuses()
    _ = reader.statuses()

    for (tool, url) in copies {
        #expect(try Data(contentsOf: url) == before[tool],
                "reading \(tool.rawValue) changed the bytes of its hook file")
    }
    #expect(try files.contentsOfDirectory(atPath: scratch.path).sorted() == listingBefore,
            "reading the statuses left something new beside the hook files")
}

// MARK: - It never writes

@Test func readingTheStatusLeavesTheFileExactlyAsItWas() throws {
    // Named bug this catches: any repair-on-read. A `status()` that rewrote a
    // half-installed settings.json — even byte-identically — is the
    // last-writer-wins clobber design §6 refuses, and the panel would report
    // healthy on a file it had just overwritten.
    let file = try scratchCopy(of: "missing-stop.json")
    let directory = file.deletingLastPathComponent()
    let files = FileManager.default

    let bytesBefore = try Data(contentsOf: file)
    let attributesBefore = try files.attributesOfItem(atPath: file.path)
    let modifiedBefore = try #require(attributesBefore[.modificationDate] as? Date)
    let listingBefore = try files.contentsOfDirectory(atPath: directory.path)

    // A scratch directory holding nothing would make every check below vacuous.
    #expect(listingBefore == ["missing-stop.json"])

    let reader = HookHealthReader(settingsURL: file)
    #expect(reader.status() == .missing(["Stop"]))
    #expect(reader.status() == .missing(["Stop"]))

    #expect(try Data(contentsOf: file) == bytesBefore, "status() changed the bytes")
    let modifiedAfter = try #require(
        try files.attributesOfItem(atPath: file.path)[.modificationDate] as? Date)
    #expect(modifiedAfter == modifiedBefore, "status() touched the modification date")
    #expect(try files.contentsOfDirectory(atPath: directory.path) == listingBefore,
            "status() left something new beside the settings file")

    try? files.removeItem(at: directory)
}

@Test func readingAnAbsentFileDoesNotCreateIt() throws {
    // Named bug this catches: a reader that opens the path for update, or that
    // seeds a default file for a user who has never run Claude Code. Either one
    // puts coffee-bar in the business of owning that file.
    let scratch = URL(fileURLWithPath: NSTemporaryDirectory())
        .appending(path: "coffee-bar-health-\(UUID().uuidString)")
    let files = FileManager.default
    try files.createDirectory(at: scratch, withIntermediateDirectories: true)
    let absent = scratch.appending(path: "settings.json")

    #expect(files.fileExists(atPath: absent.path) == false)

    #expect(HookHealthReader(settingsURL: absent).status() == .unreadable)

    #expect(files.fileExists(atPath: absent.path) == false,
            "status() created the settings file it was asked to read")
    #expect(try files.contentsOfDirectory(atPath: scratch.path) == [])

    try? files.removeItem(at: scratch)
}

/// Calls that put bytes on disk. Not a proof that no other route exists — the
/// behavioural checks above are the first line of defence, and this is the
/// second.
///
/// Internal rather than `private`, which in Swift is scoped to this file.
/// `PreferencesView_test.swift` holds the same no-write line over the window
/// that offers the Copy button, and it is the same line for the same reason:
/// design §6 says print, never write. ONE list in this target, not two — a
/// second copy drifts from this one, and the two guards then disagree about
/// what a write is while both read green.
let forbiddenWriteCalls = [
    // ONE TOKEN for the write itself, and the pair it replaces is why. This
    // list held `write(to:` and `.write(`, which between them match
    // `Data.write(to:)` and `handle.write(contentsOf:)` and MISS the POSIX
    // form completely: `write(fd, bytes, count)` carries neither a `to:` label
    // nor a leading dot. `creat()` plus a bare `write(fd, …)` is eleven
    // characters of Darwin and it walked straight through both entries.
    //
    // `write(` matches all three spellings, and it costs nothing measurable —
    // no file either this guard or
    // `thePreferencesWindowNeverWritesAnAgentToolsSettingsFile` reads contains
    // the substring anywhere, comments included. Every `write(` under
    // `Sources/` today is in `CoffeeBarPower`, `CoffeeBarClient`,
    // `CoffeeBarProbe` or `CoffeeBarGovernorHarness`, and none of those names
    // a way to reach an agent tool's settings file.
    "write(",
    "createFile",
    "createDirectory",
    "forWritingTo",
    "forUpdating",
    "removeItem",
    "moveItem",
    "copyItem",
    "replaceItem",
    // The DESCRIPTOR half of the same POSIX route. `fopen` was already here and
    // `creat()` was not, so the one call that opens a file for writing without
    // naming a flag this list knows was the gap `write(` alone would still let
    // a reader argue about. It matches neither `createFile` nor
    // `createDirectory` — those spell `creat` then `e`.
    "creat(",
    "O_WRONLY",
    "O_RDWR",
    "O_CREAT",
    "fopen",
    // SHELLING OUT IS A WRITE. Every entry above names a way to put bytes on
    // disk from inside this process, and a reviewer defeated the whole list by
    // stepping outside it: a Button running
    // `/bin/sh -c 'printf %s "$SNIP" > "$TARGET"'` with
    // `TARGET = HookHealthReader.defaultURL(for: tool).path` rewrote every
    // tool's real settings file, and the full suite stayed green.
    //
    // That is design §6 phase 2 — "print, never write" — shipping with every
    // check green, on the one invariant the agents section exists to
    // protect. `Process(` is the only way a Swift process starts a subprocess
    // without an explicit `import Darwin`, so it is where that route has to be
    // refused.
    //
    // It costs nothing on a correct tree: `Process(` appears in exactly one
    // file under Sources/, `CoffeeBarPower/CommandRunner.swift`, and that file
    // names neither `.claude/settings.json` nor `settingsURL`, so this loop
    // never reads it.
    "Process(",
    // THE OTHER WAY OUT OF THE PROCESS. `Process(` above refuses the direct
    // subprocess; `NSAppleScript(source: "do shell script …")` runs the same
    // `/bin/sh` through a different framework and needs no `import Darwin` and
    // no `Process` anywhere. It is the shape a reviewer reaches for once the
    // obvious one is closed, and it appears nowhere under `Sources/` today.
    "NSAppleScript",
]

/// How a source file GETS to an agent tool's settings file.
///
/// The list this guard enters its denylist loop on, and the distinction it
/// draws is the whole point: REACHING the path, not SPELLING it. The first two
/// entries were the whole condition once, and a measured mutation walked past
/// them — a six-line `HookInstaller` appended to
/// `Sources/CoffeeBarUI/ProcessGovernance.swift` calling
/// `try? Data(snippet.utf8).write(to: HookHealthReader.defaultURL(for: tool))`,
/// with a `Button("Install")` beside Reveal in the Preferences window. That
/// build TRUNCATES AND OVERWRITES `~/.claude/settings.json`,
/// `~/.codex/hooks.json` and `~/.cursor/hooks.json`, and the whole suite stayed
/// green: `ProcessGovernance.swift` spells neither `.claude/settings.json` nor
/// `settingsURL`, so the loop never read it.
///
/// The invariant is a PRODUCT rule — design §6, print never write — and it was
/// enforced as a per-file substring ban. A file does not need to know how the
/// path is spelled to overwrite it. It needs a function that hands the path
/// over, and there are exactly two of those.
///
/// ADDING AN ENTRY IS THE MAINTENANCE COST, stated rather than hidden: a third
/// accessor that returns one of these URLs belongs here the day it is written.
/// The `knowsThePath` equality below is what makes that visible — a new caller
/// of an accessor already listed turns it red rather than joining silently.
let pathReachingTokens = [
    ".claude/settings.json",
    "settingsURL",
    "HookHealthReader.defaultURL",
    "HookHealth.settingsPath",
]

@Test func noSourceFileThatKnowsTheSettingsPathCanWriteToIt() throws {
    // A behavioural check only covers the paths it drives. This one reads the
    // sources instead: whichever file can REACH `~/.claude/settings.json` must
    // contain no call that puts bytes on disk.
    //
    // REACH, not spell — `pathReachingTokens` carries the measured reason, and
    // it is the difference between this guard and the one a mutation defeated.
    let files = FileManager.default
    let sources = packageRoot.appending(path: "Sources")

    let enumerator = try #require(files.enumerator(atPath: sources.path))
    let swiftFiles = enumerator.compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") }

    // A walk that reached nothing would satisfy the loop below by never
    // entering it.
    #expect(swiftFiles.count >= 20,
            "the scan reached \(swiftFiles.count) files under \(sources.path)")

    var knowsThePath: [String] = []
    for relative in swiftFiles {
        let source = try String(contentsOf: sources.appending(path: relative), encoding: .utf8)
        guard pathReachingTokens.contains(where: { source.contains($0) }) else { continue }
        knowsThePath.append((relative as NSString).lastPathComponent)

        for call in forbiddenWriteCalls {
            #expect(!source.contains(call), """
                \(relative) can reach an agent tool's settings file and names \
                \(call). Design §6 forbids writing that file: print the snippet \
                for the user to paste instead.
                """)
        }
    }

    // The literal is the anchor. Without it a renamed reader would match
    // nothing, the loop would never run, and this check would pass by reading
    // no file at all.
    //
    // `TelemetryRecon.swift` is the one that was already there — handoff §15.4
    // reads the same file to decide the telemetry mode, and its `.ownIt` case
    // is described as a mode where "coffee-bar may write its own" config. That
    // is about coffee-bar's OWN config, and the loop above now makes the other
    // reading of that sentence fail here.
    //
    // `ServingModel.swift` joined the set when `hookAdvisory` landed: the panel
    // line has to NAME the file the user must fix, or it is not actionable, and
    // that spells the path out in the model. Admitting it here is the point of
    // the anchor rather than a cost of it — the loop above now holds the same
    // no-write line over the model that renders the advice as it does over the
    // reader that produced it.
    //
    // `HookSnippet.swift` joined it next, and it is the file design §6 exists
    // for: it PRINTS what a writer would otherwise have written. The line that
    // matches this scan is the one recording which file its MATCHER shape was
    // measured from — not its command form, whose own comment cites
    // `docs/QUICKSTART.md` but no SETTINGS path, which is what this scan looks
    // for — and it is admitted rather than reworded, because a comment edited to
    // slip past this anchor is how the next file that really does write one
    // gets in.
    //
    // `YourAgents.swift`, then a part of `PreferencesView.swift`, joined when this scan started keying on the
    // ACCESSORS rather than on the spelling, and it is the file the widening
    // exists for. It names `HookHealth.settingsPath(for:)` to LABEL each tool's
    // row and `HookHealthReader.defaultURL(for:)` to hand Finder something to
    // select — two ways to hold the path of a file this window must never
    // write, in the one surface that offers the button a helpful refactor would
    // turn into an installer.
    //
    // It is also what stops the widening being undone quietly. Delete the label
    // and the Reveal button and this window drops out of the scan; the equality
    // below then goes RED rather than letting a file leave the loop in silence.
    // `TapWiringReader.swift` reads the `env` block to tell whether Claude Code
    // reports its token counts here, and `TapSnippet.swift` prints the lines.
    // `TokenText.swift` tells the user which file to paste them into.
    // `AgentRows.swift` names the file from which pasted hooks should come out.
    #expect(knowsThePath.sorted() == ["AgentRows.swift",
                                      "HookHealth.swift",
                                      "HookHealthReader.swift",
                                      "HookSnippet.swift",
                                      "ServingModel.swift",
                                      "TapSnippet.swift",
                                      "TapWiringReader.swift",
                                      "TelemetryRecon.swift",
                                      "TokenText.swift",
                                      "YourAgents.swift"],
            "the set of files that can reach the settings path changed: \(knowsThePath.sorted())")
}

// MARK: - A plugin that does not find the app

/// A settings file and a folder in which the plugin looks for the app.
private func pluginOn(hooks: String = "{}", command mode: Int?) throws -> HookHealthReader {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "coffee-bar-health-\(UUID().uuidString)")
    let programs = folder.appending(path: "CoffeeBar.app/Contents/MacOS")
    try FileManager.default.createDirectory(at: programs, withIntermediateDirectories: true)
    let settings = folder.appending(path: "settings.json")
    try Data(#"{"enabledPlugins": {"coffee-bar@coffee-bar": true}, "hooks": \#(hooks)}"#.utf8).write(to: settings)
    if let mode {
        let command = programs.appending(path: "coffeebar").path
        #expect(FileManager.default.createFile(atPath: command, contents: Data(), attributes: [.posixPermissions: mode]))
    }
    return HookHealthReader(hookFiles: [.claudeCode: settings], pluginPlaces: ["/nowhere", folder.path])
}

@Test func aPluginThatFindsTheAppIsWired() throws {
    let reader = try pluginOn(command: 0o755)
    #expect(reader.status() == .wired && reader.status(for: .claudeCode) == .wired)
}

@Test(arguments: [nil, 0o644])
func aPluginThatDoesNotFindTheAppIsNotWired(mode: Int?) throws {
    let reader = try pluginOn(command: mode)
    #expect(reader.status() == .strandedPlugin && reader.status(for: .claudeCode) == .strandedPlugin)
}

@Test func hooksInTheSettingsStillCountBesideAStrandedPlugin() throws {
    let file = try #require(try JSONSerialization.jsonObject(
        with: Data(contentsOf: fixtures.appending(path: "wired.json"))) as? [String: Any])
    let hooks = try JSONSerialization.data(withJSONObject: try #require(file["hooks"]))
    #expect(try pluginOn(hooks: String(decoding: hooks, as: UTF8.self), command: nil).status() == .wired)
}

@MainActor
@Test func theLineForAStrandedPluginSaysWhereTheAppMustBe() {
    #expect(ServingModel.advisory(for: .claudeCode, status: .strandedPlugin) == """
        The Claude Code plugin does not find coffee-bar, so no session arrives. Move CoffeeBar.app to Applications.
        """)
    #expect(ServingModel.advisory(for: .codex, status: .strandedPlugin) == """
        The Codex plugin does not find coffee-bar, so no session arrives. Move CoffeeBar.app to Applications.
        """)
}

// MARK: - The plugin of Codex

/// A home folder of Codex, with the plugin or without.
private func codexHome(plugin: Bool, hooks: String? = nil, app: Bool = true) throws -> HookHealthReader {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "coffee-bar-codex-\(UUID().uuidString)")
    let programs = folder.appending(path: "CoffeeBar.app/Contents/MacOS")
    try FileManager.default.createDirectory(at: programs, withIntermediateDirectories: true)
    if app {
        #expect(FileManager.default.createFile(atPath: programs.appending(path: "coffeebar").path, contents: Data(),
                                               attributes: [.posixPermissions: 0o755]))
    }
    // As `codex plugin add` leaves it. `codex plugin remove` takes the last two folders.
    let place = "plugins/cache/coffee-bar" + (plugin ? "/coffee-bar/0.4.0" : "")
    try FileManager.default.createDirectory(at: folder.appending(path: place), withIntermediateDirectories: true)
    let file = folder.appending(path: "hooks.json")
    if let hooks { try Data(hooks.utf8).write(to: file) }
    return HookHealthReader(hookFiles: [.codex: file], pluginPlaces: ["/nowhere", folder.path])
}

@Test func anInstalledCodexPluginIsWiredWithoutAHookFile() throws {
    let reader = try codexHome(plugin: true)
    #expect(reader.statuses() == [.codex: .wired])
    #expect(reader.setUps() == [.codex: AgentSetUp(plugin: .on, reportsTokens: true)])
    let gone = try codexHome(plugin: false)
    #expect(gone.statuses() == [:])
    #expect(gone.statuses(advising: [.codex]) == [.codex: .unreadable])
    #expect(gone.setUps() == [.codex: AgentSetUp()])
}

@Test func hooksOfSomebodyElseBesideTheCodexPluginAreNoFault() throws {
    let others = #"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "say done"}]}]}}"#
    #expect(try codexHome(plugin: true, hooks: others).statuses() == [.codex: .wired])
    #expect(try codexHome(plugin: true, hooks: others, app: false).statuses() == [.codex: .strandedPlugin])
    guard case .missing(let events) = try codexHome(plugin: false, hooks: others).status(for: .codex) else {
        Issue.record("a file without our hooks reached another verdict")
        return
    }
    #expect(events.count == 5)
}

@Test func whoReportsTokensIsReadFromTheHooks() throws {
    let snippet = try #require(HookSnippet.json(for: .codex))
    #expect(try codexHome(plugin: false, hooks: snippet).setUps()
            == [.codex: AgentSetUp(ownHooks: .all, reportsTokens: true)])
    // What an earlier version printed.
    let older = snippet.replacing("PostModelRequest", with: "Other")
    #expect(try codexHome(plugin: false, hooks: older).statuses() == [.codex: .wired])
    #expect(try codexHome(plugin: false, hooks: older).setUps() == [.codex: AgentSetUp(ownHooks: .all)])
    #expect(try codexHome(plugin: true, hooks: older).setUps()
            == [.codex: AgentSetUp(plugin: .on, ownHooks: .all, reportsTokens: true)])
    #expect(try pluginOn(command: 0o755).setUps() == [.claudeCode: AgentSetUp(plugin: .on, reportsTokens: true)])
    // The hooks of Claude Code have no such event. Only its plugin does.
    #expect(HookHealthReader(settingsURL: fixtures.appending(path: "wired.json")).setUps()
            == [.claudeCode: AgentSetUp(ownHooks: .all)])
}

/// Named bug this catches: "No count" for ever beside a plugin that starts nothing,
/// where the pasted hooks make the rest look well.
@Test func aPluginThatDoesNotFindTheAppReportsNoTokens() throws {
    #expect(try pluginOn(command: nil).setUps() == [.claudeCode: AgentSetUp(plugin: .stranded)])
    #expect(try codexHome(plugin: true, app: false).setUps() == [.codex: AgentSetUp(plugin: .stranded)])
}

@Test func aPluginThatIsSwitchedOffIsNotTakenForNone() throws {
    // As `claude plugin disable` leaves it. `claude plugin uninstall` takes the entry away.
    let folder = FileManager.default.temporaryDirectory.appending(path: "coffee-bar-off-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "settings.json")
    func setUp(_ text: String) throws -> AgentSetUp? {
        try Data(text.utf8).write(to: file)
        return HookHealthReader(settingsURL: file).setUps()[.claudeCode]
    }
    #expect(try setUp(#"{"enabledPlugins": {"coffee-bar@coffee-bar": false}}"#) == AgentSetUp(plugin: .off))
    #expect(try setUp(#"{"enabledPlugins": {"other@other": false}}"#) == AgentSetUp())
    // One pasted hook of many, and it is not one of those that decide something.
    #expect(try setUp(#"{"hooks": {"Interrupt": [{"hooks": [{"type": "command", "command": "coffeebar hook"}]}]}}"#)
            == AgentSetUp(ownHooks: .some))
    #expect(try setUp(#"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "say done"}]}]}}"#) == AgentSetUp())
    // Broken is something else than not there, and than empty.
    #expect(try setUp(#"{"hooks": {,}"#) == AgentSetUp(isBroken: true))
    #expect(try setUp("") == AgentSetUp())
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
    #expect(HookHealthReader(settingsURL: file).setUps() == [.claudeCode: AgentSetUp(isBroken: true)])
    try FileManager.default.removeItem(at: file)
    #expect(HookHealthReader(settingsURL: file).setUps() == [.claudeCode: AgentSetUp()])
}

@Test func theHooksOfCursorAreFoundInTheirOwnShape() {
    let files = packageRoot.appending(path: "Tests/Fixtures/cursor-settings")
    func setUp(_ name: String) -> AgentSetUp? {
        HookHealthReader(hookFiles: [.cursor: files.appending(path: name)]).setUps()[.cursor]
    }
    #expect(setUp("wired-with-turn-signals.json") == AgentSetUp(ownHooks: .all))
    #expect(setUp("missing-session-start.json") == AgentSetUp(ownHooks: .some))
    #expect(setUp("captured.json") == AgentSetUp())
}
