// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The part of HTTP/2 and gRPC that one metrics export uses, with no I/O.
///
/// Claude Code can send metrics to a unix socket only over gRPC, and a library
/// for that would be this app's first dependency. An export is one request with
/// one message and an empty answer, so this reads frames, joins each message and
/// answers it. It never decodes a request's headers: the socket belongs to one
/// user and serves one method, so they decide nothing.
///
/// Once everything asked is answered it says goodbye. The client then closes
/// and opens a new connection for its next export a minute later, and no
/// connection stays open in between.
struct GRPCConnection {

    struct Step {
        /// What to answer now. Empty when there is nothing to say.
        var send = Data()
        /// The messages that became complete, in that order.
        var messages: [Data] = []
        /// The client broke the protocol or a limit. Nothing more is read.
        var closes = false
    }

    /// The most one connection may hold of messages that are not complete.
    /// The largest export measured is 200 KB.
    static let maximumBufferedBytes = 4 * 1024 * 1024
    private static let maximumFrameBytes = 16_384
    private static let maximumHeaderBytes = 65_536
    private static let maximumStreams = 16

    private static let preface = Array("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n".utf8)
    private static let frameHeaderBytes = 9

    private enum Kind {
        static let data: UInt8 = 0, headers: UInt8 = 1, reset: UInt8 = 3, settings: UInt8 = 4
        static let push: UInt8 = 5, ping: UInt8 = 6, goAway: UInt8 = 7, window: UInt8 = 8
        static let continuation: UInt8 = 9
    }

    private enum Flag {
        static let acknowledge: UInt8 = 0x1, endStream: UInt8 = 0x1
        static let endHeaders: UInt8 = 0x4, padded: UInt8 = 0x8
    }

    private enum Status {
        static let ok = "0", invalidArgument = "3", unimplemented = "12"
    }

    private struct Headers {
        let stream: Int
        let endsStream: Bool
        var bytes: Int
    }

    /// Bytes of a frame that has not arrived whole. Readable for the tests.
    private(set) var pending: [UInt8] = []
    private var greeted = false
    private var saidGoodbye = false
    private var lastStream = 0
    /// What each open stream has sent so far.
    private var bodies: [Int: [UInt8]] = [:]
    private var buffered = 0
    /// Headers still waiting for their last frame. Nothing may come between.
    private var headers: Headers?

    mutating func receive(_ data: Data) -> Step {
        var step = Step()
        pending += data

        var at = 0
        if !greeted {
            let expected = Self.preface
            guard expected.starts(with: pending.prefix(expected.count)) else { return close(step) }
            guard pending.count >= expected.count else { return step }
            greeted = true
            at = expected.count
            step.send += Self.frame(Kind.settings, Self.number(3, bytes: 2)
                                    + Self.number(Self.maximumStreams, bytes: 4))
        }

        while !saidGoodbye, pending.count - at >= Self.frameHeaderBytes {
            let length = Int(pending[at]) << 16 | Int(pending[at + 1]) << 8 | Int(pending[at + 2])
            // Refused on its announcement. Waiting for the body would buffer it.
            guard length <= Self.maximumFrameBytes else { return close(step) }
            let start = at + Self.frameHeaderBytes
            guard pending.count - start >= length else { break }
            let stream = pending[at + 5..<start].reduce(0) { $0 << 8 | Int($1) } & 0x7fff_ffff
            guard read(pending[at + 3], flags: pending[at + 4], stream: stream,
                       pending[start..<start + length], into: &step) else { return close(step) }
            at = start + length
        }
        pending = saidGoodbye ? [] : Array(pending[at...])
        return step
    }

    private mutating func close(_ step: Step) -> Step {
        var step = step
        step.closes = true
        pending = []
        bodies = [:]
        return step
    }

    // MARK: - Reading a frame

    /// `false` when the frame may not be there.
    private mutating func read(_ kind: UInt8, flags: UInt8, stream: Int,
                               _ payload: ArraySlice<UInt8>, into step: inout Step) -> Bool {
        if var open = headers {
            guard kind == Kind.continuation, stream == open.stream else { return false }
            open.bytes += payload.count
            guard open.bytes <= Self.maximumHeaderBytes else { return false }
            headers = open
            if flags & Flag.endHeaders != 0 { finishHeaders(open, into: &step) }
            return true
        }

        switch kind {
        case Kind.data:
            return readData(flags: flags, stream: stream, payload, into: &step)

        case Kind.headers:
            let endsStream = flags & Flag.endStream != 0
            if bodies[stream] != nil {
                // Only the end of a request may follow what it opened with.
                guard endsStream else { return false }
            } else {
                guard stream % 2 == 1, stream > lastStream,
                      bodies.count < Self.maximumStreams else { return false }
                lastStream = stream
                bodies[stream] = []
            }
            let started = Headers(stream: stream, endsStream: endsStream, bytes: payload.count)
            headers = started
            if flags & Flag.endHeaders != 0 { finishHeaders(started, into: &step) }
            return true

        case Kind.reset:
            buffered -= bodies.removeValue(forKey: stream)?.count ?? 0
            return true

        case Kind.settings:
            guard stream == 0, payload.count % 6 == 0 else { return false }
            if flags & Flag.acknowledge == 0 {
                step.send += Self.frame(Kind.settings, flags: Flag.acknowledge)
            }
            return true

        case Kind.ping:
            guard stream == 0, payload.count == 8 else { return false }
            if flags & Flag.acknowledge == 0 {
                step.send += Self.frame(Kind.ping, flags: Flag.acknowledge, Data(payload))
            }
            return true

        case Kind.push, Kind.continuation:
            return false

        default:
            // Credit for answers of a few bytes, priorities, the client's own
            // goodbye, and kinds that must be ignored when they are not known.
            return true
        }
    }

    private mutating func finishHeaders(_ finished: Headers, into step: inout Step) {
        headers = nil
        if finished.endsStream { answer(finished.stream, into: &step) }
    }

    private mutating func readData(flags: UInt8, stream: Int, _ payload: ArraySlice<UInt8>,
                                   into step: inout Step) -> Bool {
        guard bodies[stream] != nil else { return false }
        var content = payload
        if flags & Flag.padded != 0 {
            guard let padding = content.popFirst(), Int(padding) <= content.count else { return false }
            content = content.dropLast(Int(padding))
        }
        buffered += content.count
        guard buffered <= Self.maximumBufferedBytes else { return false }
        bodies[stream]?.append(contentsOf: content)

        // Room for as much again. Without it a client stops after 65,535 bytes.
        // The connection's room is shared, so it is given back at the end too.
        let ends = flags & Flag.endStream != 0
        if !payload.isEmpty {
            let credit = Self.number(payload.count, bytes: 4)
            step.send += Self.frame(Kind.window, credit)
            if !ends { step.send += Self.frame(Kind.window, stream: stream, credit) }
        }
        if ends { answer(stream, into: &step) }
        return true
    }

    // MARK: - Answering

    private mutating func answer(_ stream: Int, into step: inout Step) {
        let body = bodies.removeValue(forKey: stream) ?? []
        buffered -= body.count

        // One byte that says whether it is compressed, four with the length.
        if body.first == 1 {
            step.send += Self.refusal(stream, Status.unimplemented)
        } else if body.count >= 5, body[0] == 0,
                  body[1..<5].reduce(0, { $0 << 8 | Int($1) }) == body.count - 5 {
            step.messages.append(Data(body[5...]))
            step.send += Self.acceptance(stream)
        } else {
            step.send += Self.refusal(stream, Status.invalidArgument)
        }

        if bodies.isEmpty {
            step.send += Self.frame(Kind.goAway, Self.number(lastStream, bytes: 4)
                                    + Self.number(0, bytes: 4))
            saidGoodbye = true
        }
    }

    private static func acceptance(_ stream: Int) -> Data {
        frame(Kind.headers, flags: Flag.endHeaders, stream: stream, responseHeaders)
            + frame(Kind.data, stream: stream, Data(count: 5))
            + frame(Kind.headers, flags: Flag.endHeaders | Flag.endStream, stream: stream,
                    literal("grpc-status", Status.ok))
    }

    private static func refusal(_ stream: Int, _ status: String) -> Data {
        frame(Kind.headers, flags: Flag.endHeaders | Flag.endStream, stream: stream,
              responseHeaders + literal("grpc-status", status))
    }

    /// `0x88` is `:status: 200` in the table every HTTP/2 peer has.
    private static let responseHeaders = Data([0x88]) + literal("content-type", "application/grpc")

    /// A header in plain text that neither side has to remember. Its name and
    /// value are shorter than 127 bytes, which is all this encoding covers.
    private static func literal(_ name: String, _ value: String) -> Data {
        Data([0, UInt8(name.utf8.count)]) + Data(name.utf8)
            + [UInt8(value.utf8.count)] + Data(value.utf8)
    }

    private static func number(_ value: Int, bytes: Int) -> Data {
        Data((0..<bytes).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
    }

    private static func frame(_ kind: UInt8, flags: UInt8 = 0, stream: Int = 0,
                              _ payload: Data = Data()) -> Data {
        number(payload.count, bytes: 3) + [kind, flags] + number(stream, bytes: 4) + payload
    }
}
