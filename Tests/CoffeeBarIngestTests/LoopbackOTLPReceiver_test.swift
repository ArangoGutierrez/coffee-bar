// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import CoffeeBarIngest

// Codex cannot send metrics to a unix socket, so this one receiver listens on a
// port. Any process and any web page on the Mac can reach a loopback port, and
// so can other users. What keeps them out is the token, and that is what most of
// this file is about.

private let token = "0123456789abcdef0123456789abcdef"

private func fixture(_ name: String) throws -> Data {
    try Data(contentsOf: fixturePath(name))
}

private func fixturePath(_ name: String) -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Fixtures/otlp/\(name)")
}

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

/// Port 0 lets the system choose, so no test takes a port somebody uses.
private func started(_ received: Received = Received(), timeLimit: TimeInterval = 60)
    throws -> (receiver: LoopbackOTLPReceiver, port: UInt16) {
    let receiver = LoopbackOTLPReceiver(port: 0, token: token, timeLimit: timeLimit)
    try receiver.start { received.add($0) }
    pump(until: { receiver.isReady || receiver.failure != nil })
    return (receiver, try #require(receiver.boundPort, "it did not open: \(String(describing: receiver.failure))"))
}

private func run(_ tool: String, _ arguments: [String]) throws -> String {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    try process.run()
    let out = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: out, as: UTF8.self)
}

/// The status, as `curl` reads it. `000` is no answer at all.
private func post(_ file: String, to port: UInt16, path: String = "/v1/metrics",
                  headers: [String], method: String = "POST") throws -> String {
    try run("/usr/bin/curl", ["--silent", "--output", "/dev/null", "--write-out", "%{http_code}",
                              "--max-time", "60", "--noproxy", "*", "-X", method,
                              "--data-binary", "@\(fixturePath(file).path)"]
        + headers.flatMap { ["-H", $0] } + ["http://127.0.0.1:\(port)\(path)"])
}

@Test func anExportWithTheTokenIsDelivered() throws {
    let received = Received()
    let (receiver, port) = try started(received)
    defer { receiver.stop() }

    #expect(try post("codex.bin", to: port, headers: ["x-coffee-bar-token: \(token)"]) == "200")
    // The name of a header has no case.
    #expect(try post("codex.bin", to: port, headers: ["X-Coffee-Bar-Token: \(token)"]) == "200")
    pump(until: { received.all.count == 2 })
    let expected = try fixture("codex.bin")
    #expect(received.all == [expected, expected])
    #expect(received.deliveredOffMain == 0)
}

@Test func anExportWithoutTheExactTokenIsRefused() throws {
    let received = Received()
    let (receiver, port) = try started(received)
    defer { receiver.stop() }

    // The token is 0123456789abcdef twice.
    let wrong: [String] = [
        "", "0", "0123456789abcdef", "0123456789abcdef0123456789abcde",
        "0123456789abcdef0123456789abcdef0", "1123456789abcdef0123456789abcdef",
        "0123456789abcdef0123456789abcdee", "0123456789ABCDEF0123456789ABCDEF",
        "00000000000000000000000000000000",
    ]
    for value in wrong {
        let status = try post("codex.bin", to: port, headers: ["x-coffee-bar-token: \(value)"])
        #expect(status == "401", "\(value)")
    }
    #expect(try post("codex.bin", to: port, headers: []) == "401")
    #expect(try post("codex.bin", to: port, headers: ["authorization: Bearer \(token)"]) == "401")
    #expect(received.all.isEmpty)
}

@Test func aWebPageIsRefusedEvenWithTheToken() throws {
    // Named bug this catches: a page the user has open posting numbers here. A
    // browser puts `Origin` on every such request and a page cannot remove it.
    let received = Received()
    let (receiver, port) = try started(received)
    defer { receiver.stop() }
    for origin in ["https://example.com", "null", "http://127.0.0.1:\(port)"] {
        #expect(try post("codex.bin", to: port,
                         headers: ["x-coffee-bar-token: \(token)", "Origin: \(origin)"]) == "403")
    }
    #expect(received.all.isEmpty)
}

@Test func anythingButOneExportIsRefusedByName() throws {
    let received = Received()
    let (receiver, port) = try started(received)
    defer { receiver.stop() }
    let header = ["x-coffee-bar-token: \(token)"]
    #expect(try post("codex.bin", to: port, path: "/v1/logs", headers: header) == "404")
    #expect(try post("codex.bin", to: port, path: "/v1/metrics/", headers: header) == "404")
    #expect(try post("codex.bin", to: port, headers: header, method: "PUT") == "405")
    #expect(try post("codex.bin", to: port, headers: header + ["Content-Encoding: gzip"]) == "415")
    // The path and the method say nothing to somebody without the token.
    #expect(try post("codex.bin", to: port, path: "/v1/logs", headers: []) == "401")
    #expect(received.all.isEmpty)
}

@Test func aBodyIsNotAwaitedFromSomebodyWhoIsRefused() throws {
    // Named bug this catches: another user of the Mac filling this app's memory
    // with bodies it reads to the end before it looks at who sent them.
    let (receiver, port) = try started()
    defer { receiver.stop() }

    func answer(_ request: String) throws -> String {
        let client = try #require(RawClient(loopbackPort: port))
        defer { client.close() }
        client.transmit(request)
        return client.readResponse()
    }
    let head = "POST /v1/metrics HTTP/1.1\r\nHost: 127.0.0.1\r\n"
    #expect(try answer(head + "Content-Length: 1000\r\n\r\n")
        == "HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
    // 4 MiB for the headers and the body together.
    let allowed = head + "x-coffee-bar-token: \(token)\r\n"
    let tooLarge = try answer(allowed + "Content-Length: 4194305\r\n\r\n")
    #expect(tooLarge.hasPrefix("HTTP/1.1 413 "), "\(tooLarge)")
    let noLength = try answer(allowed + "\r\n")
    #expect(noLength.hasPrefix("HTTP/1.1 400 "), "\(noLength)")
}

@Test func thePortIsOnLoopbackAndNowhereElse() throws {
    // `netstat` reads the kernel's own list, so this does not depend on what
    // the receiver says about itself. A port on `*` can be reached from the
    // network, and nothing else in this suite would notice.
    let (receiver, port) = try started()
    defer { receiver.stop() }
    var listening: [String] = []
    for line in try run("/usr/sbin/netstat", ["-an", "-p", "tcp"]).split(separator: "\n") {
        let fields: [String] = line.split(separator: " ").map { String($0) }
        guard fields.count > 3, fields.last == "LISTEN", fields[3].hasSuffix(".\(port)") else { continue }
        listening.append(fields[3])
    }
    #expect(listening == ["127.0.0.1.\(port)"])
}

@Test func aTakenPortIsReportedAndCanBeTriedAgain() throws {
    let (first, port) = try started()
    let received = Received()
    // The side that closes first keeps the address for half a minute. A restarted
    // app must get its port back all the same. `curl` would close first.
    let client = try #require(RawClient(loopbackPort: port))
    let body = try fixture("codex.bin")
    client.transmit("POST /v1/metrics HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/x-protobuf\r\n"
        + "x-coffee-bar-token: \(token)\r\nContent-Length: \(body.count)\r\n\r\n")
    client.transmit(body)
    #expect(client.readResponse().hasPrefix("HTTP/1.1 200 "))
    client.close()
    #expect(try run("/usr/sbin/netstat", ["-an", "-p", "tcp"]).split(separator: "\n").contains {
        let parts = $0.split(separator: " ")
        return parts.count > 5 && parts[3] == "127.0.0.1.\(port)" && parts[5] == "TIME_WAIT"
    }, "the receiver did not close first, so this proves nothing about its address")
    let second = LoopbackOTLPReceiver(port: port, token: token, timeLimit: 60)
    defer { second.stop() }
    try second.start { received.add($0) }
    pump(until: { second.failure != nil })
    #expect(second.failure == .portTaken(port))
    #expect(!second.isReady)
    #expect(second.boundPort == nil)

    first.stop()
    #expect(!first.isReady)
    pump(until: {
        // It keeps the port for a moment after `stop`.
        if second.failure != nil { try? second.start { received.add($0) } }
        Thread.sleep(forTimeInterval: 0.1)
        return second.isReady
    }, seconds: 10)
    #expect(second.isReady)
    #expect(second.failure == nil)
    #expect(try post("codex.bin", to: port, headers: ["x-coffee-bar-token: \(token)"]) == "200")
}

@Test func whatBecameOfAPortIsSaidOnce() throws {
    // The system answers after `start` returned. Without this a user who picks a
    // taken port sees nothing until the next refresh, half a minute later.
    let said = Said()
    let first = LoopbackOTLPReceiver(port: 0, token: token, timeLimit: 60)
    try first.start(onChange: { said.add(first.isReady ? "open" : "\(first.failure as Any)") }) { _ in }
    pump(until: { !said.all.isEmpty })
    #expect(said.all == ["open"])
    let port = try #require(first.boundPort)

    let second = LoopbackOTLPReceiver(port: port, token: token, timeLimit: 60)
    let refused = Said()
    try second.start(onChange: { refused.add(second.failure == .portTaken(port) ? "taken" : "?") }) { _ in }
    pump(until: { !refused.all.isEmpty })
    first.stop()
    pump(until: { false }, seconds: 0.3)
    #expect(refused.all == ["taken"])
    #expect(said.all == ["open"], "stopping it is not news to whoever stopped it")
    #expect(said.offMain + refused.offMain == 0)
}

@Test func startingTwiceIsRefused() throws {
    let (receiver, port) = try started()
    defer { receiver.stop() }
    #expect(throws: OTLPReceiverError.alreadyStarted) { try receiver.start { _ in } }
    #expect(receiver.boundPort == port)
}

private func strangers(_ count: Int, at receiver: LoopbackOTLPReceiver, _ port: UInt16) throws -> [RawClient] {
    try (0..<count).map { index in
        let client = try #require(RawClient(loopbackPort: port))
        // One by one, so that the first one here is the first one there.
        pump(until: { receiver.activeConnectionCount == min(index + 1, 16) })
        return client
    }
}

@Test func strangersCannotKeepAnExportOut() throws {
    // Named bug this catches: another user of the Mac opens connections, says
    // nothing, and every count of Codex is lost while the port reads as open.
    let received = Received()
    let (receiver, port) = try started(received)
    defer { receiver.stop() }
    let silent = try strangers(16, at: receiver, port)
    defer { silent.forEach { $0.close() } }
    #expect(receiver.activeConnectionCount == 16)

    #expect(try post("codex.bin", to: port, headers: ["x-coffee-bar-token: \(token)"]) == "200")
    #expect(received.all.count == 1)
    // The one that said nothing for longest made room.
    #expect(silent[0].peerClosed)
    #expect(!silent[1].peerClosed)
}

@Test func whoShowedTheTokenIsNotPushedOut() throws {
    let received = Received()
    let (receiver, port) = try started(received)
    defer { receiver.stop() }
    let head = "POST /v1/metrics HTTP/1.1\r\nx-coffee-bar-token: \(token)\r\nContent-Length: 2\r\n\r\n"
    let known = try (0..<8).map { index in
        let client = try #require(RawClient(loopbackPort: port))
        client.transmit(head + "a")
        pump(until: { receiver.activeConnectionCount == index + 1 })
        return client
    }
    defer { known.forEach { $0.close() } }
    pump(until: { receiver.knownConnectionCount == 8 })
    #expect(receiver.knownConnectionCount == 8)

    // Each of these may hold 4 MiB, so there is a limit for them too.
    let ninth = try #require(RawClient(loopbackPort: port))
    defer { ninth.close() }
    ninth.transmit(head + "a")
    #expect(ninth.readResponse().hasPrefix("HTTP/1.1 503 "))

    let silent = try (0..<17).map { _ in try #require(RawClient(loopbackPort: port)) }
    defer { silent.forEach { $0.close() } }
    pump(until: { silent[0].peerClosed })
    #expect(silent[0].peerClosed)
    known.forEach { $0.transmit("b") }
    pump(until: { received.all.count == 8 })
    #expect(received.all == Array(repeating: Data("ab".utf8), count: 8))
}

@Test func silentConnectionsAreEnded() throws {
    let (receiver, port) = try started(timeLimit: 0.5)
    defer { receiver.stop() }
    let clients = try (0..<3).map { _ in try #require(RawClient(loopbackPort: port)) }
    defer { clients.forEach { $0.close() } }
    pump(until: { clients.allSatisfy { $0.peerClosed } })
    #expect(clients.allSatisfy { $0.peerClosed })
    pump(until: { receiver.activeConnectionCount == 0 })
    #expect(receiver.activeConnectionCount == 0)
}

@Test func headersWithoutAnEndAreRefusedEarly() throws {
    let (receiver, port) = try started()
    defer { receiver.stop() }
    let client = try #require(RawClient(loopbackPort: port))
    defer { client.close() }
    client.transmit("POST /v1/metrics HTTP/1.1\r\n" + String(repeating: ":\r\n", count: 8_000))
    #expect(client.readResponse().hasPrefix("HTTP/1.1 413 "))
}

@Test func theFramerFindsAHeaderByName() {
    var framer = HTTPRequestFramer()
    _ = framer.append(Data("POST / HTTP/1.1\r\nX-One: 1".utf8))
    #expect(!framer.hasHeaders)
    #expect(framer.value(ofHeader: "x-one") == nil, "the header block has not ended")
    _ = framer.append(Data("23 \r\nX-Empty:\r\nX-One: later\r\nContent-Length: 4\r\n\r\nx-body: 9".utf8))
    #expect(framer.hasHeaders)
    #expect(framer.value(ofHeader: "x-one") == "123")
    #expect(framer.value(ofHeader: "x-empty") == "")
    #expect(framer.value(ofHeader: "x-two") == nil)
    #expect(framer.value(ofHeader: "x-body") == nil, "that is the body")
}
