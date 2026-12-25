// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import Foundation
import Testing
@testable import CoffeeBarPower

/// A directory of its own, never the user's.
private struct Scratch {
    let folder = FileManager.default.temporaryDirectory
        .appending(path: "cb-tokens-\(UUID().uuidString)")
    var store: TokenStore { TokenStore(path: folder.appending(path: "tokens.json").path) }
    var file: URL { folder.appending(path: "tokens.json") }

    func names() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }
    func mode(_ url: URL) -> Int16? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions]
            as? NSNumber)??.int16Value
    }
    func makeFolder() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    func remove() {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        try? FileManager.default.removeItem(at: folder)
    }
}

private func ledger(_ count: Int) -> TokenLedger {
    var ledger = TokenLedger()
    ledger.add(TokenSample(tool: .claudeCode, model: "claude-haiku-5-5", kind: .output, source: "main",
                           sessionID: "s-1", count: count),
               repository: "coffee-bar", on: Day(year: 2026, month: 12, day: 25))
    ledger.addBattery(1.5, to: .shared, on: Day(year: 2026, month: 12, day: 25))
    return ledger
}

@Test func aLedgerReadsBackAsItWasSaved() throws {
    let scratch = Scratch()
    defer { scratch.remove() }
    // Nothing saved yet is an empty ledger and not an error.
    #expect(try scratch.store.load() == TokenLedger())

    try scratch.store.save(ledger(7))
    #expect(try scratch.store.load() == ledger(7))
    try scratch.store.save(ledger(8))
    #expect(try scratch.store.load() == ledger(8))
    // Nothing is left over from writing it.
    #expect(scratch.names() == ["tokens.json"])
}

@Test func theLedgerIsForItsOwnerOnly() throws {
    let scratch = Scratch()
    defer { scratch.remove() }
    try scratch.store.save(ledger(7))
    #expect(scratch.mode(scratch.file) == 0o600)
    #expect(scratch.mode(scratch.folder) == 0o700)

    // A file somebody opened up is closed again by the next save.
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: scratch.file.path)
    try scratch.store.save(ledger(8))
    #expect(scratch.mode(scratch.file) == 0o600)
}

@Test func theSavedFileHoldsNothingButTheLedger() throws {
    let scratch = Scratch()
    defer { scratch.remove() }
    try scratch.store.save(ledger(7))
    let text = try String(contentsOf: scratch.file, encoding: .utf8)
    #expect(text == #"{"battery":[{"day":"2026-12-25","percent":1.5}],"rows":[{"day":"2026-12-25","#
        + #""kind":"output","model":"claude-haiku-5-5","repository":"coffee-bar","source":"main","#
        + #""tokens":7,"tool":"claudeCode"}],"version":1}"#)
}

@Test func aLinkIsNeitherReadNorWrittenThrough() throws {
    // Named bug this catches: a link at this path that points at a file of the
    // user's, which the next save then replaces with numbers.
    let scratch = Scratch()
    defer { scratch.remove() }
    try scratch.makeFolder()
    let other = scratch.folder.appending(path: "other.json")
    try JSONEncoder().encode(ledger(3)).write(to: other)
    try FileManager.default.createSymbolicLink(at: scratch.file, withDestinationURL: other)

    #expect(throws: TokenStoreError.notAPlainFile) { try scratch.store.load() }
    try scratch.store.save(ledger(8))
    #expect(try scratch.store.load() == ledger(8))
    #expect(try JSONDecoder().decode(TokenLedger.self, from: Data(contentsOf: other)) == ledger(3))
}

@Test func whatIsNotAPlainFileIsRefusedAtOnce() throws {
    let scratch = Scratch()
    defer { scratch.remove() }
    try scratch.makeFolder()
    // Opening a pipe nobody writes to waits for ever, and this runs at launch.
    #expect(mkfifo(scratch.file.path, 0o600) == 0)
    #expect(throws: TokenStoreError.notAPlainFile) { try scratch.store.load() }
    try FileManager.default.removeItem(at: scratch.file)

    try FileManager.default.createDirectory(at: scratch.file, withIntermediateDirectories: false)
    #expect(throws: TokenStoreError.notAPlainFile) { try scratch.store.load() }
    try FileManager.default.removeItem(at: scratch.file)

    #expect(FileManager.default.createFile(atPath: scratch.file.path, contents: nil))
    #expect(truncate(scratch.file.path, off_t(TokenStore.largestFile) + 1) == 0)
    #expect(throws: TokenStoreError.tooLarge) { try scratch.store.load() }
}

@Test func anUnreadableLedgerIsKeptBesideTheNewOne() throws {
    let scratch = Scratch()
    defer { scratch.remove() }
    try scratch.makeFolder()
    let day = Day(year: 2026, month: 12, day: 25)

    var kept: [String] = []
    for text in ["{\"version\":1,\"rows\":[", "not json", "{\"version\":2}"] {
        try Data(text.utf8).write(to: scratch.file)
        #expect(throws: (any Error).self) { try scratch.store.load() }
        let aside = try #require(try scratch.store.setAside(on: day))
        #expect(try String(contentsOf: aside, encoding: .utf8) == text)
        kept.append(aside.lastPathComponent)
        #expect(try scratch.store.load() == TokenLedger())
    }
    #expect(kept == ["tokens-set-aside-2026-12-25.json", "tokens-set-aside-2026-12-25-2.json",
                     "tokens-set-aside-2026-12-25-3.json"])
    // With nothing there, there is nothing to keep.
    #expect(try scratch.store.setAside(on: day) == nil)
}

@Test func deleteAllLeavesNoCopy() throws {
    // Named bug this catches: "Delete all" in the window, with the copies that
    // were set aside still on the disk.
    let scratch = Scratch()
    defer { scratch.remove() }
    try scratch.store.save(ledger(7))
    _ = try scratch.store.setAside(on: Day(year: 2026, month: 12, day: 24))
    try scratch.store.save(ledger(8))
    try Data("socket".utf8).write(to: scratch.folder.appending(path: "ingest.sock.lock"))
    try scratch.store.delete()
    #expect(scratch.names() == ["ingest.sock.lock"])
    #expect(try scratch.store.load() == TokenLedger())
    // Twice is not an error.
    try scratch.store.delete()
}

@Test func aSaveThatFailsLeavesTheLastOne() throws {
    let scratch = Scratch()
    defer { scratch.remove() }
    try scratch.store.save(ledger(7))
    // The folder is opened up again by `save`, so the failure has to come from
    // the name: a directory cannot be replaced by a file.
    let blocked = TokenStore(path: scratch.folder.appending(path: "inner").path)
    try FileManager.default.createDirectory(at: scratch.folder.appending(path: "inner/x"),
                                            withIntermediateDirectories: true)
    #expect(throws: TokenStoreError.system(EISDIR)) { try blocked.save(ledger(9)) }
    #expect(scratch.names() == ["inner", "tokens.json"], "it left a temporary file")
    #expect(try scratch.store.load() == ledger(7))
}

@Test func theLedgerIsBesideTheSockets() {
    #expect(TokenStore.defaultPath.hasSuffix("/Library/Application Support/coffee-bar/tokens.json"))
}

// MARK: - The gauge

@Test func theGaugeReadsTheRawCapacities() {
    // From an M-series Mac. The percentage in the menu bar comes from the other
    // two, which are already 0 to 100.
    let properties: [String: Any] = [
        "AppleRawCurrentCapacity": 5120, "AppleRawMaxCapacity": 8421,
        "CurrentCapacity": 61, "MaxCapacity": 100,
    ]
    #expect(BatteryChargeReader.charge(from: properties) == BatteryCharge(raw: 5120, full: 8421))
    for name in ["AppleRawCurrentCapacity", "AppleRawMaxCapacity"] {
        var missing = properties
        missing[name] = nil
        #expect(BatteryChargeReader.charge(from: missing) == nil, "\(name)")
        missing[name] = 0
        #expect((BatteryChargeReader.charge(from: missing) == nil) == (name == "AppleRawMaxCapacity"), "\(name)")
        missing[name] = "many"
        #expect(BatteryChargeReader.charge(from: missing) == nil, "\(name)")
    }
}

@Test func theGaugeAgreesWithIoreg() throws {
    // A Mac without a battery has nothing to read, and must say so.
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/sbin/ioreg")
    process.arguments = ["-rn", "AppleSmartBattery", "-d", "1"]
    process.standardOutput = pipe
    try process.run()
    let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()

    func value(_ name: String) -> Int? {
        text.split(separator: "\n").first { $0.contains("\"\(name)\" = ") }
            .flatMap { $0.split(separator: "=").last }
            .flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    }
    let read = BatteryChargeReader().read()
    guard let full = value("AppleRawMaxCapacity"), let raw = value("AppleRawCurrentCapacity") else {
        #expect(read == nil)
        return
    }
    let charge = try #require(read)
    // It can move between the two readings, by a little.
    #expect(abs(charge.full - full) <= full / 50)
    #expect(abs(charge.raw - raw) <= full / 50)
}
