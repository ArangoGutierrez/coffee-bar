// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing

/// `scripts/check-test-log.sh` on lines that real runs printed.
private func check(_ lines: [String]) throws -> ScriptRun {
    try withTemporaryFolder { folder in
        let log = folder.appending(path: "test.log")
        try (lines.joined(separator: "\n") + "\n").write(to: log, atomically: true, encoding: .utf8)
        return try runScript("check-test-log.sh", [log.path])
    }
}

private let started = "◇ Test run started."
private let core = "✔ Test run with 417 tests in 10 suites passed after 31.569 seconds."
private let ui = "━ Test run with 603 tests in 4 suites passed after 5.465 seconds with 1 known issue."
private let one = "✔ Test run with 1 test in 0 suites passed after 0.407 seconds."

@Test func aLogInWhichEveryRunPassedIsAccepted() throws {
    let three = try check([started, "✔ Test aThing() passed after 0.001 seconds.", core, started, ui, started, one])
    #expect(three.status == 0)
    #expect(three.output == "3 test runs, all finished and passed\n")
    // Older toolchains put every bundle into one run.
    let merged = try check([started, core])
    #expect(merged.status == 0)
    #expect(merged.output == "1 test run, finished and passed\n")
}

/// A test that calls `exit(0)`, or a tool that does, ends its bundle, and
/// `swift test` answers 0.
@Test func aRunThatEndedEarlyIsRefused() throws {
    let early = try check([started, core, started, "◇ Test aThing() started.", started, one])
    #expect(early.status == 1)
    #expect(early.output == "error: 3 test runs started and 2 finished. A test ended its process.\n")
}

@Test func aFailedRunIsRefusedWhateverTheExitCodeWas() throws {
    let failed = try check([started, core, started,
                            "✘ Test run with 52 tests in 2 suites failed after 1.162 seconds with 5 issues."])
    #expect(failed.status == 1)
    #expect(failed.output == "error: a test run failed\n")
}

@Test func aLogWithoutTestsIsRefused() throws {
    let nothing = try check(["Build complete! (3.21s)"])
    #expect(nothing.status == 1)
    #expect(nothing.output == "error: no test run in this log\n")
    let empty = try check([started, core, started, "✔ Test run with 0 tests in 0 suites passed after 0.001 seconds."])
    #expect(empty.status == 1)
    #expect(empty.output == "error: a test run had no tests\n")
    #expect(try runScript("check-test-log.sh").status == 2)
}

/// What a test prints is not what the run prints.
@Test func aLineInsideATestDoesNotCountAsARun() throws {
    let quoted = try check([started, #"↳ log → "◇ Test run started.""#, "a Test run with 3 tests passed after lunch",
                            #"↳ log → "✘ Test run with 3 tests in 1 suite failed after 1.0 seconds""#, core])
    #expect(quoted.status == 0)
    #expect(quoted.output == "1 test run, finished and passed\n")
}

@Test func theWorkflowReadsTheLogOfTheSuite() throws {
    let workflow = try String(contentsOf: repoRoot().appending(path: ".github/workflows/ci.yml"), encoding: .utf8)
    let commands = workflow.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
    let test = try #require(commands.firstIndex(of: #"swift test 2>&1 | tee "${RUNNER_TEMP}/test.log""#))
    #expect(commands[test - 1] == "set -o pipefail", "tee would hide that the tests failed")
    #expect(commands[test + 1] == #"scripts/check-test-log.sh "${RUNNER_TEMP}/test.log""#)
}
