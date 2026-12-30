// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Testing
import Foundation
import Darwin
import CoffeeBarCore
@testable import CoffeeBarIngest

/// A socket path inside a directory this test owns, and nothing else does.
///
/// Two constraints shape it.
///
/// `sun_path` is 104 bytes (`sys/un.h:79`) and the per-user temporary directory
/// is already 49 bytes on macOS, so the tail must stay short: `/cb-XXXXXX/i.sock`
/// adds 17, for 66. A UUID-named socket directly under the temporary directory
/// reaches 93 and a slightly longer temp root overflows.
///
/// Its OWN directory, never the shared temporary directory: `start()` sets the
/// socket's parent to 0700, and a test has no business changing the mode of a
/// directory it shares with the rest of the system.
struct SocketSandbox {
    let directory: URL

    init() {
        let tag = String(UUID().uuidString.prefix(6)).lowercased()
        directory = FileManager.default.temporaryDirectory.appending(path: "cb-\(tag)")
    }

    var path: String { directory.appending(path: "i.sock").path }

    func makeDirectory() throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
    }

    /// `stop()` deliberately leaves the socket node behind, so each test takes
    /// its own directory away with it.
    func remove() { try? FileManager.default.removeItem(at: directory) }
}

/// A second directory this test owns, OUTSIDE the socket's 0700 parent.
///
/// It is where a symlink at the socket path points, and where a relocated
/// socket would land. 0755 on purpose: finding I2 is that the bind leaves the
/// one directory no other user can traverse, so the far end has to be a place
/// where that matters.
///
/// The same 104-byte `sun_path` budget applies. The per-user temporary
/// directory is 49 bytes and `/cb-rt-XXXXXX/r.sock` adds 20, for 69.
private struct RelocationTarget {
    let directory: URL

    init() {
        let tag = String(UUID().uuidString.prefix(6)).lowercased()
        directory = FileManager.default.temporaryDirectory.appending(path: "cb-rt-\(tag)")
    }

    var path: String { directory.appending(path: "r.sock").path }

    func makeDirectory() throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o755])
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}

func mode(ofItemAtPath path: String) -> Int16? {
    (try? FileManager.default.attributesOfItem(atPath: path)[.posixPermissions]
        as? NSNumber)??.int16Value
}

/// What kind of object sits at `path`, without following a symlink.
///
/// `attributesOfItem` is `lstat`-based, so a symlink answers
/// `.typeSymbolicLink` and never the type of its target. That distinction is
/// the whole of finding I2: a test that followed the link would report a socket
/// and never see that the socket is somewhere else.
private func fileType(ofItemAtPath path: String) -> FileAttributeType? {
    (try? FileManager.default.attributesOfItem(atPath: path)[.type]) as? FileAttributeType
}

/// The longest a post may take before the test stops waiting for it.
///
/// Bounding this is not tidiness. `curl` with no limit waits for an answer for
/// ever, and a listener that is bound but not being SERVED gives it none: the
/// node is in the listen backlog, so the connection succeeds and then nothing
/// arrives. Measured, that hung one test body permanently and took the whole run
/// with it — 375 tests started, 318 finished, and the run had to be killed after
/// ten minutes with no failure reported at all.
///
/// Sixty seconds is far longer than any post here needs. The exchange is one
/// small POST over a local socket, and even under the CPU oversubscription that
/// `pumpBudget` is sized for the whole suite finishes in about 150 s. A post
/// that reaches this limit reports `curl` exit 28.
private let postTimeoutSeconds = "60"

/// Posts one payload the way a real hook does. `/usr/bin/curl` ships with macOS.
///
/// Returns `curl`'s exit status: 0 on success, 7 when the socket could not be
/// connected to, and 28 when the listener accepted the connection and never
/// answered within `postTimeoutSeconds`.
@discardableResult
private func post(_ json: String, to socketPath: String, header: String? = nil) throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
    process.arguments = ["--silent", "--show-error", "--fail",
                         "--max-time", postTimeoutSeconds,
                         "--unix-socket", socketPath,
                         "-X", "POST",
                         "-H", "Content-Type: application/json",
                         "--data", json,
                         "http://localhost/event"] + (header.map { ["-H", $0] } ?? [])
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    return process.terminationStatus
}

/// Posts a body that is too large to pass through `argv`.
///
/// `ARG_MAX` is 1 MiB on macOS (`getconf ARG_MAX`) and bounds the arguments and
/// the environment TOGETHER, so a body near the 1 MiB request cap cannot ride on
/// the command line the way `post(_:to:)` sends one. The payload goes to a file
/// instead.
///
/// `--data-binary` rather than `--data`: `--data` strips newlines, and a test
/// about exact framing must send exactly the bytes on disk.
@discardableResult
private func post(contentsOfFile path: String, to socketPath: String) throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
    process.arguments = ["--silent", "--show-error", "--fail",
                         "--max-time", postTimeoutSeconds,
                         "--unix-socket", socketPath,
                         "-X", "POST",
                         "-H", "Content-Type: application/json",
                         "--data-binary", "@\(path)",
                         "http://localhost/event"]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    return process.terminationStatus
}

/// A raw `AF_UNIX` client, for the two things `curl` cannot express: a half-open
/// connection that sends an incomplete header and then waits, and a direct look
/// at whether the server has closed its end.
final class RawClient {
    private let descriptor: Int32

    /// Without `SO_NOSIGPIPE`, writing to a socket the server has already closed
    /// raises SIGPIPE and takes the whole test process down with it.
    private static func open(_ family: Int32) -> Int32? {
        let opened = socket(family, SOCK_STREAM, 0)
        guard opened >= 0 else { return nil }
        var on: Int32 = 1
        setsockopt(opened, SOL_SOCKET, SO_NOSIGPIPE, &on,
                   socklen_t(MemoryLayout<Int32>.size))
        return opened
    }

    /// The same client on 127.0.0.1.
    init?(loopbackPort port: UInt16) {
        guard let opened = Self.open(AF_INET) else { return nil }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = UInt32(0x7f00_0001).bigEndian
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(opened, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else {
            Darwin.close(opened)
            return nil
        }
        descriptor = opened
    }

    init?(path: String) {
        guard let opened = Self.open(AF_UNIX) else { return nil }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            Darwin.close(opened)
            return nil
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }

        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(opened, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            Darwin.close(opened)
            return nil
        }
        descriptor = opened
    }

    func transmit(_ text: String) { transmit(Data(text.utf8)) }

    func transmit(_ bytes: Data) {
        _ = bytes.withUnsafeBytes {
            Darwin.send(descriptor, $0.baseAddress, $0.count, 0)
        }
    }

    /// True once the server has closed its end of the connection.
    var peerClosed: Bool {
        var byte: UInt8 = 0
        let received = recv(descriptor, &byte, 1, Int32(MSG_DONTWAIT))
        if received == 0 { return true }
        if received < 0 { return !(errno == EAGAIN || errno == EWOULDBLOCK) }
        return false
    }

    /// Everything the server sent, read to its close.
    ///
    /// BOUNDED, never an open-ended block. A listener that answers nothing is
    /// precisely the bug this reads for, and an unbounded `recv` would hang the
    /// test body rather than fail it — the failure `postTimeoutSeconds`
    /// documents, where one wedged body took a whole 375-test run with it.
    ///
    /// The loop runs to EOF rather than taking one `recv`: every response this
    /// listener writes fits in a single delivery today, and a test that assumed
    /// so would start truncating silently the day one did not.
    func readResponse(seconds: Int = 30) -> String {
        String(decoding: readBytes(seconds: seconds), as: UTF8.self)
    }

    /// The same bytes, for an answer that is not text.
    func readBytes(seconds: Int = 30) -> Data {
        var window = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &window,
                   socklen_t(MemoryLayout<timeval>.size))
        var answer = Data()
        var chunk = [UInt8](repeating: 0, count: 1024)
        while true {
            let got = recv(descriptor, &chunk, chunk.count, 0)
            guard got > 0 else { break }
            answer += chunk[0..<got]
        }
        return answer
    }

    func close() { Darwin.close(descriptor) }
}

/// Binds a raw `AF_UNIX` listening socket at `path`, the way a FOREIGN process
/// would: it unlinks whatever is there and takes the path for itself.
///
/// Deliberately NOT a second `UnixSocketIngestListener`. `start()` refuses to
/// steal a live node, so this listener can no longer reproduce the scenario the
/// file documents at the `occupant` call site — a second instance that unlinked
/// and rebound, leaving the first one `.ready` on an unlinked inode and deaf
/// for ever. Another program under the same account is under no such rule.
private final class ForeignListener {
    private let descriptor: Int32

    init?(takingOver path: String) {
        let opened = socket(AF_UNIX, SOCK_STREAM, 0)
        guard opened >= 0 else { return nil }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            Darwin.close(opened)
            return nil
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }

        // `bind` fails with EADDRINUSE on an existing node, so the path has to
        // be cleared first. That unlink is the whole attack.
        Darwin.unlink(path)

        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(opened, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, Darwin.listen(opened, 1) == 0 else {
            Darwin.close(opened)
            return nil
        }
        descriptor = opened
    }

    func close() { Darwin.close(descriptor) }
}

/// Collects what the listener delivered, across the queue boundary.
private final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [HookEvent] = []
    private var mainThread: [Bool] = []

    func record(_ event: HookEvent, onMain: Bool) {
        lock.lock(); defer { lock.unlock() }
        events.append(event)
        mainThread.append(onMain)
    }

    var all: [HookEvent] { lock.lock(); defer { lock.unlock() }; return events }
    var everyDeliveryWasOnMain: Bool {
        lock.lock(); defer { lock.unlock() }
        return !mainThread.isEmpty && mainThread.allSatisfy { $0 }
    }
}

/// How long every wait in this file gets, unless it states its own budget.
///
/// Five seconds was the old value and it was measured to be too short. On this
/// 14-core machine with 56 CPU burners running — roughly the pressure a 3-core
/// CI runner is under — the suite took 153 s where it takes 3.9 s idle, and NINE
/// tests in this file failed purely because a 5 s wait for the bind expired.
///
/// A generous budget is close to free. Every default-budget wait here is for
/// something that MUST happen, so a passing test leaves the loop as soon as the
/// condition holds and never spends the budget. Only an already-failing test
/// pays, and it pays in exchange for naming its real cause. The one wait for a
/// condition that must NEVER hold states its own short budget, and must keep
/// doing so.
///
/// Module-visible rather than file-private, with `pump` and `requireReady`
/// below and `CollectedOrigins` further down. `HookSnippetDelivery_test.swift`
/// drives the same listener and needs the same waits, and a second copy of a
/// budget measured under load is a copy that drifts back to the five seconds
/// this replaced. Nothing outside these two files uses them.
let pumpBudget: TimeInterval = 30

/// Waits until `condition` holds or the deadline passes.
///
/// NEVER on the main thread. That is enforced below rather than merely written
/// here, because the failure it prevents is silent and total.
///
/// Measured in this package, not assumed. Marking any test in this file
/// `@MainActor` makes `Thread.isMainThread` true here. This helper used to turn
/// the run loop over in that case, and inside the `swift test` process that does
/// not drain `DispatchQueue.main` at all: a bare `DispatchQueue.main.async`
/// block enqueued just before the wait never ran, and the listener never
/// reported `.ready`, so the whole budget went by.
///
/// What follows is worse than one slow test. `NWListener` binds on its own
/// internal queue, so the socket node DOES appear — measured at mode 0755,
/// because the handler that tightens it to 0600 is delivered to `.main` and
/// never runs. `curl` then connects into the listen backlog and waits for an
/// answer that cannot come, so the test body never returns and the main thread
/// is held for ever. One such test wedged the entire run: 375 tests started, 318
/// finished, killed after ten minutes with no failure reported.
///
/// The deleted branch is not wrong everywhere — in a plain executable, where the
/// Swift runtime does run a CFRunLoop on the main thread, the same code drains
/// the main queue correctly. That is the point. Its correctness depends on who
/// owns the main thread, which a test cannot know, so the branch is gone and a
/// trap that names the cause stands in its place.
func pump(until condition: () -> Bool, seconds: TimeInterval = pumpBudget) {
    precondition(!Thread.isMainThread, """
        pump() ran on the main thread. Every listener in this file serves on \
        DispatchQueue.main, and waiting here never lets that queue run, so this \
        wait cannot end and the run will wedge. Remove @MainActor from the test \
        that called this.
        """)
    let deadline = Date().addingTimeInterval(seconds)
    while !condition() && Date() < deadline {
        Thread.sleep(forTimeInterval: 0.02)
    }
}

/// What a callback said, in order, and how often it said it off the main thread.
final class Said: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    private var strays = 0

    func add(_ line: String) {
        lock.lock(); defer { lock.unlock() }
        lines.append(line)
        if !Thread.isMainThread { strays += 1 }
    }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return lines }
    var offMain: Int { lock.lock(); defer { lock.unlock() }; return strays }
}

/// Waits for the listener to bind, and SAYS SO when it does not.
///
/// Every test below needs a bound socket before it can measure anything. When
/// the bind did not happen, the old `pump(until: { listener.isReady })` said
/// nothing and the next assertion reported the consequence as if it were the
/// cause. Measured under load, all nine failures in this file read that way:
///
/// - `socket mode is absent` — reads as a permissions defect. The listener had
///   simply not bound.
/// - `an error was expected but none was thrown` — reads as the guard against
///   stealing a live node being gone. The first listener had not bound, so the
///   second one correctly found the path free.
/// - `RawClient(path:) -> nil` — reads as a refused connection. There was no
///   node to connect to.
///
/// The first of those is why this is a `#require` and not an `#expect`. A
/// maintainer triaging `socket mode is absent` hunts a permissions defect that
/// does not exist. A test with no socket has nothing left to say, so it stops
/// here and names the one thing that did go wrong.
func requireReady(_ listener: UnixSocketIngestListener,
                  within seconds: TimeInterval = pumpBudget,
                  sourceLocation: SourceLocation = #_sourceLocation) throws {
    pump(until: { listener.isReady }, seconds: seconds)
    try #require(listener.isReady,
                 """
                 the listener did not bind within \(seconds) s. Nothing below \
                 this line had a socket to measure, so this is a timeout and \
                 not a defect in what the test asserts.
                 """,
                 sourceLocation: sourceLocation)
}

/// Waits for the node at `path` to stop answering, and for its lock to be free.
///
/// `stop()` cancels the `NWListener` asynchronously, so the node keeps accepting
/// for a moment after the call returns. The lock follows later, on the main queue,
/// and until then the next `start()` finds the path taken.
func waitUntilNothingAnswers(at path: String) {
    pump(until: {
        if let client = RawClient(path: path) {
            client.close()
            return false
        }
        let lock = Darwin.open(path + ".lock", O_RDWR | O_CLOEXEC)
        guard lock >= 0 else { return true }
        defer { Darwin.close(lock) }
        guard ownershipTestFlock(lock, LOCK_EX | LOCK_NB) == 0 else { return false }
        return ownershipTestFlock(lock, LOCK_UN) == 0
    })
}

// MARK: - Delivery

@Test func aPostedPayloadArrivesAsADecodedEvent() throws {
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let collected = Collected()
    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }

    try listener.start { _, event in
        collected.record(event, onMain: Thread.isMainThread)
    }
    try requireReady(listener)

    #expect(try post(#"{"hook_event_name":"Stop","session_id":"s1"}"#, to: sandbox.path) == 0)
    pump(until: { !collected.all.isEmpty })

    let event = try #require(collected.all.first)
    #expect(event.hookEventName == "Stop")
    #expect(event.sessionID == "s1")
}

@Test func theHeaderSaysWhichProcessTheHookRanUnder() throws {
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let collected = Collected()
    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    try listener.start { _, event in collected.record(event, onMain: true) }
    defer { listener.stop() }
    try requireReady(listener)

    // The name of a header has no case. A value that names no process costs the
    // process, and the event still counts.
    let headers = ["X-Coffee-Bar-Process: 4242.900000.17", "x-coffee-bar-process: 4242.900000.18",
                   "X-Coffee-Bar-Process: somebody", nil]
    for (index, header) in headers.enumerated() {
        let body = #"{"session_id":"\#(index)","hook_event_name":"Stop"}"#
        #expect(try post(body, to: sandbox.path, header: header) == 0)
    }
    pump(until: { collected.all.count == 4 })
    #expect(collected.all.map(\.sessionID) == ["0", "1", "2", "3"])
    #expect(collected.all.map(\.process) == [
        ProcIdentity(pid: 4242, startedAtSeconds: 900_000, startedAtMicroseconds: 17),
        ProcIdentity(pid: 4242, startedAtSeconds: 900_000, startedAtMicroseconds: 18), nil, nil,
    ])
}

@Test func deliveryHappensOnTheMainThread() throws {
    // Load-bearing, and a runtime TRAP rather than a warning if it breaks.
    // `ServingModel` reaches the main actor from this callback with
    // `MainActor.assumeIsolated`, matching the discipline `startMonitoring`
    // already uses. Delivering from any other queue crashes the app.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let collected = Collected()
    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }
    try listener.start { _, event in
        collected.record(event, onMain: Thread.isMainThread)
    }
    try requireReady(listener)

    #expect(try post(#"{"hook_event_name":"Stop","session_id":"s1"}"#, to: sandbox.path) == 0)
    pump(until: { !collected.all.isEmpty })

    #expect(collected.everyDeliveryWasOnMain)
}

@Test func anUndecodablePayloadDeliversNothingAndDoesNotKillTheListener() throws {
    // Named bug this catches: a decode failure that cancels the listener. One
    // malformed post would then silently stop ingest for the rest of the
    // session, and the panel would keep looking healthy.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let collected = Collected()
    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }
    try listener.start { _, event in
        collected.record(event, onMain: Thread.isMainThread)
    }
    try requireReady(listener)

    _ = try post("not json at all", to: sandbox.path)
    _ = try post(#"{"hook_event_name":"Stop","session_id":"good"}"#, to: sandbox.path)
    pump(until: { !collected.all.isEmpty })

    #expect(collected.all.map(\.sessionID) == ["good"])
}

@Test func aNegativeContentLengthDoesNotTakeTheListenerDown() throws {
    // PE finding B1, end to end. `curl` will not send a negative
    // `Content-Length`, so this is posted raw. Before the framer validated the
    // declared length this trapped inside the receive callback and killed the
    // whole process — which, in the shipped app, releases the power assertion
    // and lets the machine sleep under a running agent.
    //
    // The assertion is not the 400: it is that a REAL post still works
    // afterwards. A dead process cannot answer the second one.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let collected = Collected()
    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }
    try listener.start { _, event in
        collected.record(event, onMain: Thread.isMainThread)
    }
    try requireReady(listener)

    let attacker = try #require(RawClient(path: sandbox.path))
    attacker.transmit("POST /event HTTP/1.1\r\nHost: localhost\r\nContent-Length: -1\r\n\r\n")
    pump(until: { attacker.peerClosed })
    attacker.close()

    #expect(try post(#"{"hook_event_name":"Stop","session_id":"survivor"}"#,
                     to: sandbox.path) == 0)
    pump(until: { !collected.all.isEmpty })
    #expect(collected.all.map(\.sessionID) == ["survivor"])
}

// MARK: - The filesystem is the authenticator

@Test func theSocketIsNotReadableByOtherUsers() throws {
    // Design §4: the filesystem is the authenticator. There is no token, so the
    // mode IS the access control.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }
    try listener.start { _, _ in }
    try requireReady(listener)

    #expect(mode(ofItemAtPath: sandbox.path) == 0o600,
            "socket mode is \(mode(ofItemAtPath: sandbox.path).map { String($0, radix: 8) } ?? "absent")")
}

@Test func theParentDirectoryIsNotTraversableByOtherUsers() throws {
    // Measured, not assumed: a bare bind under umask 022 creates the node at
    // 0755, and the change to 0600 lands only once the listener reports
    // `.ready`. Any local user can connect inside that window. A 0700 parent
    // directory closes it outright, because no other user can reach the node.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }
    try listener.start { _, _ in }
    try requireReady(listener)

    #expect(mode(ofItemAtPath: sandbox.directory.path) == 0o700,
            "parent directory mode is \(mode(ofItemAtPath: sandbox.directory.path).map { String($0, radix: 8) } ?? "absent")")
}

@Test func anExistingParentDirectoryIsTightenedRatherThanLeftOpen() throws {
    // `createDirectory` applies its attributes only when it CREATES the
    // directory. Named bug this catches: a first run under a wider umask, or a
    // directory the user made by hand, leaving the socket reachable by every
    // local account for the life of the install.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    try FileManager.default.createDirectory(
        at: sandbox.directory, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o755])
    #expect(mode(ofItemAtPath: sandbox.directory.path) == 0o755,
            "the directory did not start wide open; this test would prove nothing")

    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }
    try listener.start { _, _ in }
    try requireReady(listener)

    #expect(mode(ofItemAtPath: sandbox.directory.path) == 0o700)
}

// MARK: - Owning the node (PE finding B2)

@Test func stopLeavesTheSocketNodeInPlace() throws {
    // PE finding B2. `stop()` used to unlink the path unconditionally, and
    // measured, the node at that path is not always ours: a second instance had
    // already rebound it, so the orphan's `stop()` deleted the LIVE node of the
    // instance that replaced it. Ingest was then dead while the app looked
    // healthy.
    //
    // Nothing is lost by leaving it. `start()` removes a node nothing answers
    // on, which `aNodeLeftByAStoppedListenerIsReclaimedByTheNextStart` proves.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    try listener.start { _, _ in }
    try requireReady(listener)
    #expect(FileManager.default.fileExists(atPath: sandbox.path))

    listener.stop()
    waitUntilNothingAnswers(at: sandbox.path)

    #expect(FileManager.default.fileExists(atPath: sandbox.path),
            "stop() unlinked the socket node; a live node owned by another instance would go with it")
}

@Test func aSecondListenerRefusesToStealALiveNode() throws {
    // The other half of B2, reproduced end to end before the fix: instance B
    // removed A's node and bound its own. A stayed `.ready` on an unlinked
    // inode and received nothing, forever, with no error at all.
    //
    // The assertion that matters is the last one. A throw would be worth little
    // if the first listener had already been made deaf.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let collected = Collected()

    let first = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { first.stop() }
    try first.start { _, event in collected.record(event, onMain: Thread.isMainThread) }
    try requireReady(first)

    let second = UnixSocketIngestListener(socketPath: sandbox.path)
    #expect(throws: IngestError.alreadyServing(sandbox.path)) {
        try second.start { _, _ in }
    }

    #expect(try post(#"{"hook_event_name":"Stop","session_id":"first"}"#,
                     to: sandbox.path) == 0)
    pump(until: { !collected.all.isEmpty })
    #expect(collected.all.map(\.sessionID) == ["first"],
            "the first listener stopped receiving after the second one started")
}

/// A released listener keeps the socket. Only `cancel()` gives it back.
///
/// This is the check behind the no-cleanup comment in `ServingModel.swift`.
/// That comment used to claim the orphan's own `NWListener` "goes with it when
/// the object does", which is FALSE, and the false claim was the entire stated
/// justification for shipping `ServingModel` with no cleanup path.
///
/// The two halves have to be measured TOGETHER, and that is the whole design of
/// this test. The wrapper really does deallocate. Only the `NWListener` inside
/// it survives. A maintainer who checked the wrapper alone with a weak
/// reference would watch it go away and conclude the comment was right — which
/// is very probably how the false sentence came to be written.
///
/// This test PINS A LEAK. That is deliberate. It characterises behaviour that
/// is intentional today but not desirable: `ServingModel` cannot own the
/// listener's lifetime, because nothing can tell an orphaned model from the
/// live one at release time — see `aModelThatGoesAwayLeavesTheListenerAlone`.
/// If somebody lands a real fix (a self-owned-socket check in `occupant()`, or
/// a cleanup path owned by whoever owns the lifetime), THIS TEST SHOULD GO RED.
/// When it does, update the comment in `ServingModel.swift` in the same commit.
/// Do not silence this test and leave the comment behind.
///
/// Named bug this catches: `deinit { stop() }` on `UnixSocketIngestListener`.
/// The same mutant `aModelThatGoesAwayLeavesTheListenerAlone` kills from the
/// model's side, killed here at the socket instead of at a stub's counter.
@Test func aReleasedListenerNoLongerOwnsTheSocket() throws {
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    try sandbox.makeDirectory()

    weak var observed: UnixSocketIngestListener?

    do {
        let listener = UnixSocketIngestListener(socketPath: sandbox.path)
        try listener.start { _, _ in }
        try requireReady(listener)
        // Precondition, not the point: the socket really was bound, so what the
        // assertions below measure is a RELEASE and not a failed bind.
        let bound = try #require(
            RawClient(path: sandbox.path),
            "the listener never accepted a connection, so nothing below measures a release")
        bound.close()
        observed = listener
    }

    // ASSERTION A — bullet 1. The wrapper DOES go away.
    pump(until: { observed == nil })
    #expect(observed == nil,
            "the UnixSocketIngestListener itself outlived its last owner, which is not what was measured")

    // ASSERTION B — bullet 2, and the load-bearing one. The NWListener does NOT.
    // Closed rather than dropped: every probe in this file gives its descriptor
    // back, and a leaked one would sit in the listen backlog of a listener no
    // object owns any more.
    let leaked = RawClient(path: sandbox.path)
    #expect(leaked != nil,
            "the socket stopped accepting once its owner was released — the comment in ServingModel.swift is now wrong and must be corrected with this test")
    leaked?.close()

    // ASSERTION C — bullet 2's second half. The leaked socket is not merely
    // bound: it accepts a real hook post and drops it, so an external prober
    // calls ingest healthy while every event is lost. The drop is what
    // `newConnectionHandler`'s `guard let self else { connection.cancel() }`
    // produces once the wrapper has gone.
    //
    // The subject is "accepted, THEN dropped" — not one particular curl code.
    // Two codes describe that one behaviour, and which arrives depends on where
    // the cancel lands relative to curl's write, which is timing- and therefore
    // load-dependent:
    //
    //   52 = empty reply from server     (dropped after the request went out)
    //   55 = failed sending network data (dropped while it was still going out)
    //
    // 52 is what this measured locally and all it used to accept; CI returned
    // 55 under load and reddened on a behaviour that had not changed.
    //
    // The set stays EXACTLY {52, 55}, because the discrimination is the whole
    // point of the assertion:
    //   0 = the post was DELIVERED, so the socket is not leaking events at all
    //       and assertion B proved nothing — must still fail;
    //   7 = connection refused, so nothing was bound — must still fail. That is
    //       the case ASSERTION D controls for, and D reads
    //       `RawClient(path:) == nil` rather than a curl code, so widening here
    //       does not collide with it.
    // Measured against all four codes: {52, 55} pass, 0 and 7 fail.
    let acceptedThenDropped: Set<Int32> = [52, 55]
    let exit = try post(#"{"hook_event_name":"PreToolUse","session_id":"s1"}"#,
                        to: sandbox.path)
    #expect(acceptedThenDropped.contains(exit),
            "a post to the leaked socket returned \(exit), not one of the measured \(acceptedThenDropped.sorted()) (accepted, then dropped)")

    // ASSERTION D — bullet 3, and the control. Without it, a machine where
    // nothing at that path ever refuses would pass A and B for the wrong
    // reason. Same class, same path shape, stopped explicitly instead of
    // dropped.
    let control = SocketSandbox()
    defer { control.remove() }
    try control.makeDirectory()

    let stopped = UnixSocketIngestListener(socketPath: control.path)
    try stopped.start { _, _ in }
    try requireReady(stopped)
    let answering = try #require(RawClient(path: control.path), "the control never bound")
    answering.close()

    stopped.stop()
    waitUntilNothingAnswers(at: control.path)
    #expect(RawClient(path: control.path) == nil,
            "stop() did not give the socket back, so this test cannot tell release from cancel and proves nothing")
}

@Test func aNodeLeftByAStoppedListenerIsReclaimedByTheNextStart() throws {
    // Because `stop()` no longer unlinks, the connect probe has to tell a dead
    // node from a live one. Named bug this catches: a probe that reads mere
    // EXISTENCE as ownership, which would leave ingest permanently refusing to
    // start after the first ordinary quit.
    //
    // Measured on macOS: connecting to a bound node whose owner has gone gives
    // ECONNREFUSED, and a live one connects.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }

    let first = UnixSocketIngestListener(socketPath: sandbox.path)
    try first.start { _, _ in }
    try requireReady(first)
    first.stop()
    waitUntilNothingAnswers(at: sandbox.path)
    #expect(FileManager.default.fileExists(atPath: sandbox.path),
            "no node was left behind; the reclaim below would prove nothing")

    let collected = Collected()
    let second = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { second.stop() }
    // `stop()` gives back the socket first and the lock a moment later, on the main queue.
    // The app meets that when it reopens a listener at once, and starts it again.
    var refusal: (any Error)?
    pump(until: {
        do {
            try second.start { _, event in collected.record(event, onMain: Thread.isMainThread) }
            refusal = nil
        } catch { refusal = error }
        return refusal == nil
    })
    if let refusal { throw refusal }
    try requireReady(second)

    #expect(try post(#"{"hook_event_name":"Stop","session_id":"second"}"#,
                     to: sandbox.path) == 0)
    pump(until: { !collected.all.isEmpty })
    #expect(collected.all.map(\.sessionID) == ["second"])
}

/// Leaves a socket node at `path` that refuses connections and that no lock
/// file names, which is what v0.3.1 leaves behind on every quit.
private func leaveAnOlderVersionsSocket(at path: String) throws {
    let older = try #require(ForeignListener(takingOver: path), "could not bind the older socket")
    older.close()
    // Another check may be starting `curl`, and a process being spawned holds a
    // copy of every descriptor for a moment.
    waitUntilNothingAnswers(at: path)
    #expect(FileManager.default.fileExists(atPath: path),
            "no node was left behind, so there is nothing to take over")
    #expect(RawClient(path: path) == nil, "the node still answers, so it is not stale")
}

/// Starts a listener on `path` and proves it with one delivered event.
private func expectIngestWorks(at path: String) throws {
    let collected = Collected()
    let listener = UnixSocketIngestListener(socketPath: path)
    defer { listener.stop() }
    try listener.start { _, event in collected.record(event, onMain: Thread.isMainThread) }
    try requireReady(listener)
    #expect(try post(#"{"hook_event_name":"Stop","session_id":"upgraded"}"#, to: path) == 0)
    pump(until: { !collected.all.isEmpty })
    #expect(collected.all.map(\.sessionID) == ["upgraded"])
}

@Test func aSocketLeftByAnOlderVersionIsTakenOver() throws {
    // v0.3.1 writes no lock file, so nothing names its node. Named bug this
    // catches: reading "not recorded" as "somebody else is serving", which
    // left ingest dead on every launch after an upgrade while the panel told
    // the user to quit a second copy that did not exist (audit R1).
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    try sandbox.makeDirectory()
    try leaveAnOlderVersionsSocket(at: sandbox.path)

    try expectIngestWorks(at: sandbox.path)
}

@Test func aSocketLeftAfterADowngradeIsTakenOver() throws {
    // This version runs, then v0.3.1, then this version again. The lock file
    // exists and names the FIRST node, so a rule that takes over only when no
    // owner was recorded still locks this user out.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    try expectIngestWorks(at: sandbox.path)
    waitUntilNothingAnswers(at: sandbox.path)
    #expect(FileManager.default.fileExists(atPath: sandbox.path + ".lock"),
            "no lock file, so this repeats the test above")
    try leaveAnOlderVersionsSocket(at: sandbox.path)

    try expectIngestWorks(at: sandbox.path)
}

@Test func aStaleSocketFileDoesNotStopTheNextStart() throws {
    // The app is force-quit and something is left at the path. Named bug this
    // catches: a bind that fails on the leftover file, so ingest never comes
    // back until the user deletes a file they do not know about.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    try sandbox.makeDirectory()
    FileManager.default.createFile(atPath: sandbox.path, contents: Data("stale".utf8))
    #expect(FileManager.default.fileExists(atPath: sandbox.path))

    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }
    try listener.start { _, _ in }
    try requireReady(listener)

    #expect(mode(ofItemAtPath: sandbox.path) == 0o600)
}

@Test func aDirectoryAtTheSocketPathIsRefusedRatherThanDeleted() throws {
    // `start()` clears what it finds at the socket path. Measured: connecting to
    // a DIRECTORY gives ENOTSOCK — the same errno a leftover regular file gives
    // — so a directory would reach `removeItem`, and `removeItem` on a directory
    // takes everything under it.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    try FileManager.default.createDirectory(atPath: sandbox.path,
                                            withIntermediateDirectories: true)
    let witness = (sandbox.path as NSString).appendingPathComponent("keep.txt")
    FileManager.default.createFile(atPath: witness, contents: Data("keep".utf8))

    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }
    #expect(throws: IngestError.socketPathBlocked(sandbox.path)) {
        try listener.start { _, _ in }
    }
    #expect(FileManager.default.fileExists(atPath: witness),
            "start() deleted a directory it found at the socket path")
}

// MARK: - A symlink at the socket path (audit finding I2)

@Test func aDanglingSymlinkAtTheSocketPathDoesNotRelocateTheLiveSocket() throws {
    // Audit finding I2, measured deterministically over three runs of three.
    // `fileExists` FOLLOWS a symlink, so a DANGLING one reads as nothing at
    // all: the directory branch was skipped, `connect` gave ENOENT, and the
    // probe answered `.absent`. `.absent` removes nothing, so `NWListener`
    // bound THROUGH the link and the live socket was created at the link's
    // TARGET. Every POST was then served from there, and `isReady` said yes.
    //
    // The harm is the loss of defence in depth, not a wide standing hole. The
    // 0755 bind window is NOT created by the link: a control with no link shows
    // the same two modes, and the window measured 0.2 ms. What the link does is
    // move that known window OUT of the 0700 directory that closes it.
    //
    // `theParentDirectoryIsNotTraversableByOtherUsers` cannot catch this. It
    // measures the CONFIGURED parent, which stays 0700 while the socket lives
    // somewhere else entirely.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    try sandbox.makeDirectory()
    let target = RelocationTarget()
    defer { target.remove() }
    try target.makeDirectory()

    try FileManager.default.createSymbolicLink(atPath: sandbox.path,
                                               withDestinationPath: target.path)
    #expect(!FileManager.default.fileExists(atPath: target.path),
            "the link is not dangling; this test would measure a different case")

    let collected = Collected()
    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }
    try listener.start { _, event in collected.record(event, onMain: Thread.isMainThread) }
    try requireReady(listener)

    #expect(!FileManager.default.fileExists(atPath: target.path),
            "the live socket was created at the link's target, outside the 0700 directory")
    #expect(fileType(ofItemAtPath: sandbox.path) == .typeSocket,
            "the configured path is \(fileType(ofItemAtPath: sandbox.path)?.rawValue ?? "absent"), not a socket")

    // The recovery has to be complete, not merely safe. A fix that refused to
    // start would also keep the socket out of the target directory.
    #expect(try post(#"{"hook_event_name":"Stop","session_id":"here"}"#,
                     to: sandbox.path) == 0)
    pump(until: { !collected.all.isEmpty })
    #expect(collected.all.map(\.sessionID) == ["here"])
}

@Test func aDanglingSymlinkThatCannotBeRemovedIsRefusedRatherThanFollowed() throws {
    // `removeItem` is called as `try?`, so its error is dropped. That is right
    // — the node may legitimately have gone by itself between the probe and the
    // delete — but it means the RETURN says nothing about what is at the path.
    //
    // Named bug this catches: the delete fails, nothing notices, and the bind
    // goes THROUGH the surviving link. That is the relocation of finding I2
    // again, reached by a different route. `UF_IMMUTABLE` is a USER flag: any
    // process running as this account can set it on its own link, and no
    // special privilege is needed.
    //
    // Refusing is the only honest answer here. Recovery is what makes `.stale`
    // the right classification for a dangling link, and when the recovery
    // cannot happen there is nothing left to prefer it for.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    try sandbox.makeDirectory()
    let target = RelocationTarget()
    defer { target.remove() }
    try target.makeDirectory()

    try FileManager.default.createSymbolicLink(atPath: sandbox.path,
                                               withDestinationPath: target.path)
    // Registered AFTER the directory cleanups, so it runs BEFORE them: an
    // immutable link cannot be deleted, and the sandbox would outlive the run.
    defer { lchflags(sandbox.path, 0) }
    #expect(lchflags(sandbox.path, UInt32(UF_IMMUTABLE)) == 0,
            "lchflags failed, errno \(errno); this test would prove nothing")

    // The flag has to really stop the delete on this machine. Without this the
    // refusal below could not be told apart from `lchflags` doing nothing.
    try? FileManager.default.removeItem(atPath: sandbox.path)
    #expect(fileType(ofItemAtPath: sandbox.path) == .typeSymbolicLink,
            "UF_IMMUTABLE did not stop the delete; this test would prove nothing")

    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }
    #expect(throws: IngestError.socketPathBlocked(sandbox.path)) {
        try listener.start { _, _ in }
    }

    // A short budget of its own, because this condition must NEVER hold.
    // `start()` returning is not the bind: `NWListener` binds asynchronously,
    // so reading the far end straight away would pass before a relocation had
    // had time to appear, and the assertion would measure nothing.
    pump(until: { FileManager.default.fileExists(atPath: target.path) }, seconds: 2)
    #expect(!FileManager.default.fileExists(atPath: target.path),
            "the bind went through the link that survived the delete")
}

@Test func aSymlinkToAnUnservedSocketIsRefused() throws {
    // A dead socket and a live legacy listener with a full backlog both give
    // ECONNREFUSED. The link must remain when ownership is ambiguous.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let target = RelocationTarget()
    defer { target.remove() }
    try target.makeDirectory()

    // An unserved socket node. `stop()` leaves one behind on purpose.
    let dead = UnixSocketIngestListener(socketPath: target.path)
    try dead.start { _, _ in }
    try requireReady(dead)
    dead.stop()
    waitUntilNothingAnswers(at: target.path)
    #expect(fileType(ofItemAtPath: target.path) == .typeSocket,
            "no unserved socket node was left; this test would measure a different case")

    try sandbox.makeDirectory()
    try FileManager.default.createSymbolicLink(atPath: sandbox.path,
                                               withDestinationPath: target.path)

    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }
    #expect(throws: IngestError.alreadyServing(sandbox.path)) { try listener.start { _, _ in } }
    #expect(fileType(ofItemAtPath: sandbox.path) == .typeSymbolicLink)
    #expect(FileManager.default.fileExists(atPath: target.path),
            "removeItem followed the link and deleted the node at the far end")
}

@Test func aSymlinkToARegularFileIsClearedRatherThanFollowed() throws {
    // The second already-correct case. ENOTSOCK through the link, so `.stale`,
    // and again `removeItem` takes the link. The file at the far end surviving
    // is what proves the link was not followed.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let target = RelocationTarget()
    defer { target.remove() }
    try target.makeDirectory()
    FileManager.default.createFile(atPath: target.path, contents: Data("keep".utf8))

    try sandbox.makeDirectory()
    try FileManager.default.createSymbolicLink(atPath: sandbox.path,
                                               withDestinationPath: target.path)

    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }
    try listener.start { _, _ in }
    try requireReady(listener)

    #expect(fileType(ofItemAtPath: sandbox.path) == .typeSocket,
            "the configured path is \(fileType(ofItemAtPath: sandbox.path)?.rawValue ?? "absent"), not a socket")
    #expect(FileManager.default.contents(atPath: target.path) == Data("keep".utf8),
            "removeItem followed the link and deleted the file at the far end")
}

@Test func aSymlinkToADirectoryAtTheSocketPathIsRefusedRatherThanDeleted() throws {
    // The third already-correct case. `fileExists` FOLLOWS the link and reports
    // a directory, so the probe says `.blocked` and `start()` throws.
    //
    // Named bug this catches: a fix for the dangling case placed BEFORE the
    // directory branch, which would send a link to a directory to `removeItem`.
    // The link itself would go, and on the next run the same path would be a
    // plain directory the existing guard already refuses — but the app would
    // have silently thrown away the user's link either way.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let target = RelocationTarget()
    defer { target.remove() }
    try target.makeDirectory()
    let witness = target.directory.appending(path: "keep.txt").path
    FileManager.default.createFile(atPath: witness, contents: Data("keep".utf8))

    try sandbox.makeDirectory()
    try FileManager.default.createSymbolicLink(atPath: sandbox.path,
                                               withDestinationPath: target.directory.path)

    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }
    #expect(throws: IngestError.socketPathBlocked(sandbox.path)) {
        try listener.start { _, _ in }
    }
    #expect(FileManager.default.fileExists(atPath: witness),
            "start() reached a directory through the link and deleted what was under it")
    #expect(fileType(ofItemAtPath: sandbox.path) == .typeSymbolicLink,
            "start() deleted the link it refused to follow")
}

// MARK: - isReady answers for now (audit finding I3)

@Test func isReadyIsFalseOnceTheSocketNodeIsGone() throws {
    // Audit finding I3. `ready` is written at exactly three sites — the
    // initialiser, the `.ready` state, and `stop()` — so `stop()` was the only
    // thing that ever cleared it, and a vanished node left it true.
    //
    // Named bug this catches: the user deletes the node, `curl` fails at exit
    // 7, every agent event is lost, and the panel reports NO problem, because
    // `ServingModel` sets `ingestListening = listener.isReady` and
    // `ingestAdvisory` then returns nil.
    //
    // Deleting it by hand is a plausible act, not a contrived one: `stop()`
    // deliberately leaves stale nodes behind, so tidying one up is exactly what
    // the app's own behaviour invites.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }
    try listener.start { _, _ in }
    try requireReady(listener)

    try FileManager.default.removeItem(atPath: sandbox.path)

    // Measured rather than assumed, and measured FIRST: if a post still
    // succeeded, the answer below would be about nothing.
    #expect(try post(#"{"hook_event_name":"Stop","session_id":"lost"}"#,
                     to: sandbox.path) != 0,
            "the node was still being served; this test would measure a different case")
    #expect(!listener.isReady,
            "isReady answered for a past start(); nothing can post and the panel shows no problem")
}

@Test func isReadyIsFalseWhenTheSocketPathHoldsSomethingThatIsNotASocket() throws {
    // The node can be REPLACED as well as removed, and the replacement is what
    // separates two candidate fixes. Named bug this catches: an `isReady` that
    // asks only whether SOMETHING exists at the path. A regular file answers
    // that question yes while no connection can be made through it.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }
    try listener.start { _, _ in }
    try requireReady(listener)

    try FileManager.default.removeItem(atPath: sandbox.path)
    FileManager.default.createFile(atPath: sandbox.path, contents: Data("not a socket".utf8))
    #expect(FileManager.default.fileExists(atPath: sandbox.path),
            "nothing took the path; this test would measure the removal case instead")

    #expect(try post(#"{"hook_event_name":"Stop","session_id":"lost"}"#,
                     to: sandbox.path) != 0,
            "the path was still being served; this test would measure a different case")
    #expect(!listener.isReady,
            "isReady treats any node at the path as proof of serving")
}

@Test func isReadyIsFalseAfterAnotherProgramTakesThePath() throws {
    // The most documented I3 case in this file, and the one a type check cannot
    // see. The comment at the `occupant` call site records it as measured: a
    // second binder unlinks the node and binds its own, and this listener stays
    // `.ready` on an unlinked inode, deaf for ever and with no error to report.
    //
    // A socket IS at the path afterwards, and it answers connections, so
    // "something of the right type is there" says healthy. Only the identity of
    // the node can tell the two apart.
    //
    // Named bug this catches: the panel reports serving while every event goes
    // to somebody else's socket.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }
    try listener.start { _, _ in }
    try requireReady(listener)

    let foreign = try #require(ForeignListener(takingOver: sandbox.path),
                               "the path could not be taken over; nothing below would be measured")
    defer { foreign.close() }

    // Both preconditions matter. The first proves a real socket node is at the
    // path, and the second proves it ANSWERS — so no probe of any kind, not
    // even a connection attempt, could report this path as dead.
    #expect(fileType(ofItemAtPath: sandbox.path) == .typeSocket,
            "the path holds \(fileType(ofItemAtPath: sandbox.path)?.rawValue ?? "nothing"), not a socket")
    let probe = try #require(RawClient(path: sandbox.path),
                             "the node at the path refuses connections; this is a different case")
    probe.close()

    #expect(!listener.isReady,
            "isReady reports serving while the node at the path belongs to another program")
}

@Test func isReadyIsFalseWhenASymlinkTakesThePathToOurOwnSocket() throws {
    // The guard for `lstat` over `stat` inside `isReady`, which nothing else
    // measures. Every other case reads the same through either call: a removed
    // node is absent both ways, and a regular file is the wrong type both ways.
    //
    // This case separates them. The live socket node is MOVED and a link is put
    // in its place, so the path still resolves to the very same inode. `stat`
    // follows the link and reports this listener's own socket, identity and
    // all. `lstat` sees the link.
    //
    // False is the right answer even though the socket still serves through the
    // link. The node has left the 0700 directory, which is the whole access
    // control of design §4. Answering true would report a security property the
    // app no longer has.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let target = RelocationTarget()
    defer { target.remove() }
    try target.makeDirectory()

    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }
    try listener.start { _, _ in }
    try requireReady(listener)

    try FileManager.default.moveItem(atPath: sandbox.path, toPath: target.path)
    try FileManager.default.createSymbolicLink(atPath: sandbox.path,
                                               withDestinationPath: target.path)
    #expect(fileType(ofItemAtPath: target.path) == .typeSocket,
            "the socket node did not move; this test would measure a different case")

    #expect(!listener.isReady,
            "isReady followed the link and answered for a node that is no longer at the path")
}

@Test func startingAListenerThatIsAlreadyServingThrows() throws {
    // The same-instance case. Named bug this catches: a second `start()` that
    // silently does nothing and leaves the caller's NEW handler unwired, so
    // events keep going to a closure the caller has already replaced.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }
    try listener.start { _, _ in }
    try requireReady(listener)

    #expect(throws: IngestError.alreadyServing(sandbox.path)) {
        try listener.start { _, _ in }
    }
}

// MARK: - Bounded connections (PE finding M1)

@Test func aHalfOpenConnectionIsClosedOnceTheIdleTimeoutPasses() throws {
    // Named bug this catches: a connection that opens, sends half a header and
    // then says nothing, parking a slot forever. The receive loop ends only on a
    // complete frame, on `isComplete`, or on an error, and a silent peer
    // produces none of the three.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let listener = UnixSocketIngestListener(socketPath: sandbox.path,
                                            idleTimeout: 0.5)
    defer { listener.stop() }
    try listener.start { _, _ in }
    try requireReady(listener)

    let client = try #require(RawClient(path: sandbox.path))
    defer { client.close() }
    client.transmit("POST /event HTTP/1.1\r\nHost: localhost\r\n")

    pump(until: { client.peerClosed })
    #expect(client.peerClosed, "the listener parked a half-open connection forever")
}

@Test func aConnectionOverTheCapIsRefusedAndTheOnesUnderItSurvive() throws {
    // The cap is per-listener, not per-connection: `HTTPRequestFramer`'s 64 KiB
    // bounds ONE request, and nothing bounded how many could be in flight.
    //
    // The idle timeout is set long on purpose, so the only thing that can close
    // the third connection is the cap.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let listener = UnixSocketIngestListener(socketPath: sandbox.path,
                                            idleTimeout: 60,
                                            maximumConnections: 2)
    defer { listener.stop() }
    try listener.start { _, _ in }
    try requireReady(listener)

    var parked: [RawClient] = []
    defer { parked.forEach { $0.close() } }
    for _ in 0..<2 {
        let client = try #require(RawClient(path: sandbox.path))
        client.transmit("POST /event HTTP/1.1\r\nHost: localhost\r\n")
        parked.append(client)
    }
    // Both must be ADMITTED before the third arrives, or this measures a race
    // rather than the cap.
    //
    // Commit `d6dafb2` raised the budget for `extra.peerClosed` below to 30 s
    // because a loaded 3-core runner could not close a connection inside 5 s.
    // This wait sits EARLIER in the same test and had kept the 5 s default, so
    // on that same runner it expired first and masked the fix outright.
    //
    // A `#require`, because the assertions below are only about the cap once
    // this holds. The message has to separate the two readings: a cap of 2
    // cannot refuse the FIRST two connections, so a count under 2 here is the
    // runner being slow and never the cap being wrong.
    let admitBudget: TimeInterval = 30
    pump(until: { listener.activeConnectionCount == 2 }, seconds: admitBudget)
    try #require(listener.activeConnectionCount == 2,
                 """
                 only \(listener.activeConnectionCount) of 2 connections were \
                 admitted within \(admitBudget) s. The cap is not implicated — \
                 a cap of 2 admits the first two — so this is a slow runner, \
                 and the refusal measured below would have been a race.
                 """)

    let extra = try #require(RawClient(path: sandbox.path))
    defer { extra.close() }
    extra.transmit("POST /event HTTP/1.1\r\nHost: localhost\r\n")

    // `peerClosed` is a CLIENT-side observation of a close that has to cross
    // Network.framework's async cancellation and then the socket. On this
    // 14-core machine it lands in milliseconds; on the 3-core GitHub runner,
    // under the full suite in parallel, it exceeded the 5s default and made
    // this the only flaky test in the suite — 3 of 5 consecutive CI runs.
    //
    // Raising the budget alone would be guessing. The PRIMARY assertion is now
    // the server's own counter, which needs no propagation at all: the cap's
    // contract is that a third connection is never ADMITTED, and that is
    // decided inside the listener. The client-side close keeps its own check
    // with a budget generous enough for a loaded runner, so a cap that stops
    // closing the refused connection still fails.
    pump(until: { listener.activeConnectionCount > 2 }, seconds: 1)
    #expect(listener.activeConnectionCount == 2,
            "a connection over the cap was ADMITTED: count reached \(listener.activeConnectionCount)")

    pump(until: { extra.peerClosed }, seconds: 30)
    #expect(extra.peerClosed, "a connection over the cap was served anyway")
    #expect(parked.allSatisfy { !$0.peerClosed },
            "the cap closed a connection that was under it")
}

@Test func aServedRequestGivesItsConnectionSlotBack() throws {
    // Named bug this catches: a slot taken and never returned. The cap would
    // then be a countdown — ingest works for exactly `maximumConnections` posts
    // and is silently dead afterwards, with the panel still reporting healthy.
    // Three posts through a cap of two is the smallest case that shows it.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let collected = Collected()
    let listener = UnixSocketIngestListener(socketPath: sandbox.path,
                                            maximumConnections: 2)
    defer { listener.stop() }
    try listener.start { _, event in collected.record(event, onMain: Thread.isMainThread) }
    try requireReady(listener)

    for index in 0..<3 {
        #expect(try post(#"{"hook_event_name":"Stop","session_id":"s\#(index)"}"#,
                         to: sandbox.path) == 0, "post \(index) was refused")
        pump(until: { collected.all.count == index + 1 })
    }

    #expect(collected.all.map(\.sessionID) == ["s0", "s1", "s2"])
    pump(until: { listener.activeConnectionCount == 0 })
    #expect(listener.activeConnectionCount == 0)
}

// MARK: - The buffered payload is released (audit finding B3)

@Test func everyServedRequestReleasesTheStateHoldingItsRawBytes() throws {
    // Named bug this catches: `finish()` cancels the idle timer and leaves
    // `state.timeout` still pointing at the work item. That item's block
    // captures `state` STRONGLY, so `state -> timeout -> block -> state` is an
    // island nothing can reach and nothing ever frees. `cancel()` does not
    // release a work item's captures, so cancelling alone does not break it.
    //
    // Why it is a PRIVACY defect and not merely untidy: every `ConnectionState`
    // owns a framer, and the framer keeps the whole raw POST in a stored
    // property. A state object that outlives its connection therefore pins the
    // assistant reply text and the conversation-transcript path in memory for
    // the life of the process. Design §7 forbids that outright. The audit
    // measured 0 of 2200 states freed and 6,405,780 bytes retained.
    //
    // THE SETTLE WINDOW MUST EXCEED THE IDLE TIMEOUT, or this test proves
    // NOTHING. A pending `asyncAfter` holds its work item until the deadline in
    // the FIXED code too, so an observation taken before the deadline sees a
    // live state in BOTH arms. This exact confound produced a wrong result
    // during the audit: a 100 s deadline reported the fixed tree as leaking.
    // The injected timeout here is 1 s and the window below is 8 s.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let collected = Collected()
    let listener = UnixSocketIngestListener(socketPath: sandbox.path,
                                            idleTimeout: 1)
    defer { listener.stop() }
    try listener.start { _, event in collected.record(event, onMain: Thread.isMainThread) }
    try requireReady(listener)

    let posts = 5
    for index in 0..<posts {
        let json = #"{"hook_event_name":"Stop","session_id":"s\#(index)","transcript_path":"/tmp/t.jsonl","last_assistant_message":"reply text that must not stay resident"}"#
        #expect(try post(json, to: sandbox.path) == 0, "post \(index) was refused")
    }
    pump(until: { collected.all.count == posts })
    #expect(collected.all.count == posts)

    // Without this the assertion below passes trivially whenever the posts did
    // not reach the listener at all: nothing built, so nothing alive.
    #expect(listener.connectionCensus.createdCount == posts,
            "the listener built \(listener.connectionCensus.createdCount) states for \(posts) posts; the leak assertion would be vacuous")

    pump(until: { listener.connectionCensus.liveCount == 0 }, seconds: 8)
    #expect(listener.connectionCensus.liveCount == 0,
            "\(listener.connectionCensus.liveCount) of \(posts) ConnectionState objects were never freed; each still holds the raw POST bytes")
}

// MARK: - Reassembly across receives

@Test func aBodyLargerThanTheReceiveChunkIsReassembled() throws {
    // `receiveChunkBytes` (64 KiB) is deliberately NOT `maximumBytes` (1 MiB),
    // and until now nothing exercised the gap between them. Named bug this
    // catches: a receive loop that treats ONE delivery as ONE request. A body
    // over the chunk size would then never frame — it would sit on `needMore`
    // until the idle timeout closed it — and the traffic lost is exactly the
    // traffic the cap was raised to admit: a reply carrying a large code block.
    //
    // The body is 256 KiB, four times the receive chunk and a quarter of the
    // request cap, so it can neither arrive in one receive nor be refused.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let collected = Collected()
    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }
    try listener.start { _, event in collected.record(event, onMain: Thread.isMainThread) }
    try requireReady(listener)

    let filler = String(repeating: "x", count: 262_144)
    let json = #"{"hook_event_name":"Stop","session_id":"reassembled","last_assistant_message":"\#(filler)"}"#
    // Pinned to the two literals this test sits between. A future edit that
    // moves either bound past the body size makes the test vacuous silently.
    #expect(json.utf8.count > 65_536,
            "the body is \(json.utf8.count) bytes and never crosses the 64 KiB receive chunk")
    #expect(json.utf8.count < 1_048_576,
            "the body is \(json.utf8.count) bytes and exceeds the 1 MiB request cap")

    let payload = sandbox.directory.appending(path: "large.json").path
    try json.write(toFile: payload, atomically: true, encoding: .utf8)

    #expect(try post(contentsOfFile: payload, to: sandbox.path) == 0,
            "a request spanning several receives was refused")
    pump(until: { !collected.all.isEmpty })

    let event = try #require(collected.all.first)
    #expect(event.sessionID == "reassembled")
    #expect(collected.all.count == 1,
            "a request spanning several receives was delivered \(collected.all.count) times")
}

// MARK: - The declared surface

@Test func anOverLongSocketPathIsRefusedWithANamedError() throws {
    // `sun_path` is 104 bytes. Named bug this catches: an obscure bind failure
    // on a machine with a long user name, which would look like "ingest just
    // does not work here" with no way to tell why.
    let long = "/tmp/" + String(repeating: "a", count: 120) + ".sock"
    let listener = UnixSocketIngestListener(socketPath: long)
    #expect(throws: IngestError.socketPathTooLong(long.utf8.count)) {
        try listener.start { _, _ in }
    }
}

@Test func theDefaultSocketPathIsUnderApplicationSupport() {
    // Design §4 fixes the location. Pinned to the literal suffix, not rebuilt
    // from the implementation's own components.
    let path = UnixSocketIngestListener.defaultSocketPath
    #expect(path.hasSuffix("/Library/Application Support/coffee-bar/ingest.sock"))
    #expect(path.utf8.count < 104, "the default path overflows sun_path")
}

@Test func theShippedConnectionLimitsArePinned() {
    // Both are judgement calls and both are safety-relevant: the idle timeout is
    // what stops a half-open connection parking forever, and the cap bounds how
    // many can park at once. Pinned so that changing either is deliberate.
    #expect(UnixSocketIngestListener.defaultIdleTimeout == 10)
    #expect(UnixSocketIngestListener.defaultMaximumConnections == 32)
}

// MARK: - The declared origin, end to end over a real socket

// Unit tests prove the seam. These prove the WIRE: a real `curl`, a real unix
// socket, and the real recorded payloads, because the endpoint that carries the
// origin lives in the request line and no unit test of `SessionHub` can see it.

/// Records the origin alongside the event, which `Collected` does not.
///
/// Module-visible for `HookSnippetDelivery_test.swift`, which asserts the
/// origin of every event the pasted snippet delivers.
final class CollectedOrigins: @unchecked Sendable {
    private let lock = NSLock()
    private var pairs: [(AgentTool, HookEvent)] = []

    func record(_ tool: AgentTool, _ event: HookEvent) {
        lock.lock(); defer { lock.unlock() }
        pairs.append((tool, event))
    }

    var all: [(AgentTool, HookEvent)] { lock.lock(); defer { lock.unlock() }; return pairs }
    var count: Int { lock.lock(); defer { lock.unlock() }; return pairs.count }
}

/// Posts to a NAMED endpoint. `post(_:to:)` always uses the legacy one.
@discardableResult
private func post(_ json: String, to socketPath: String, endpoint: String) throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
    process.arguments = ["--silent", "--show-error", "--fail",
                         "--max-time", postTimeoutSeconds,
                         "--unix-socket", socketPath,
                         "-X", "POST",
                         "-H", "Content-Type: application/json",
                         "--data", json,
                         "http://localhost\(endpoint)"]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    return process.terminationStatus
}

/// A recorded payload, read from the corpus rather than written here.
private func fixture(_ corpus: String, _ name: String) throws -> String {
    let url = URL(fileURLWithPath: #filePath)      // …/Tests/CoffeeBarIngestTests/…
        .deletingLastPathComponent()               // …/Tests/CoffeeBarIngestTests
        .deletingLastPathComponent()               // …/Tests
        .appending(path: "Fixtures/\(corpus)/\(name)")
    return try String(contentsOf: url, encoding: .utf8)
}

@Test func theLegacyEndpointStillDeliversAsClaudeCode() throws {
    // Backwards compatibility, proved rather than asserted. Every hook already
    // pasted into a settings file posts here, and an upgrade must not retag or
    // refuse them.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let collected = CollectedOrigins()
    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }

    try listener.start { tool, event in collected.record(tool, event) }
    try requireReady(listener)

    #expect(try post(try fixture("claude-hooks", "stop.json"),
                     to: sandbox.path, endpoint: "/event") == 0)
    pump(until: { collected.count > 0 })

    let (tool, event) = try #require(collected.all.first)
    #expect(tool == .claudeCode)
    #expect(event.hookEventName == "Stop")
}

@Test func aCodexPayloadPostedToTheCodexEndpointArrivesAsCodex() throws {
    // The whole point of the endpoint. This payload is byte-for-byte the shape
    // Claude Code sends, so nothing but the path it arrived on can tell them
    // apart.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let collected = CollectedOrigins()
    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }

    try listener.start { tool, event in collected.record(tool, event) }
    try requireReady(listener)

    #expect(try post(try fixture("codex-hooks", "user-prompt-submit.json"),
                     to: sandbox.path, endpoint: "/event/codex") == 0)
    pump(until: { collected.count > 0 })

    let (tool, event) = try #require(collected.all.first)
    #expect(tool == .codex)
    #expect(event.hookEventName == "UserPromptSubmit")
}

@Test func aCursorPayloadWithNoSessionIDArrivesThroughItsOwnEndpoint() throws {
    // The end-to-end proof that Cursor's second decoder is wired, not merely
    // written. `after-file-edit.json` carries NO `session_id`, so the shared
    // decoder throws on it. If the listener were still using that decoder this
    // would return 22 and deliver nothing.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let collected = CollectedOrigins()
    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }

    try listener.start { tool, event in collected.record(tool, event) }
    try requireReady(listener)

    let payload = try fixture("cursor-hooks", "after-file-edit.json")
    #expect(!payload.contains("\"session_id\""),
            "the fixture now carries session_id; this no longer proves the second decoder is used")

    #expect(try post(payload, to: sandbox.path, endpoint: "/event/cursor") == 0)
    pump(until: { collected.count > 0 })

    let (tool, event) = try #require(collected.all.first)
    #expect(tool == .cursor)
    #expect(event.hookEventName == "afterFileEdit")
    #expect(!event.sessionID.isEmpty, "the conversation id did not become the session id")
}

@Test func aPayloadPostedToAnUnknownEndpointIsRefusedAndDeliversNothing() throws {
    // Fail closed. Named bug this catches: an unrecognised path falling back to
    // Claude Code, which would tag every mis-pasted hook's sessions with the
    // wrong tool for ever and report no error anywhere.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let collected = CollectedOrigins()
    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }

    try listener.start { tool, event in collected.record(tool, event) }
    try requireReady(listener)

    // 22 is curl's exit for an HTTP error under `--fail`.
    #expect(try post(#"{"hook_event_name":"Stop","session_id":"s1"}"#,
                     to: sandbox.path, endpoint: "/event/gemini") == 22)
    #expect(try post(#"{"hook_event_name":"Stop","session_id":"s1"}"#,
                     to: sandbox.path, endpoint: "/") == 22)

    // The listener must still be serving, and still deliver a good post. A
    // refusal that killed ingest would pass every check above.
    #expect(try post(#"{"hook_event_name":"Stop","session_id":"s1"}"#,
                     to: sandbox.path, endpoint: "/event") == 0)
    pump(until: { collected.count > 0 })

    #expect(collected.count == 1, "the refused posts were delivered after all")
    #expect(collected.all.first?.0 == .claudeCode)
}

@Test func aCursorPayloadSentToTheClaudeCodeEndpointIsRefused() throws {
    // A user who pastes the wrong URL gets a visible 400 rather than a silent
    // mis-tagging. The decoder is chosen by the DECLARED origin, so these bytes
    // are read as a Claude Code payload and fail — which is the honest outcome.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let collected = CollectedOrigins()
    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }

    try listener.start { tool, event in collected.record(tool, event) }
    try requireReady(listener)

    #expect(try post(try fixture("cursor-hooks", "after-file-edit.json"),
                     to: sandbox.path, endpoint: "/event") == 22)
    #expect(collected.count == 0)
}

// MARK: - The method, over the wire

// The documented hook command has always said `-X POST`. The listener ignored
// the verb, so that line described a convention rather than a requirement, and
// no reader could tell which. These drive the REAL listener over a REAL socket
// with a real `curl`, because the method lives in the request line and only the
// wire carries it.
//
// This is not a privilege boundary. The socket is a unix domain socket under
// the user's Application Support directory and design §4.1 is explicit that any
// process running as this user may post to it; filesystem permissions bound who
// can reach it, and a method check moves that boundary not at all. What changes
// is that a documented contract is now enforceable.
//
// `collected.count` is read straight after a refusal with no `pump`, and that is
// deterministic rather than lucky: `onEvent` is invoked on `.main` BEFORE the
// response is written, so anything a served request delivered is already
// recorded by the time these helpers see a single response byte.

/// Sends one request with a chosen method and returns the RAW response text.
///
/// `--fail` is deliberately absent, unlike every other helper in this file.
/// Under `--fail` curl prints nothing and exits 22 for a 400, a 404 and a 405
/// alike, so an exit code cannot say WHICH refusal came back — and the status
/// line is the whole contract here. `--include` puts the response headers on
/// stdout, where this can read them.
private func exchange(_ json: String, method: String,
                      to socketPath: String, endpoint: String) throws -> String {
    let outPipe = Pipe()
    // `Process` takes only the write end. Nothing else owns the read end, so
    // both are closed here, exactly as `CoffeeBarHookShim_test.swift` does it.
    defer {
        try? outPipe.fileHandleForReading.close()
        try? outPipe.fileHandleForWriting.close()
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
    process.arguments = ["--silent", "--show-error", "--include",
                         "--max-time", postTimeoutSeconds,
                         "--unix-socket", socketPath,
                         "-X", method,
                         "-H", "Content-Type: application/json",
                         "--data", json,
                         "http://localhost\(endpoint)"]
    process.standardOutput = outPipe
    process.standardError = FileHandle.nullDevice
    try process.run()
    // Read to end of stream BEFORE waiting, for the reason the shim tests give.
    let out = outPipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: out, as: UTF8.self)
}

private let stopPayload = #"{"hook_event_name":"Stop","session_id":"s1"}"#

@Test func anEventSentWithTheWrongMethodIsRefusedWithFourOhFive() throws {
    // The misconfiguration is real, not synthetic: `curl -T file --unix-socket …`
    // sends PUT with a body, and anyone adapting the documented command by hand
    // can send any verb at all. Before this refusal the verb was discarded in
    // the framer, so such a hook WORKED — while the snippet, docs/QUICKSTART.md
    // and site/install.html all said POST.
    //
    // Named bug this catches: routing on the target alone, which is what the
    // listener did.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let collected = CollectedOrigins()
    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }

    try listener.start { tool, event in collected.record(tool, event) }
    try requireReady(listener)

    let response = try exchange(stopPayload, method: "PUT",
                                to: sandbox.path, endpoint: "/event")
    #expect(response.contains("HTTP/1.1 405 Method Not Allowed"),
            "a PUT to the event path was not refused: \(response)")
    // RFC 9110 §15.5.6: a 405 MUST carry `Allow`. A refusal that will not say
    // what it does accept sends the user back to the docs to guess.
    #expect(response.contains("Allow: POST"),
            "the 405 carried no Allow header: \(response)")
    #expect(collected.count == 0, "the refused PUT was delivered anyway")

    // An unknown path stays a 404. A 405 asserts that a RESOURCE exists and
    // rejects the verb, so checking the method first would advertise
    // `Allow: POST` for paths that serve nothing at all.
    let unknown = try exchange(stopPayload, method: "PUT",
                               to: sandbox.path, endpoint: "/event/gemini")
    #expect(unknown.contains("HTTP/1.1 404 Not Found"),
            "an unknown path answered something other than 404: \(unknown)")

    // Refusing must not stop ingest. A check that killed the listener would
    // satisfy every assertion above.
    #expect(try post(stopPayload, to: sandbox.path, endpoint: "/event") == 0)
    pump(until: { collected.count > 0 })
    #expect(collected.count == 1, "the refused requests arrived after all")
}

@Test func aLowercasedPostIsADifferentMethodAndIsRefused() throws {
    // RFC 9110 §9.1 makes methods case-SENSITIVE. Named bug this catches: a
    // `caseInsensitiveCompare`, or lowercasing the verb the way the framer
    // lowercases `content-length`. That would be consistent and wrong — §5.1
    // makes FIELD NAMES case-insensitive and methods are not field names.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let collected = CollectedOrigins()
    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }

    try listener.start { tool, event in collected.record(tool, event) }
    try requireReady(listener)

    let response = try exchange(stopPayload, method: "post",
                                to: sandbox.path, endpoint: "/event")
    #expect(response.contains("HTTP/1.1 405 Method Not Allowed"),
            "a lowercased `post` was served as if it were POST: \(response)")
    #expect(collected.count == 0, "the lowercased post was delivered anyway")
}

@Test func aPostToTheEventPathStillAnswersTwoOhFourAndDelivers() throws {
    // The regression that matters most, and the reason the status is asserted
    // rather than curl's exit code: "not an error" would also pass for a 200, a
    // 201, or anything else a broken refusal path might emit. Every hook this
    // project has ever documented posts here.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let collected = CollectedOrigins()
    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }

    try listener.start { tool, event in collected.record(tool, event) }
    try requireReady(listener)

    let response = try exchange(stopPayload, method: "POST",
                                to: sandbox.path, endpoint: "/event")
    #expect(response.contains("HTTP/1.1 204 No Content"),
            "the documented method stopped being served: \(response)")
    #expect(!response.contains("405"),
            "a POST drew a method refusal: \(response)")

    pump(until: { collected.count > 0 })
    let (tool, event) = try #require(collected.all.first)
    #expect(tool == .claudeCode)
    #expect(event.hookEventName == "Stop")
}

@Test func aRequestLineTheFramerCannotParseIsStillAFourOhFour() throws {
    // What is being added is a refusal for a WRONG method, NOT a new failure
    // mode for a broken request. A line the framer cannot parse yields no
    // method and no target, and that has always been a 404. Answering 405 there
    // would blame the client's verb for a request in which no resource was ever
    // found — and would need a method the framer deliberately does not report.
    //
    // `curl` cannot send this: it always writes three fields. Hence the raw
    // client, which is why it exists.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let collected = CollectedOrigins()
    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }

    try listener.start { tool, event in collected.record(tool, event) }
    try requireReady(listener)

    let client = try #require(RawClient(path: sandbox.path))
    defer { client.close() }
    client.transmit("BOGUS\r\nContent-Length: 0\r\n\r\n")
    let response = client.readResponse()

    #expect(response.contains("HTTP/1.1 404 Not Found"),
            "an unparseable request line changed its answer: \(response)")
    #expect(!response.contains("405"),
            "an unparseable request line drew a method refusal: \(response)")
    #expect(collected.count == 0)
}

// MARK: - The hook channel stays mute

// `SECURITY.md` "It does not influence agent behaviour" is a promise to users,
// and until now it held BY CONSTRUCTION: one response builder, one hard-coded
// zero-length body, no way to say anything at all. Claude Code executes hooks
// and can act on their stdout, and `curl` writes a response body to stdout, so
// a body on this path is a channel from coffee-bar INTO the agent.
//
// The construction argument dies the moment a second response builder exists.
// These checks replace it with a measurement: whatever the event path answers,
// it answers with nothing in it. They are written to fail if somebody gives
// `POST /event` a body, not merely to pass against today's tree.

/// The header block of a response, up to but not including its terminator.
///
/// Split on the FIRST `\r\n\r\n`. A body may contain that sequence itself, and
/// a reader that took the last one would parse body bytes as headers.
func headerBlock(of response: String) -> String {
    guard let separator = response.range(of: "\r\n\r\n") else { return response }
    return String(response[..<separator.lowerBound])
}

/// The bytes after the header block, as text. `nil` for a response with no
/// header terminator at all, which is not the same as an empty body.
func bodyText(of response: String) -> String? {
    guard let separator = response.range(of: "\r\n\r\n") else { return nil }
    return String(response[separator.upperBound...])
}

/// The length a response DECLARES, read from its headers only.
///
/// `nil` for a response that declares none. Field names are matched
/// case-insensitively, as RFC 9110 §5.1 requires — a builder that emitted
/// `content-length` would otherwise read as "declares nothing" and slip past
/// the checks below.
private func declaredContentLength(of response: String) -> Int? {
    for line in headerBlock(of: response).split(separator: "\r\n") {
        let parts = line.split(separator: ":", maxSplits: 1)
        guard parts.count == 2,
              parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length"
        else { continue }
        return Int(parts[1].trimmingCharacters(in: .whitespaces))
    }
    return nil
}

/// Holds one answer to the hook channel to the empty-body rule.
///
/// BOTH halves are asserted, and neither is redundant. A builder that sent
/// bytes and left `Content-Length: 0` standing would be caught only by the
/// second; one that declared a length and sent nothing yet, only by the first.
func expectCarriesNoBody(_ response: String, _ what: String,
                         sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(declaredContentLength(of: response) == 0, """
        \(what) declared Content-Length \
        \(declaredContentLength(of: response).map(String.init) ?? "nothing"). \
        The hook channel answers with a zero-length body on every path; a hook's \
        curl writes a body to stdout, and Claude Code acts on hook stdout.
        Response: \(response.debugDescription)
        """, sourceLocation: sourceLocation)

    #expect(bodyText(of: response) == "", """
        \(what) put \(bodyText(of: response)?.utf8.count ?? -1) byte(s) after \
        its header block. Response: \(response.debugDescription)
        """, sourceLocation: sourceLocation)
}

/// Sends one raw request and reads the whole answer back.
///
/// Raw rather than `curl`, because three of the paths below cannot be expressed
/// through curl at all: a `Content-Length` curl would never write, a declared
/// length with no bytes behind it, and a connection parked mid-request.
func rawExchange(_ request: String, to socketPath: String) throws -> String {
    let client = try #require(RawClient(path: socketPath))
    defer { client.close() }
    client.transmit(request)
    return client.readResponse()
}

/// One `POST /event` request with a chosen body and a chosen declared length.
private func eventRequest(body: String, declaring length: Int? = nil) -> String {
    "POST /event HTTP/1.1\r\nHost: localhost\r\n"
        + "Content-Length: \(length ?? body.utf8.count)\r\n\r\n\(body)"
}

@Test func theResponseReaderSeesABodyWhenAResponseCarriesOne() {
    // THE POSITIVE CONTROL, and without it everything below is theater. Both
    // readers report "no body" for text they cannot parse, so an invariant
    // built on them would stay green against a reader that had quietly stopped
    // working — the false-absence trap this repository has hit three separate
    // ways.
    //
    // The fixture carries the exact thing the rule forbids, so this is a
    // measurement of DISCRIMINATION and not of self-consistency: the same two
    // functions the invariant calls are shown answering differently for a
    // response with a body and one without.
    let carrying = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n"
                 + "Content-Length: 11\r\nConnection: close\r\n\r\n{\"ok\":true}"
    #expect(declaredContentLength(of: carrying) == 11)
    #expect(bodyText(of: carrying) == "{\"ok\":true}")

    let mute = "HTTP/1.1 204 No Content\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
    #expect(declaredContentLength(of: mute) == 0)
    #expect(bodyText(of: mute) == "")

    // A body that itself ends in a blank line. A reader splitting on the LAST
    // terminator would report this body as empty and pass the invariant.
    let awkward = "HTTP/1.1 200 OK\r\nContent-Length: 6\r\n\r\nab\r\n\r\n"
    #expect(bodyText(of: awkward) == "ab\r\n\r\n")

    // Case-insensitive, per RFC 9110 §5.1.
    #expect(declaredContentLength(of: "HTTP/1.1 200 OK\r\ncontent-length: 4\r\n\r\nabcd") == 4)
}

@Test func everyAnswerTheEventPathGivesCarriesNoBody() throws {
    // Named bug this catches: a second response builder — the one this branch
    // adds for the read route — wired into any answer on the hook channel.
    // Mutation-proved by giving `UnixSocketIngestListener.response` a body,
    // which turns this red on all four paths at once.
    //
    // Every REQUEST-SHAPED path the listener can take for `POST /event` is
    // walked here: the served answer, a body that will not decode, a declared
    // length that is not a length, and a declared length over the cap. The
    // fifth — a connection refused before its request is read — needs a second
    // listener and has its own check below.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let collected = CollectedOrigins()
    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }

    try listener.start { tool, event in collected.record(tool, event) }
    try requireReady(listener)

    // 204 — a payload that decodes. The one path a working hook takes.
    let served = try rawExchange(eventRequest(body: stopPayload), to: sandbox.path)
    #expect(served.contains("HTTP/1.1 204 No Content"),
            "a valid POST /event was not served: \(served)")
    expectCarriesNoBody(served, "the 204 a served POST /event draws")

    // 400 — framed correctly, and the bytes are not that tool's envelope.
    let undecodable = try rawExchange(eventRequest(body: "not json at all"),
                                      to: sandbox.path)
    #expect(undecodable.contains("HTTP/1.1 400 Bad Request"),
            "an undecodable payload changed its answer: \(undecodable)")
    expectCarriesNoBody(undecodable, "the 400 an undecodable payload draws")

    // 400 — a negative declared length, the shape that once trapped the framer.
    // curl cannot send this.
    let malformed = try rawExchange(eventRequest(body: "", declaring: -1),
                                    to: sandbox.path)
    #expect(malformed.contains("HTTP/1.1 400 Bad Request"),
            "a negative Content-Length changed its answer: \(malformed)")
    expectCarriesNoBody(malformed, "the 400 a malformed request draws")

    // 413 — refused on the DECLARED length, so no oversized body is sent.
    let tooLarge = try rawExchange(
        eventRequest(body: "", declaring: HTTPRequestFramer.maximumBytes + 1),
        to: sandbox.path)
    #expect(tooLarge.contains("HTTP/1.1 413 Content Too Large"),
            "an oversized declared length changed its answer: \(tooLarge)")
    expectCarriesNoBody(tooLarge, "the 413 an oversized request draws")

    #expect(collected.count == 1,
            "the event path delivered \(collected.count) event(s); exactly one payload decodes")
}

@Test func aConnectionRefusedOverTheCapAlsoCarriesNoBody() throws {
    // The fifth path, and the one that does not go through `respond`: a
    // connection over the cap is answered by `refuse`, before any request line
    // is read. It reaches the hook's curl exactly like the others do, so the
    // rule covers it.
    //
    // A cap of ONE, so this needs two connections rather than thirty-three, and
    // a long idle timeout so the only thing that can answer the second
    // connection is the cap.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let listener = UnixSocketIngestListener(socketPath: sandbox.path,
                                            idleTimeout: 60,
                                            maximumConnections: 1)
    defer { listener.stop() }
    try listener.start { _, _ in }
    try requireReady(listener)

    let parked = try #require(RawClient(path: sandbox.path))
    defer { parked.close() }
    parked.transmit("POST /event HTTP/1.1\r\nHost: localhost\r\n")

    // The parked connection must be ADMITTED before the second arrives, or this
    // measures a race rather than the cap. A cap of one admits the first, so a
    // count under one here is a slow runner and never a wrong cap.
    let admitBudget: TimeInterval = 30
    pump(until: { listener.activeConnectionCount == 1 }, seconds: admitBudget)
    try #require(listener.activeConnectionCount == 1, """
        the first connection was not admitted within \(admitBudget) s, so the \
        refusal below would have been a race rather than the cap.
        """)

    let refused = try rawExchange(eventRequest(body: stopPayload), to: sandbox.path)
    #expect(refused.contains("HTTP/1.1 503 Service Unavailable"),
            "a connection over the cap was not refused with 503: \(refused)")
    expectCarriesNoBody(refused, "the 503 a connection over the cap draws")
}

// MARK: - The read channel answers only when asked

// The other half of issue #9, and deliberately a DIFFERENT channel from the one
// above. The hook channel is one your agent tool drives on your behalf and you
// never see, so it stays mute. This one is driven by whoever chooses to call
// it, and it answers with coffee-bar's own state — never with a decision, a
// permission, or anything about your conversation.
//
// Everything here goes over the SAME unix socket. No port is opened and no
// address is named, which is what keeps `SECURITY.md`'s no-egress promise and
// `noLinkedTargetCanReachTheNetworkByAddress` true.

/// Counts how many times the listener asked for a status, and hands back a
/// fixed answer.
///
/// The count is the discriminating half of the method check below: a 405 that
/// still READ the state would be a channel that leaks under a verb nobody
/// documented, and a status-code assertion alone cannot see it.
private final class StatusSource: @unchecked Sendable {
    private let lock = NSLock()
    private var asked = 0
    private let answer: IngestStatus?

    init(_ answer: IngestStatus?) { self.answer = answer }

    var timesAsked: Int { lock.lock(); defer { lock.unlock() }; return asked }

    var provider: @Sendable () -> IngestStatus? {
        { [self] in
            lock.lock()
            asked += 1
            lock.unlock()
            return answer
        }
    }
}

/// One request to the read route, framed the way this listener frames every
/// request: with a declared length.
///
/// `Content-Length: 0` is not decoration. `HTTPRequestFramer` requires a
/// declared length on every request — `headersWithNoContentLengthAreRejected`
/// pins that — and the read route is framed by the same framer as the hook
/// channel rather than by a second one written to be lenient.
private func readRequest(method: String = "GET",
                         target: String = UnixSocketIngestListener.readEndpoint) -> String {
    "\(method) \(target) HTTP/1.1\r\nHost: localhost\r\nContent-Length: 0\r\n\r\n"
}

/// A fixture whose hook health carries an event name the payload must DROP.
///
/// `.missing(["Stop"])` is the discriminating part. `HookHealthStatus` carries
/// the missing event names, and the read payload publishes the state word and
/// not the list: a payload that re-encoded the associated value would put what
/// a user has and has not wired onto a channel anything on this machine can
/// read.
private let readFixture = IngestStatus(
    version: "0.3.0-fixture", intent: .serve, standing: .auto, holding: true, because: .on,
    working: 2, attention: 4, waiting: 1, done: 3,
    power: .init(source: .battery, charge: 64, floor: 15), memoryPressure: .warning,
    heavyWork: HeavyWork(memory: .warning, loadPerCore: 0.5, heat: .nominal), lidCausesSleep: true, sleepDisabled: false,
    leases: [.init(id: "7f3a", holder: "Codex", reason: "release build", secondsLeft: 540)],
    requestsPausedFor: 1_200, refuses: .paused, appsToQuit: 2,
    hookHealth: .missing(["Stop"]), hooks: [.claudeCode: .missing(["Stop"]), .codex: .wired],
    listening: true)

@Test func theReadRouteAnswersWithTheStateItWasGiven() throws {
    // Named bug this catches: a read route wired to nothing, or wired to a
    // second copy of the state that can disagree with the model's. The answer
    // is compared against the value handed in, so a route that invented a
    // plausible-looking payload goes red.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let collected = CollectedOrigins()
    let source = StatusSource(readFixture)
    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }

    listener.serveStatus(source.provider)
    try listener.start { tool, event in collected.record(tool, event) }
    try requireReady(listener)

    let response = try rawExchange(readRequest(), to: sandbox.path)

    #expect(response.contains("HTTP/1.1 200 OK"),
            "the read route did not answer: \(response)")
    #expect(headerBlock(of: response).contains("Content-Type: application/json"),
            "the read route answered without declaring JSON: \(response)")

    let body = try #require(bodyText(of: response))
    #expect(declaredContentLength(of: response) == body.utf8.count, """
        the read route declared \
        \(declaredContentLength(of: response).map(String.init) ?? "nothing") \
        and sent \(body.utf8.count) byte(s). A declared length that does not \
        match the bytes makes a reader hang or truncate.
        Response: \(response.debugDescription)
        """)

    let decoded = try JSONDecoder().decode(IngestStatus.self, from: Data(body.utf8))
    #expect(decoded == readFixture, "the read route answered \(body)")

    // The event names inside `.missing` are dropped, not re-encoded.
    #expect(!response.contains("Stop"), """
        the read payload carries the missing hook event names: \(body). The \
        state word is what this channel publishes; which events a user has left \
        unwired is not.
        """)

    // A read is not an event. A route that fell through to the hook path would
    // mint a session out of a status request.
    #expect(collected.count == 0,
            "reading the state delivered \(collected.count) event(s)")
}

@Test func theReadPayloadCarriesASchemaVersionAndNothingUnlisted() throws {
    // TWO rules in one measurement, because they need the same parse.
    //
    // The schema version is what lets a reader that outlives this build know
    // which shape it got, exactly as `JournalRecord.currentSchemaVersion` does
    // for the on-disk records.
    //
    // The key list is a PRIVACY guard, and it is the reason this is an equality
    // and not a `contains`. Design §7 keeps conversation content out of this
    // product, and a status route is a new way for it to get back in: a field
    // added later carrying a working directory, a session id or a transcript
    // path would ship silently past every other check in this file. Adding a
    // field here is the moment somebody reads it against design §7.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }

    listener.serveStatus(StatusSource(readFixture).provider)
    try listener.start { _, _ in }
    try requireReady(listener)

    let response = try rawExchange(readRequest(), to: sandbox.path)
    let body = try #require(bodyText(of: response))
    let parsed = try JSONSerialization.jsonObject(with: Data(body.utf8))
    let object = try #require(parsed as? [String: Any], "the read route answered \(body)")

    #expect(object["schemaVersion"] as? Int == IngestStatus.currentSchemaVersion, """
        the read payload declares schema version \
        \(object["schemaVersion"].map { "\($0)" } ?? "nothing"), and this build \
        publishes \(IngestStatus.currentSchemaVersion)
        """)

    #expect(Set(object.keys) == ["schemaVersion", "version", "intent", "standing", "holding",
                                 "because", "working", "attention", "waiting", "done", "power", "memoryPressure",
                                 "heavyWork", "lidCausesSleep", "sleepDisabled", "leases", "requestsPausedFor", "refuses",
                                 "appsToQuit", "hookHealth", "hooks", "listening"], """
        the read payload publishes \(object.keys.sorted()). Every key on this \
        channel is readable by anything running as this user, so the set is \
        pinned: design §7 keeps session identities, working directories, \
        transcript paths and message text out of this product, and a new field \
        here is where they would come back.
        """)

    let power = try #require(object["power"] as? [String: Any])
    #expect(Set(power.keys) == ["source", "charge", "floor"])
    let heavy = try #require(object["heavyWork"] as? [String: Any])
    #expect(Set(heavy.keys) == ["room", "against", "loadPerCore", "heat"])
    // The words of the agent that asked, and nothing that says which session.
    let lease = try #require((object["leases"] as? [[String: Any]])?.first)
    #expect(Set(lease.keys) == ["id", "holder", "reason", "secondsLeft"])
    #expect(object["hooks"] as? [String: String] == ["claude-code": "missing", "codex": "wired"])
}

@Test func theReadRouteRefusesEveryMethodButGet() throws {
    // This route changes nothing. What an agent may change has routes of its own,
    // so every verb that could mean "change something" is refused here before the
    // state is even read.
    //
    // `timesAsked == 0` is the half a status-code check cannot do. A refusal
    // that had already called the provider would still be a channel — one that
    // answers 405 while a body-carrying builder sits one edit away.
    //
    // `get` in lower case is here for the reason the event path's 405 gives:
    // RFC 9110 §9.1 makes methods case-sensitive, so `get` is not `GET`.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let source = StatusSource(readFixture)
    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }

    listener.serveStatus(source.provider)
    try listener.start { _, _ in }
    try requireReady(listener)

    for method in ["POST", "PUT", "DELETE", "PATCH", "HEAD", "get"] {
        let response = try rawExchange(readRequest(method: method), to: sandbox.path)
        #expect(response.contains("HTTP/1.1 405 Method Not Allowed"),
                "\(method) \(UnixSocketIngestListener.readEndpoint) answered: \(response)")
        // RFC 9110 §15.5.6 requires `Allow` on a 405, and it must name the verb
        // this route actually serves rather than the hook channel's POST.
        #expect(headerBlock(of: response).contains("Allow: GET"),
                "the refusal of \(method) named no usable verb: \(response)")
        expectCarriesNoBody(response, "the 405 \(method) draws")
    }

    #expect(source.timesAsked == 0, """
        a refused verb read the state \(source.timesAsked) time(s). The refusal \
        has to come BEFORE the read, or the route answers to verbs nobody \
        documented.
        """)
}

@Test func aReadRouteWithNothingBehindItSaysSoAndStaysMute() throws {
    // The app wires the answer in `startMonitoring`. Between the bind and that
    // wire — and in any build where the wire is gone — there is genuinely
    // nothing to report, and 503 says exactly that.
    //
    // Named bug this catches: answering `200 {}` with no state behind it, which
    // is a confident claim that coffee-bar is holding nothing and tracking
    // nothing. Silence is the honest answer; an empty object is a lie a reader
    // cannot tell from the truth.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }

    try listener.start { _, _ in }
    try requireReady(listener)

    let unwired = try rawExchange(readRequest(), to: sandbox.path)
    #expect(unwired.contains("HTTP/1.1 503 Service Unavailable"),
            "an unwired read route answered: \(unwired)")
    expectCarriesNoBody(unwired, "the 503 an unwired read route draws")

    // The mirror, on the same listener: an answer that IS installed and returns
    // nil reads the same way. The model is held weakly, so an orphaned one
    // yields nil here, and a route that published a payload built from nothing
    // would be describing a model that no longer exists.
    listener.serveStatus(StatusSource(nil).provider)
    let silent = try rawExchange(readRequest(), to: sandbox.path)
    #expect(silent.contains("HTTP/1.1 503 Service Unavailable"),
            "a read route whose answer was nil answered: \(silent)")
    expectCarriesNoBody(silent, "the 503 a nil answer draws")
}

@Test func aReadRequestThatDeclaresNoLengthIsRefusedLikeAnyOther() throws {
    // A STATED LIMIT, pinned so it cannot become a surprise.
    //
    // `HTTPRequestFramer` requires a declared length on every request, and the
    // read route is framed by that framer rather than by a lenient second one:
    // a request the framer could not frame is refused, whatever it was aimed
    // at. So the command a reader runs carries `Content-Length: 0`, which is
    // what `readRequest` sends and what `SECURITY.md` prints.
    //
    // Named bug this catches: quietly serving the read route out of the
    // framer's `.malformed` outcome to make a bare `curl` work. That would
    // answer requests this listener has just said it cannot parse, on the one
    // path that can carry a body.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }

    listener.serveStatus(StatusSource(readFixture).provider)
    try listener.start { _, _ in }
    try requireReady(listener)

    let bare = try rawExchange(
        "GET \(UnixSocketIngestListener.readEndpoint) HTTP/1.1\r\nHost: localhost\r\n\r\n",
        to: sandbox.path)
    #expect(bare.contains("HTTP/1.1 400 Bad Request"),
            "a request with no declared length was framed anyway: \(bare)")
    expectCarriesNoBody(bare, "the 400 an unframeable read request draws")
}

@Test func aReaderRunningCurlSeesTheStateOnTheOrdinarySocket() throws {
    // The acceptance itself, end to end, through the binary a reader actually
    // runs. Everything above drives a raw AF_UNIX client, which proves the wire
    // format and not that a real client can reach it.
    //
    // The arguments are the documented command, and `--fail-with-body` is load
    // bearing: without it curl exits 0 on a 4xx and prints nothing, which is
    // exactly how a refused hook post once vanished with no signal anywhere.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }

    listener.serveStatus(StatusSource(readFixture).provider)
    try listener.start { _, _ in }
    try requireReady(listener)

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
    process.arguments = ["--silent", "--show-error", "--fail-with-body",
                         "--max-time", postTimeoutSeconds,
                         "--unix-socket", sandbox.path,
                         "-H", "Content-Length: 0",
                         "http://localhost\(UnixSocketIngestListener.readEndpoint)"]
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
    let printed = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()

    #expect(process.terminationStatus == 0,
            "curl exited \(process.terminationStatus) reading the state")
    let decoded = try JSONDecoder().decode(IngestStatus.self, from: printed)
    #expect(decoded == readFixture,
            "curl printed \(String(decoding: printed, as: UTF8.self))")
}

@Test func theModelIsWhatAnswersTheReadRoute() throws {
    // A route nothing feeds answers 503 for ever, and every check above would
    // stay green: each installs its own provider. The one thing they cannot see
    // is the wire in the shipping app.
    //
    // This target cannot import `CoffeeBarUI` — `CoffeeBarIngest` is the layer
    // BELOW it — so the model is read as text. Ugly; a route wired to nothing
    // is worse. `theRefusedListStillNamesTheMechanismsTheCodeGuardRefuses` in
    // `PolicyDocumentClaims_test.swift` reads another file the same way and for
    // the same reason.
    //
    // STATED LIMIT: this strips line comments only, so it proves the calls are
    // in code rather than in prose, and it cannot prove they are reached. The
    // tokenizer that would answer precisely lives in `CoffeeBarTestSupport`,
    // which this target does not depend on.
    let model = packageRoot().appending(path: "Sources/CoffeeBarUI/ServingModel.swift")
    let text = try String(contentsOf: model, encoding: .utf8)

    // Positive control. A path that resolved to nothing reads as an empty file,
    // and both checks below would then fail for a reason that has nothing to do
    // with the wire they are about.
    #expect(text.count > 1000,
            "read \(text.count) byte(s) at \(model.path); the model was not found")

    let code = text.split(separator: "\n", omittingEmptySubsequences: false)
        .map { line -> String in
            guard let comment = line.range(of: "//") else { return String(line) }
            return String(line[..<comment.lowerBound])
        }
        .joined(separator: "\n")
        .replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)

    // Bound to a `Bool` BEFORE the expectation, and that is not a style
    // preference. swift-testing expands the operands of what it is handed, so
    // `#expect(code.contains(...))` prints the whole whitespace-stripped model
    // — measured at forty thousand characters when this was mutation-checked —
    // and the sentence explaining the failure scrolls off the top.
    let wiresTheRoute = code.contains("listener.serveStatus")
    #expect(wiresTheRoute, """
        ServingModel.swift never calls listener.serveStatus in code, so the \
        read route answers 503 for the life of the process while every check \
        in this file — each of which installs its own provider — stays green.
        """)

    let buildsTheAnswer = code.contains("ingestStatus(version:")
    #expect(buildsTheAnswer, """
        ServingModel.swift builds no IngestStatus, so whatever the read route \
        answers with does not come from the state the panel shows.
        """)
}

/// The repository root, from this file's own location.
///
/// `#filePath` and not a bundle path or `$HOME`: the subject must be the tree
/// this test was compiled from. A harness that resolved an installed copy would
/// green-light an artifact nobody is editing.
private func packageRoot() -> URL {
    URL(fileURLWithPath: #filePath)     // Tests/CoffeeBarIngestTests/IngestListener_test.swift
        .deletingLastPathComponent()    // Tests/CoffeeBarIngestTests
        .deletingLastPathComponent()    // Tests
        .deletingLastPathComponent()    // the package root
}
