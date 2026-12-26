// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Testing
import Foundation
import CoffeeBarCore
@testable import CoffeeBarIngest

/// Keeps what the listener was asked, and answers what it was told to.
private final class Desk: @unchecked Sendable {
    private let lock = NSLock()
    private var heard: [ControlRequest] = []
    private var offMain = 0
    private let answer: ControlAnswer?

    init(_ answer: ControlAnswer?) { self.answer = answer }

    var requests: [ControlRequest] { lock.lock(); defer { lock.unlock() }; return heard }
    var askedOffTheMainThread: Int { lock.lock(); defer { lock.unlock() }; return offMain }

    var handler: @Sendable (ControlRequest) -> ControlAnswer? {
        { [self] request in
            lock.lock(); defer { lock.unlock() }
            heard.append(request)
            if !Thread.isMainThread { offMain += 1 }
            return answer
        }
    }
}

private func call(_ target: String, _ body: String, method: String = "POST") -> String {
    "\(method) \(target) HTTP/1.1\r\nHost: localhost\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
}

private let goodHold = #"{"id":"7f3a","holder":"Codex","reason":"release build","seconds":600,"pid":41}"#

/// Runs `body` against a listener with this desk behind it.
private func serving(_ desk: Desk?, _ body: (String, CollectedOrigins) throws -> Void) throws {
    let sandbox = SocketSandbox()
    defer { sandbox.remove() }
    let events = CollectedOrigins()
    let listener = UnixSocketIngestListener(socketPath: sandbox.path)
    defer { listener.stop() }
    if let desk { listener.serveControl(desk.handler) }
    try listener.start { tool, event in events.record(tool, event) }
    try requireReady(listener)
    try body(sandbox.path, events)
}

private func object(in response: String) throws -> [String: String] {
    let parsed = try JSONSerialization.jsonObject(with: Data(try #require(bodyText(of: response)).utf8))
    return try #require(parsed as? [String: Any]).mapValues { "\($0)" }
}

@Test func aRequestToHoldReachesTheAppAndItsAnswerComesBack() throws {
    let desk = Desk(.granted(id: "7f3a", seconds: 600, lidCausesSleep: nil))
    try serving(desk) { path, events in
        let response = try rawExchange(call("/hold", goodHold), to: path)
        #expect(response.hasPrefix("HTTP/1.1 200 OK\r\n"), "\(response)")
        #expect(headerBlock(of: response).contains("Content-Type: application/json"))
        #expect(try object(in: response) == ["result": "granted", "id": "7f3a", "seconds": "600"])

        #expect(desk.requests == [.hold(try LeaseRequest(id: "7f3a", holder: "Codex", reason: "release build",
                                                         seconds: 600, pid: 41))])
        // `ServingModel` asserts that it is on the main actor, and traps if not.
        #expect(desk.askedOffTheMainThread == 0)
        #expect(events.count == 0, "a request is not an event of an agent")
    }
}

@Test func aRefusalIsAnAnswerAndSaysWhy() throws {
    let desk = Desk(.refused(.floor, charge: 12, floor: 15))
    try serving(desk) { path, _ in
        let response = try rawExchange(call("/hold", goodHold), to: path)
        #expect(response.hasPrefix("HTTP/1.1 200 OK\r\n"), "\(response)")
        #expect(try object(in: response) == ["result": "refused", "because": "floor", "charge": "12", "floor": "15"])
    }
}

@Test func aRequestToReleaseNamesOneLease() throws {
    let desk = Desk(.released)
    try serving(desk) { path, _ in
        let response = try rawExchange(call("/release", #"{"id":"7f3a"}"#), to: path)
        #expect(try object(in: response) == ["result": "released"])
        #expect(desk.requests == [.release(id: "7f3a")])
    }
}

@Test(arguments: [
    ("/hold", "not json", "This is not a request coffee-bar knows."),
    ("/hold", #"{"id":"a","holder":"Codex","seconds":600}"#, "This is not a request coffee-bar knows."),
    ("/hold", #"{"id":"a","holder":"Codex","reason":"x","seconds":20000}"#, "The time must be 60 to 14400 seconds."),
    ("/release", "{}", "This is not a request coffee-bar knows."),
])
func aRequestThatCannotBeReadIsRefusedWithTheReason(_ target: String, _ body: String, _ words: String) throws {
    let desk = Desk(.released)
    try serving(desk) { path, _ in
        let response = try rawExchange(call(target, body), to: path)
        #expect(response.hasPrefix("HTTP/1.1 400 Bad Request\r\n"), "\(response)")
        #expect(try object(in: response) == ["result": "invalid", "problem": words])
        #expect(desk.requests.isEmpty)
    }
}

@Test func whatTheAppCallsInvalidIsABadRequestToo() throws {
    // A process number that nobody has is only known to be wrong in the app.
    try serving(Desk(.invalid("There is no process 41."))) { path, _ in
        let response = try rawExchange(call("/hold", goodHold), to: path)
        #expect(response.hasPrefix("HTTP/1.1 400 Bad Request\r\n"), "\(response)")
        #expect(try object(in: response) == ["result": "invalid", "problem": "There is no process 41."])
    }
}

@Test(arguments: ["/hold", "/release"], ["GET", "PUT", "DELETE", "post"])
func theControlRoutesTakePostAndNothingElse(_ target: String, _ method: String) throws {
    let desk = Desk(.released)
    try serving(desk) { path, _ in
        let response = try rawExchange(call(target, goodHold, method: method), to: path)
        #expect(response.hasPrefix("HTTP/1.1 405 Method Not Allowed\r\n"), "\(response)")
        #expect(headerBlock(of: response).contains("Allow: POST"))
        expectCarriesNoBody(response, "the 405 \(method) draws")
        #expect(desk.requests.isEmpty)
    }
}

@Test func aControlRouteWithNothingBehindItSaysSo() throws {
    for desk in [nil, Desk(nil)] {
        try serving(desk) { path, _ in
            let response = try rawExchange(call("/hold", goodHold), to: path)
            #expect(response.hasPrefix("HTTP/1.1 503 Service Unavailable\r\n"), "\(response)")
            expectCarriesNoBody(response, "a control route nobody answers")
        }
    }
}

@Test(arguments: ["/hold/", "/hold?id=a", "/HOLD", "/leases"])
func aRouteThisBuildDoesNotHaveIsNotFoundAndHasNoBody(_ target: String) throws {
    // This is how a newer command recognises an older app.
    try serving(Desk(.released)) { path, _ in
        let response = try rawExchange(call(target, goodHold), to: path)
        #expect(response.hasPrefix("HTTP/1.1 404 Not Found\r\n"), "\(response)")
        expectCarriesNoBody(response, "a route nobody serves")
    }
}
