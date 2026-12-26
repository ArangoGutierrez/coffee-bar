// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Network
import Testing
@testable import CoffeeBarIngest

// The receiver speaks the part of HTTP/2 and gRPC that one metrics export uses.
// `claude-stream.bin` is what Claude Code 2.1.358 sent, recorded on 2026-12-25,
// with the message replaced by the redacted one the decoder tests read. The
// answers are written here byte by byte from RFC 9113 and the gRPC protocol, so
// a mistake in the code cannot also be the expectation.

private func fixture(_ name: String) throws -> Data {
    try Data(contentsOf: URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Fixtures/otlp/\(name)"))
}

private let preface = Data("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n".utf8)

private enum Kind {
    static let data: UInt8 = 0, headers: UInt8 = 1, reset: UInt8 = 3, settings: UInt8 = 4
    static let push: UInt8 = 5, ping: UInt8 = 6, goAway: UInt8 = 7, window: UInt8 = 8
    static let continuation: UInt8 = 9
}

private func bigEndian(_ value: Int, bytes: Int) -> Data {
    Data((0..<bytes).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
}

private func frame(_ kind: UInt8, flags: UInt8 = 0, stream: Int = 0,
                   _ payload: Data = Data()) -> Data {
    bigEndian(payload.count, bytes: 3) + [kind, flags] + bigEndian(stream, bytes: 4) + payload
}

/// A request's headers. The receiver never reads them, so any bytes will do.
private func open(_ stream: Int) -> Data {
    frame(Kind.headers, flags: 0x4, stream: stream, Data([0x83]))
}

private func message(_ body: Data, compressed: Bool = false) -> Data {
    Data([compressed ? 1 : 0]) + bigEndian(body.count, bytes: 4) + body
}

private func hex(_ text: String) -> Data {
    var out = Data(), high: UInt8?
    for character in text where !character.isWhitespace {
        let digit = UInt8(character.hexDigitValue!)
        if let first = high { out.append(first << 4 | digit); high = nil } else { high = digit }
    }
    return out
}

/// SETTINGS that allows sixteen streams at a time.
private let ourSettings = hex("000006 04 00 00000000 0003 00000010")
private let settingsAcknowledged = hex("000000 04 01 00000000")

/// 200, `application/grpc`, an empty message, `grpc-status: 0`.
private func accepted(_ stream: Int) -> Data {
    let id = bigEndian(stream, bytes: 4)
    var out = hex("000020 01 04") + id
    out += hex("88 00 0c") + Data("content-type".utf8) + hex("10") + Data("application/grpc".utf8)
    out += hex("000005 00 00") + id + hex("00 00000000")
    out += hex("00000f 01 05") + id
    out += hex("00 0b") + Data("grpc-status".utf8) + hex("01") + Data("0".utf8)
    return out
}

/// The same with no message, which is how gRPC reports a failure.
private func refused(_ stream: Int, status: String) -> Data {
    let body = hex("88 00 0c") + Data("content-type".utf8) + hex("10") + Data("application/grpc".utf8)
        + hex("00 0b") + Data("grpc-status".utf8) + bigEndian(status.utf8.count, bytes: 1)
        + Data(status.utf8)
    return frame(Kind.headers, flags: 0x5, stream: stream, body)
}

/// No error, and the last stream that was served.
private func goodbye(_ stream: Int) -> Data {
    hex("000008 07 00 00000000") + bigEndian(stream, bytes: 4) + hex("00000000")
}

private func credit(_ stream: Int, _ bytes: Int) -> Data {
    hex("000004 08 00") + bigEndian(stream, bytes: 4) + bigEndian(bytes, bytes: 4)
}

/// Everything a connection answered and delivered, after `bytes` in one piece
/// or in pieces of `size`.
private func converse(_ bytes: Data, inPiecesOf size: Int? = nil)
    -> (sent: Data, messages: [Data], closed: Bool) {
    var connection = GRPCConnection(), sent = Data(), messages: [Data] = []
    var rest = bytes[...]
    while !rest.isEmpty {
        let piece = rest.prefix(size ?? rest.count)
        rest = rest.dropFirst(piece.count)
        let step = connection.receive(Data(piece))
        sent += step.send
        messages += step.messages
        if step.closes { return (sent, messages, true) }
    }
    return (sent, messages, false)
}

// MARK: - One export

@Test func aRecordedClaudeExportIsReadAndAnswered() throws {
    let recorded = try fixture("claude-stream.bin")
    let expected = ourSettings + settingsAcknowledged + credit(0, 3476)
        + accepted(1) + goodbye(1)

    let whole = converse(recorded)
    #expect(whole.messages == [try fixture("claude.bin")])
    #expect(whole.sent == expected, "\(whole.sent.map { String(format: "%02x", $0) }.joined())")
    #expect(!whole.closed, "the client closes after the goodbye")

    // A socket delivers bytes in pieces of any size.
    let single = converse(recorded, inPiecesOf: 1)
    #expect(single.messages == whole.messages)
    #expect(single.sent == expected)
}

@Test func nothingIsAnsweredBeforeTheWholePrefaceHasArrived() {
    #expect(converse(preface.dropLast()).sent == Data())
    #expect(converse(preface).sent == ourSettings)
}

@Test func aMessageOverManyFramesIsPutBackTogether() {
    // Named bug this catches: a client may send 65,535 bytes and then waits for
    // more room, on the stream and on the connection. Without both credits a
    // large export hangs until its own deadline.
    let body = Data((0..<100_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    var rest = message(body), stream = preface + open(1)
    while !rest.isEmpty {
        let piece = Data(rest.prefix(16_384))
        rest = Data(rest.dropFirst(piece.count))
        stream += frame(Kind.data, flags: rest.isEmpty ? 1 : 0, stream: 1, piece)
    }
    let out = converse(stream)
    #expect(out.messages == [body])

    var expected = ourSettings
    for _ in 0..<6 { expected += credit(0, 16_384) + credit(1, 16_384) }
    expected += credit(0, 100_005 - 6 * 16_384) + accepted(1) + goodbye(1)
    #expect(out.sent == expected)
}

@Test func twoExportsAtOnceAreKeptApart() {
    let first = Data("first".utf8), second = Data("second!".utf8)
    let one = message(first), two = message(second)
    let out = converse(preface + open(1) + open(3)
        + frame(Kind.data, stream: 1, one.prefix(3))
        + frame(Kind.data, stream: 3, two.prefix(8))
        + frame(Kind.data, flags: 1, stream: 3, two.dropFirst(8))
        + frame(Kind.data, flags: 1, stream: 1, one.dropFirst(3)))
    #expect(out.messages == [second, first])
    // One goodbye, and only once nobody is waiting.
    let expected = ourSettings
        + credit(0, 3) + credit(1, 3) + credit(0, 8) + credit(3, 8)
        + credit(0, 4) + accepted(3)
        + credit(0, 7) + accepted(1) + goodbye(3)
    #expect(out.sent == expected)
}

@Test func paddingAndTrailersAreNotPartOfTheMessage() {
    let body = message(Data("abc".utf8))
    let padded = Data([4]) + body + Data(repeating: 0, count: 4)
    #expect(converse(preface + open(1)
        + frame(Kind.data, flags: 0x9, stream: 1, padded)).messages == [Data("abc".utf8)])
    // A request may end with headers and not with data.
    #expect(converse(preface + open(1) + frame(Kind.data, stream: 1, body)
        + frame(Kind.headers, flags: 0x5, stream: 1, Data([0x83]))).messages == [Data("abc".utf8)])
}

@Test func headersOverSeveralFramesAreOneRequest() {
    let body = message(Data("abc".utf8))
    let start = frame(Kind.headers, stream: 1, Data([0x83]))
    let more = frame(Kind.continuation, stream: 1, Data([0x86]))
    let last = frame(Kind.continuation, flags: 0x4, stream: 1, Data([0x84]))
    let data = frame(Kind.data, flags: 1, stream: 1, body)
    #expect(converse(preface + start + more + last + data).messages == [Data("abc".utf8)])
    // Nothing may come between them.
    #expect(converse(preface + start + frame(Kind.ping, Data(count: 8)) + last).closed)
    #expect(converse(preface + start + data).closed)
}

@Test func aPingIsAnsweredWithItsOwnBytes() {
    let payload = hex("0102030405060708")
    #expect(converse(preface + frame(Kind.ping, payload)).sent
        == ourSettings + hex("000008 06 01 00000000 0102030405060708"))
    // The answer to one is not answered again.
    #expect(converse(preface + frame(Kind.ping, flags: 1, payload)).sent == ourSettings)
}

@Test func nothingAfterTheGoodbyeIsRead() {
    let export = open(1) + frame(Kind.data, flags: 1, stream: 1, message(Data("a".utf8)))
    let late = open(3) + frame(Kind.data, flags: 1, stream: 3, message(Data("b".utf8)))
    for size in [nil, 1] {
        let out = converse(preface + export + late, inPiecesOf: size)
        #expect(out.messages == [Data("a".utf8)])
        #expect(out.sent == ourSettings + credit(0, 6) + accepted(1) + goodbye(1))
        #expect(!out.closed)
    }
    // Nor kept. The connection stays open until the client or the time ends it.
    var connection = GRPCConnection()
    _ = connection.receive(preface + export)
    _ = connection.receive(Data(count: 1_000_000))
    #expect(connection.pending.isEmpty)
}

@Test func anExportTheClientGaveUpIsForgotten() {
    // Named bug this catches: an abandoned stream that keeps its place, or its
    // part of the 4 MiB, so that a later export closes the connection.
    var bytes = preface
    for index in 0..<300 {
        bytes += open(index * 2 + 1)
            + frame(Kind.data, stream: index * 2 + 1, Data(count: 16_384))
            + frame(Kind.reset, stream: index * 2 + 1, Data(count: 4))
    }
    bytes += open(601) + frame(Kind.data, flags: 1, stream: 601, message(Data("a".utf8)))
    let out = converse(bytes)
    #expect(!out.closed)
    #expect(out.messages == [Data("a".utf8)])
}

@Test func unknownAndOptionalFramesChangeNothing() {
    let bytes = preface
        + frame(2, stream: 1, Data(count: 5))               // PRIORITY
        + frame(Kind.window, hex("0000ffff"))
        + frame(0xbe, stream: 7, Data("grease".utf8))
        + frame(Kind.goAway, Data(count: 8))
    let out = converse(bytes)
    #expect(out.sent == ourSettings)
    #expect(!out.closed)
}

// MARK: - What is refused

@Test func aMessageThatCannotBeReadIsRefusedByName() {
    func export(_ body: Data) -> Data {
        preface + open(1) + frame(Kind.data, flags: 1, stream: 1, body)
    }
    // 12 is "not implemented": the size of what a compressed message unpacks to
    // is not known before it is unpacked.
    let compressed = message(Data("abc".utf8), compressed: true)
    let out = converse(export(compressed))
    #expect(out.messages.isEmpty)
    #expect(out.sent == ourSettings + credit(0, 8) + refused(1, status: "12") + goodbye(1))

    // 3 is "invalid argument": too short, too long, two messages, or none.
    let good = message(Data("abc".utf8))
    for (name, body) in [("cut", good.dropLast()), ("trailing", good + [0]),
                         ("two", good + good), ("no prefix", good.prefix(4))] {
        let out = converse(export(body))
        #expect(out.messages.isEmpty, "\(name)")
        #expect(out.sent == ourSettings + credit(0, body.count) + refused(1, status: "3")
            + goodbye(1), "\(name)")
    }
    let empty = converse(preface + frame(Kind.headers, flags: 0x5, stream: 1, Data([0x83])))
    #expect(empty.sent == ourSettings + refused(1, status: "3") + goodbye(1))
}

@Test func whatBreaksTheProtocolClosesTheConnection() {
    let opened = preface + open(1)
    var seventeen = preface
    for index in 0..<17 { seventeen += open(index * 2 + 1) }
    var tooLarge = opened
    for _ in 0..<257 { tooLarge += frame(Kind.data, stream: 1, Data(count: 16_384)) }
    var shared = opened + open(3)
    for index in 0..<257 {
        shared += frame(Kind.data, stream: index % 2 == 0 ? 1 : 3, Data(count: 16_384))
    }
    var endless = preface + frame(Kind.headers, stream: 1, Data(count: 16_384))
    for _ in 0..<4 { endless += frame(Kind.continuation, stream: 1, Data(count: 16_384)) }

    let cases: [(String, Data)] = [
        ("another protocol", Data("POST /event HTTP/1.1\r\nHost: x\r\n".utf8)),
        ("a first byte that is wrong", Data("X".utf8)),
        // Only the nine bytes that announce it. Its body must not be awaited.
        ("a frame above 16,384 bytes", opened + hex("004001 00 00 00000001")),
        ("seventeen streams at once", seventeen),
        ("a message above 4 MiB", tooLarge),
        ("two messages above 4 MiB together", shared),
        ("headers that never end", endless),
        ("data for a stream nobody opened", preface + frame(Kind.data, stream: 1, Data([0]))),
        ("data for no stream", opened + frame(Kind.data, stream: 0, Data([0]))),
        ("an even stream", preface + open(2)),
        ("headers for no stream", preface + open(0)),
        ("a stream used twice", preface + open(3) + frame(Kind.reset, stream: 3, Data(count: 4))
            + open(3)),
        ("a stream below the last", preface + open(3) + open(1)),
        ("more headers that do not end the request", opened + open(1)),
        ("a continuation of nothing", opened
            + frame(Kind.continuation, flags: 0x4, stream: 1, Data([0x83]))),
        ("a continuation of another stream", preface + frame(Kind.headers, stream: 1, Data([0x83]))
            + frame(Kind.continuation, flags: 0x4, stream: 3, Data([0x83]))),
        ("padding longer than the frame", opened
            + frame(Kind.data, flags: 0x8, stream: 1, Data([9, 0, 0]))),
        ("a padded frame with no length", opened + frame(Kind.data, flags: 0x8, stream: 1)),
        ("a ping of seven bytes", preface + frame(Kind.ping, Data(count: 7))),
        ("settings of five bytes", preface + frame(Kind.settings, Data(count: 5))),
        ("settings for a stream", preface + frame(Kind.settings, stream: 1)),
        ("a push from a client", opened + frame(Kind.push, stream: 1, Data(count: 4))),
    ]
    for (name, bytes) in cases {
        let out = converse(bytes)
        #expect(out.closed, "\(name)")
        #expect(out.messages.isEmpty, "\(name)")
    }
    // The limits themselves are allowed. The table proves one more is not.
    #expect(!converse(seventeen.dropLast(10)).closed)
    #expect(!converse(tooLarge.dropLast(16_393)).closed)
    #expect(!converse(opened + frame(Kind.data, stream: 1, Data(count: 16_384))).closed)
}

// MARK: - On the socket

private final class Received: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [Data] = []
    private var offMain = 0

    func add(_ message: Data) {
        lock.lock(); defer { lock.unlock() }
        messages.append(message)
        if !Thread.isMainThread { offMain += 1 }
    }
    var all: [Data] { lock.lock(); defer { lock.unlock() }; return messages }
    var deliveredOffMain: Int { lock.lock(); defer { lock.unlock() }; return offMain }
}

private func started(_ receiver: UnixOTLPReceiver, _ received: Received = Received()) throws {
    try receiver.start { received.add($0) }
    pump(until: { receiver.isReady })
    try #require(receiver.isReady, "the socket did not open within \(pumpBudget) s")
}

@Test func eightClientsAtOnceAreAllHeard() throws {
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let receiver = UnixOTLPReceiver(socketPath: sandbox.path, timeLimit: 60)
    defer { receiver.stop() }
    let received = Received()
    try started(receiver, received)
    #expect(mode(ofItemAtPath: sandbox.path) == 0o600)

    let recorded = try fixture("claude-stream.bin"), expected = try fixture("claude.bin")
    let clients = try (0..<8).map { _ in try #require(RawClient(path: sandbox.path)) }
    defer { clients.forEach { $0.close() } }
    clients.forEach { $0.transmit(recorded.prefix(2_000)) }
    pump(until: { receiver.activeConnectionCount == 8 })
    try #require(receiver.activeConnectionCount == 8)

    // A ninth is refused, and the eight that are talking are not disturbed.
    let ninth = try #require(RawClient(path: sandbox.path))
    defer { ninth.close() }
    ninth.transmit(recorded)
    pump(until: { ninth.peerClosed })
    #expect(ninth.peerClosed, "a ninth connection was served")

    clients.forEach { $0.transmit(recorded.dropFirst(2_000)) }
    pump(until: { received.all.count >= 8 })
    #expect(received.all == Array(repeating: expected, count: 8))
    #expect(received.deliveredOffMain == 0)
}

@Test func aClientThatHangsUpGivesItsPlaceBack() throws {
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let receiver = UnixOTLPReceiver(socketPath: sandbox.path, timeLimit: 60)
    defer { receiver.stop() }
    let received = Received()
    try started(receiver, received)

    let recorded = try fixture("claude-stream.bin")
    for _ in 0..<9 {
        let client = try #require(RawClient(path: sandbox.path))
        client.transmit(recorded.prefix(100))
        // `require`, so that a place which is not given back ends the test after
        // one wait and not after eighteen.
        pump(until: { receiver.activeConnectionCount == 1 })
        try #require(receiver.activeConnectionCount == 1)
        client.close()
        pump(until: { receiver.activeConnectionCount == 0 })
        try #require(receiver.activeConnectionCount == 0)
    }
    #expect(received.all.isEmpty)
}

@Test func aSilentClientIsClosedWhenItsTimeIsUp() throws {
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let receiver = UnixOTLPReceiver(socketPath: sandbox.path, timeLimit: 0.5)
    defer { receiver.stop() }
    try started(receiver)

    let client = try #require(RawClient(path: sandbox.path))
    defer { client.close() }
    pump(until: { client.peerClosed })
    #expect(client.peerClosed, "a silent client kept its place")
    pump(until: { receiver.activeConnectionCount == 0 })
    #expect(receiver.activeConnectionCount == 0)
}

@Test func aBrokenProtocolEndsTheConnectionAndNotTheReceiver() throws {
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let receiver = UnixOTLPReceiver(socketPath: sandbox.path, timeLimit: 60)
    defer { receiver.stop() }
    let received = Received()
    try started(receiver, received)

    let broken = try #require(RawClient(path: sandbox.path))
    defer { broken.close() }
    broken.transmit("POST /event HTTP/1.1\r\n\r\n")
    pump(until: { broken.peerClosed })
    #expect(broken.peerClosed, "it was left open")
    #expect(broken.readBytes() == Data(), "it was answered")

    let good = try #require(RawClient(path: sandbox.path))
    defer { good.close() }
    good.transmit(try fixture("claude-stream.bin"))
    pump(until: { !received.all.isEmpty })
    #expect(received.all == [try fixture("claude.bin")])
}

@Test func theShippedReceiverLimitsArePinned() {
    #expect(UnixOTLPReceiver.defaultTimeLimit == 10)
    #expect(UnixOTLPReceiver.maximumConnections == 8)
    #expect(GRPCConnection.maximumBufferedBytes == 4 * 1024 * 1024)
    #expect(UnixOTLPReceiver.defaultSocketPath.hasSuffix(
        "/Library/Application Support/coffee-bar/metrics.sock"))
}

@Test func aConnectionEndsOnlyOnce() throws {
    // Named bug this catches: the timer and the read it cancels both end the
    // connection, so it gives back two places and the cap lets one more in.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let socket = PrivateSocket(path: sandbox.path, maximumConnections: 4)
    defer { socket.stop() }
    final class Count: @unchecked Sendable { var ended = 0 }
    let count = Count()
    try socket.start(onConnection: { connection in
        Exchange.run(connection, timeLimit: 0.2, reader: { _ in .more(send: Data()) },
                     ended: { count.ended += 1 })
    }, onRefused: { $0.cancel() })
    pump(until: { socket.isReady })

    let client = try #require(RawClient(path: sandbox.path))
    defer { client.close() }
    pump(until: { client.peerClosed })
    pump(until: { count.ended > 1 }, seconds: 0.5)
    #expect(count.ended == 1)
}

@Test(arguments: [NWListener.State.failed(.posix(.ENETDOWN)), .waiting(.posix(.ENETDOWN))])
func aListenerThatFailsLaterIsNotReadyAndCanBeStartedAgain(state: NWListener.State) throws {
    // Named bug this catches: the socket file outlives its listener, and only the
    // file was asked. So the app went on saying that it listens, and an agent's
    // work held nothing.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let socket = PrivateSocket(path: sandbox.path, maximumConnections: 4)
    defer { socket.stop() }
    final class Heard: @unchecked Sendable { var ready: [Bool] = [] }
    let heard = Heard()
    func start() throws {
        try socket.start(onConnection: { $0.cancel() }, onRefused: { $0.cancel() },
                         onChange: { heard.ready.append(socket.isReady) })
    }
    try start()
    pump(until: { socket.isReady })
    #expect(heard.ready == [true])

    // No test can make macOS fail a listener, so this calls what macOS calls.
    let handler = try #require(socket.listener?.stateUpdateHandler)
    handler(state)
    #expect(!socket.isReady)
    #expect(heard.ready == [true, false])
    // It is over, so what it says later is not about the next one.
    handler(state)
    #expect(heard.ready == [true, false])

    // This one did not really fail, so it answers until macOS has closed it.
    waitUntilNothingAnswers(at: sandbox.path)
    try start()
    pump(until: { socket.isReady })
    #expect(heard.ready == [true, false, true])
}

@Test func nothingMoreIsReadFromAClientThatDoesNotTakeItsAnswers() throws {
    // Named bug this catches: small frames that each want an answer, from a
    // client that reads none. The answers waited in memory, 80 MB a second.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let socket = PrivateSocket(path: sandbox.path, maximumConnections: 4)
    defer { socket.stop() }
    let answer = Data(repeating: 0x61, count: 8 * 1024 * 1024)
    let read = Received()
    try socket.start(onConnection: { connection in
        Exchange.run(connection, timeLimit: 60, reader: { data in
            read.add(data)
            return read.all.count == 1 ? .more(send: answer) : .close(send: Data("bye".utf8))
        }, ended: {})
    }, onRefused: { $0.cancel() })
    pump(until: { socket.isReady })

    let client = try #require(RawClient(path: sandbox.path))
    defer { client.close() }
    client.transmit("one")
    pump(until: { read.all.count == 1 })
    client.transmit("two")
    pump(until: { read.all.count > 1 }, seconds: 0.5)
    #expect(read.all == [Data("one".utf8)], "it read on with 8 MiB not taken")

    #expect(client.readBytes() == answer + Data("bye".utf8))
    #expect(read.all == [Data("one".utf8), Data("two".utf8)])
}

private final class Kept: Sendable {}

@Test func aFinishedConnectionLetsGoOfWhatItsReaderKept() throws {
    // Named bug this catches: a message carries the account's email address, and
    // the hook listener once kept every request it ever served, because a timer
    // and its connection held on to each other.
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let socket = PrivateSocket(path: sandbox.path, maximumConnections: 4)
    defer { socket.stop() }

    final class Box: @unchecked Sendable { weak var kept: Kept?; var made = 0; var ended = 0 }
    let box = Box()
    try socket.start(onConnection: { connection in
        let kept = Kept()
        box.kept = kept
        box.made += 1
        Exchange.run(connection, timeLimit: 600, reader: { _ in
            withExtendedLifetime(kept) { .close(send: Data("bye".utf8)) }
        }, ended: { box.ended += 1; socket.connectionEnded() })
    }, onRefused: { $0.cancel() })
    pump(until: { socket.isReady })

    let client = try #require(RawClient(path: sandbox.path))
    defer { client.close() }
    client.transmit("hello")
    #expect(client.readBytes() == Data("bye".utf8))
    pump(until: { box.kept == nil && box.ended == 1 })
    #expect(box.made == 1)
    #expect(box.ended == 1)
    #expect(box.kept == nil, "the reader outlived its connection")
}

@Test func whatBecameOfTheSocketIsSaid() throws {
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let receiver = UnixOTLPReceiver(socketPath: sandbox.path)
    let said = Said()
    try receiver.start(onChange: { said.add(receiver.isReady ? "open" : "closed") }) { _ in }
    pump(until: { !said.all.isEmpty })
    receiver.stop()
    pump(until: { false }, seconds: 0.3)
    #expect(said.all == ["open"], "stopping it is not news to whoever stopped it")
    #expect(said.offMain == 0)
}

@Test func aSocketThatMayNotBeMadeIsSaidAndCanBeTriedAgain() throws {
    // The directory lets the lock file be opened and no new file be made, so
    // `start` returns and the bind fails after it.
    let sandbox = SocketSandbox()
    try sandbox.makeDirectory()
    try Data().write(to: URL(fileURLWithPath: sandbox.path + ".lock"))
    #expect(chmod(sandbox.path + ".lock", 0o600) == 0)
    let directory = sandbox.directory.path
    defer { sandbox.remove() }
    try setACL(["+a", "everyone deny add_file"], on: directory)
    defer { try? setACL(["-N"], on: directory) }

    let receiver = UnixOTLPReceiver(socketPath: sandbox.path)
    let said = Said()
    try receiver.start(onChange: { said.add(receiver.isReady ? "open" : "closed") }) { _ in }
    pump(until: { !said.all.isEmpty })
    #expect(said.all == ["closed"])

    try setACL(["-N"], on: directory)
    receiver.stop()
    try receiver.start(onChange: { said.add(receiver.isReady ? "open" : "closed") }) { _ in }
    defer { receiver.stop() }
    pump(until: { said.all.count > 1 })
    #expect(said.all == ["closed", "open"])
}

private func setACL(_ arguments: [String], on path: String) throws {
    let process = try Process.run(URL(fileURLWithPath: "/bin/chmod"), arguments: arguments + [path])
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)
}
