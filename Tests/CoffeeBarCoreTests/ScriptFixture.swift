// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// What a script of this repository printed, both streams in one, and its exit code.
struct ScriptRun {
    let status: Int32
    let output: String
}

/// Runs `scripts/<name>` as it is in this checkout.
///
/// - Parameter temporary: where the script puts its temporary files.
func runScript(_ name: String, _ arguments: [String] = [], temporary: URL? = nil) throws -> ScriptRun {
    let process = Process()
    process.executableURL = repoRoot().appending(path: "scripts/\(name)")
    process.arguments = arguments
    if let temporary {
        process.environment = ProcessInfo.processInfo.environment
            .merging(["TMPDIR": temporary.path]) { $1 }
    }
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    // Read first: a full pipe would keep the script from ending.
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return ScriptRun(status: process.terminationStatus, output: String(decoding: output, as: UTF8.self))
}

/// Gives `body` an empty folder and removes it afterwards.
func withTemporaryFolder<Result>(_ body: (URL) throws -> Result) throws -> Result {
    let folder = FileManager.default.temporaryDirectory
        .appending(path: "coffee-bar-test-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    return try body(folder)
}
