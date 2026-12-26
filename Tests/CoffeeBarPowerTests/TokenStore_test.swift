// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import Darwin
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

/// A second descriptor for the open file at `path`, as a child process has it for
/// a moment between its start and its `exec`.
private func inheritedCopy(of path: String, not own: Int32 = -1) -> Int32? {
    let wanted = URL(fileURLWithPath: path).pathComponents.suffix(2)
    for descriptor in 0..<getdtablesize() where descriptor != own {
        var name = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &name) == 0 else { continue }
        let bytes = name.prefix { $0 != 0 }.map(UInt8.init(bitPattern:))
        if URL(fileURLWithPath: String(decoding: bytes, as: UTF8.self)).pathComponents.suffix(2) == wanted {
            return fcntl(descriptor, F_DUPFD_CLOEXEC, 0)
        }
    }
    return nil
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
    // Left by an app that was stopped while it wrote. It is a ledger too.
    try Data("{".utf8).write(to: scratch.folder.appending(path: "tokens.json.new"))
    try scratch.store.delete()
    #expect(scratch.names() == ["ingest.sock.lock"])
    #expect(try scratch.store.load() == TokenLedger())
    // Twice is not an error.
    try scratch.store.delete()
}

@Test func onlyOneCopyOfTheAppOwnsTheLedger() throws {
    // Named bug this catches: a second copy that writes what it read an hour
    // ago over what the first one counted since.
    let scratch = Scratch()
    defer { scratch.remove() }
    let second = scratch.store
    var child: Int32 = -1
    defer { close(child) }
    do {
        let first = scratch.store
        #expect(try first.claim())
        #expect(try first.claim(), "it has it already")
        #expect(try !second.claim())
        #expect(scratch.names() == ["tokens.lock"])
        #expect(scratch.mode(scratch.folder.appending(path: "tokens.lock")) == 0o600)
        #expect(scratch.mode(scratch.folder) == 0o700)
        try first.save(ledger(7))
        #expect(try !second.claim(), "a save let go of it")
        child = try #require(inheritedCopy(of: scratch.folder.appending(path: "tokens.lock").path))
    }
    // The first one has quit, and a process that it was starting has not.
    #expect(try second.claim())
}

@Test func theLockIsNotTakenThroughALink() throws {
    let scratch = Scratch()
    defer { scratch.remove() }
    try scratch.makeFolder()
    let lock = scratch.folder.appending(path: "tokens.lock")
    let other = scratch.folder.appending(path: "other")
    try Data().write(to: other)
    try FileManager.default.createSymbolicLink(at: lock, withDestinationURL: other)
    #expect(throws: TokenStoreError.notAPlainFile) { try scratch.store.claim() }
    try FileManager.default.removeItem(at: lock)
    #expect(mkfifo(lock.path, 0o600) == 0)
    #expect(throws: TokenStoreError.notAPlainFile) { try scratch.store.claim() }
}

@Test func itKnowsWhetherAnythingIsOnTheDisk() throws {
    let scratch = Scratch()
    defer { scratch.remove() }
    let day = Day(year: 2026, month: 12, day: 25)
    #expect(!scratch.store.holdsSomething())
    #expect(scratch.names() == [], "looking made something")
    #expect(try scratch.store.claim())
    #expect(!scratch.store.holdsSomething(), "the lock is nobody's data")
    try scratch.store.save(ledger(7))
    #expect(scratch.store.holdsSomething())
    _ = try scratch.store.setAside(on: day)
    #expect(scratch.names() == ["tokens-set-aside-2026-12-25.json", "tokens.lock"])
    #expect(scratch.store.holdsSomething(), "a copy is data too")
    try scratch.store.delete()
    #expect(!scratch.store.holdsSomething())
    // An app that was stopped while it wrote leaves this.
    try Data("{".utf8).write(to: scratch.folder.appending(path: "tokens.json.new"))
    #expect(scratch.store.holdsSomething())
    // A link that leads nowhere is still in the way of a new file.
    try scratch.store.delete()
    try FileManager.default.createSymbolicLink(atPath: scratch.file.path, withDestinationPath: "/nowhere")
    #expect(scratch.store.holdsSomething())
}

@Test func aLedgerWithNothingInItIsNoFile() throws {
    let scratch = Scratch()
    defer { scratch.remove() }
    try scratch.store.save(TokenLedger())
    #expect(scratch.names() == [])
    try scratch.store.save(ledger(7))
    try scratch.store.save(TokenLedger())
    #expect(scratch.names() == [])
}

@Test func copiesSetAsideAreForgottenByTheirDay() throws {
    let scratch = Scratch()
    defer { scratch.remove() }
    try scratch.makeFolder()
    let names = ["tokens-set-aside-2026-09-26.json", "tokens-set-aside-2026-09-26-2.json",
                 "tokens-set-aside-2026-09-27.json", "tokens-set-aside-2027-01-01.json",
                 "tokens-set-aside-notes.json", "tokens-set-aside-(mine).json", "tokens.json",
                 "other-2020-01-01.json"]
    for name in names { try Data().write(to: scratch.folder.appending(path: name)) }
    scratch.store.forgetCopies(before: Day(year: 2026, month: 9, day: 27))
    #expect(scratch.names() == names.dropFirst(2).sorted())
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

    // The ledger itself, while its new version cannot be written.
    try FileManager.default.createDirectory(at: scratch.folder.appending(path: "tokens.json.new/x"),
                                            withIntermediateDirectories: true)
    #expect(throws: TokenStoreError.system(EEXIST)) { try scratch.store.save(ledger(9)) }
    #expect(try scratch.store.load() == ledger(7))
}

@Test func aHalfWrittenFileDoesNotStopTheNextSave() throws {
    // Named bug this catches: one crash during a save, and no count is ever
    // saved again.
    let scratch = Scratch()
    defer { scratch.remove() }
    try scratch.makeFolder()
    try Data("{".utf8).write(to: scratch.folder.appending(path: "tokens.json.new"))
    try scratch.store.save(ledger(7))
    #expect(try scratch.store.load() == ledger(7))
    #expect(scratch.names() == ["tokens.json"])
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
