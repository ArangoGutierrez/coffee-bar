// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Reassembles one HTTP request from however many pieces the socket delivers.
///
/// A spike against `curl 8.7.1` delivered a 216-byte request in a single
/// receive. That is a property of one small request on one machine, not a
/// guarantee, so this type accumulates and reports `needMore` until the body is
/// complete.
///
/// Only what design §4 needs: a POST with a `Content-Length` body. No chunked
/// encoding, no keep-alive, no pipelining. The client is `curl --unix-socket`
/// from a hook the user pasted in.
struct HTTPRequestFramer {

    /// The largest request accepted, headers included.
    ///
    /// Design §4.1 is explicit that a same-user process can post here. A cap
    /// stops it pinning unbounded memory in a menu-bar app. That intent is
    /// unchanged; only the number moved.
    ///
    /// It moved because 64 KiB dropped real traffic. Measured end to end against
    /// this listener with `/usr/bin/curl`: a `Stop` body of 65,386 bytes
    /// returned 204, and one of 65,387 bytes returned 413 and was never
    /// delivered. A reply carrying a large code block passes 64 KiB routinely,
    /// and design §7.1 already measured 2747 characters of reply text in an
    /// ORDINARY one.
    ///
    /// The refusal was worse than the loss. The documented hook command had no
    /// `--fail`, so curl exited 0 and printed nothing, the event vanished with
    /// no signal anywhere, and the session never left `.working` — which means
    /// the hold never released. `docs/V0.1-ACCEPTANCE.md` now carries
    /// `--fail-with-body` so a refusal is at least visible.
    ///
    /// The cap counts HEADERS, which is why the measured body threshold sits
    /// about 150 bytes under this number rather than on it.
    ///
    /// `UnixSocketIngestListener.receiveChunkBytes` is deliberately NOT this
    /// value. See the comment there.
    static let maximumBytes = 1_048_576

    /// The most the header block may take of that.
    ///
    /// Every question about a header reads the whole block, on the main thread
    /// and before anybody knows who sent it. `curl` sends about 200 bytes and
    /// Codex about 300.
    static let maximumHeaderBytes = 16_384

    enum Outcome: Equatable {
        case needMore
        case body(Data)
        case tooLarge
        case malformed
    }

    private static let terminator = Data("\r\n\r\n".utf8)

    private let limit: Int
    private var buffer = Data()
    private var headerBlock: Data?

    /// `maximumBytes` is the hook channel's cap. The metrics receiver has its own.
    init(maximumBytes: Int = HTTPRequestFramer.maximumBytes) {
        limit = maximumBytes
    }

    /// True once the headers have arrived and declare a length.
    var hasHeaders: Bool { bodyBounds != nil }

    /// The first header with this name, or `nil` while the headers are not whole.
    /// `name` is in lower case.
    func value(ofHeader name: String) -> String? {
        headerBlock.flatMap { Self.value(of: name, in: $0) }
    }

    // Test seams count the actual search range and completed header parses.
    private(set) var headerScanBytes = 0
    private(set) var headerParseCount = 0
    private var nextHeaderScan = 0
    private var bodyBounds: (start: Int, length: Int)?

    /// The path the client posted to, once the header block has arrived.
    ///
    /// This is how coffee-bar learns which agent tool sent the payload:
    /// `AgentTool.declared(byEndpoint:)` turns it into an origin. The user
    /// pastes a different hook command per tool, so the sender declares itself
    /// here, in the one place a payload's own bytes cannot.
    ///
    /// `nil` until the headers are complete, and `nil` for a request line this
    /// type cannot parse. Both mean the same thing to the caller — no tool was
    /// declared — and the caller refuses rather than guessing.
    private(set) var requestTarget: String?

    /// The method the client used, once the header block has arrived.
    ///
    /// Reported with its case INTACT. RFC 9110 §9.1 makes methods
    /// case-sensitive, so `post` is not `POST` and this type must not decide
    /// otherwise on the caller's behalf. Contrast `contentLength(in:)` below,
    /// which lowercases because §5.1 makes FIELD NAMES case-insensitive; the two
    /// are correctly different.
    ///
    /// Surfaced because the hook command this project documents specifies
    /// `-X POST` everywhere and nothing could enforce it: the method was parsed
    /// and dropped on the floor. Framing does not depend on it — a request is
    /// framed the same way whatever the verb — so what to do about a method is
    /// the caller's decision, not this type's.
    ///
    /// `nil` under exactly the conditions `requestTarget` is `nil`, because both
    /// come from the same parse of the same line.
    private(set) var requestMethod: String?

    mutating func append(_ chunk: Data) -> Outcome {
        buffer.append(chunk)
        if buffer.count > limit { return .tooLarge }

        if bodyBounds == nil {
            // Only the final three bytes can start a terminator split across
            // chunks. Search those and the new bytes once per append.
            let scanRange = nextHeaderScan..<buffer.endIndex
            headerScanBytes += scanRange.count
            guard let separator = buffer.range(of: Self.terminator, in: scanRange) else {
                nextHeaderScan = max(0, buffer.count - (Self.terminator.count - 1))
                return buffer.count < Self.maximumHeaderBytes + Self.terminator.count ? .needMore : .tooLarge
            }
            guard separator.lowerBound <= Self.maximumHeaderBytes else { return .tooLarge }

            let headers = buffer[..<separator.lowerBound]
            headerBlock = Data(headers)
            headerParseCount += 1
            // One parse yields both fields, so their validity agrees.
            let line = Self.requestLine(in: headers)
            requestMethod = line?.method
            requestTarget = line?.target

            // A negative length would put bodyEnd before bodyStart and trap.
            // Zero is valid for a body-less request.
            guard let length = Self.contentLength(in: headers), length >= 0 else {
                return .malformed
            }

            // Refuse an oversized declared length before buffering its body.
            guard length <= limit else { return .tooLarge }
            bodyBounds = (separator.upperBound, length)
        }

        // `separator.upperBound` already sits past the four terminator bytes.
        guard let (bodyStart, length) = bodyBounds else { return .malformed }
        let available = buffer.distance(from: bodyStart, to: buffer.endIndex)
        guard available >= length else { return .needMore }

        // Exactly `length` bytes, never everything that arrived: a pipelined
        // second request would otherwise be concatenated into the first body.
        let bodyEnd = buffer.index(bodyStart, offsetBy: length)
        return .body(Data(buffer[bodyStart..<bodyEnd]))
    }

    /// The method and target from the first line of `headers`, or `nil`.
    ///
    /// RFC 9112 §3 fixes the request line as three space-separated fields:
    /// method, target, version. The arity is checked rather than assumed —
    /// splitting and reaching for component 1 with no check returns the METHOD
    /// as the target for a one-field line, and that string would then be handed
    /// to the origin lookup as if the client had declared it.
    ///
    /// Anything else is `nil`, which the caller treats as no declaration at all.
    /// Both fields are returned together so that guard covers the PAIR: a method
    /// surviving a line whose target did not would let the caller refuse a
    /// malformed request on the grounds of its verb, which is a different
    /// answer to a different question.
    private static func requestLine(in headers: Data) -> (method: String, target: String)? {
        guard let text = String(data: headers, encoding: .utf8),
              let line = text.split(separator: "\r\n", maxSplits: 1).first
        else { return nil }
        let fields = line.split(separator: " ")
        guard fields.count == 3 else { return nil }
        return (String(fields[0]), String(fields[1]))
    }

    /// RFC 9110 makes field names case-insensitive, so the match is lowercased.
    ///
    /// Returns `nil` for an absent header, for text that is not a number, and
    /// for a number too large for `Int` — `Int("99999999999999999999")` is `nil`
    /// rather than a wrapped value. Every one of those lands the caller on
    /// `.malformed`.
    private static func contentLength(in headers: Data) -> Int? {
        value(of: "content-length", in: headers).flatMap { Int($0) }
    }

    private static func value(of name: String, in headers: Data) -> String? {
        guard let text = String(data: headers, encoding: .utf8) else { return nil }
        for line in text.split(separator: "\r\n") {
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2,
                  parts[0].trimmingCharacters(in: .whitespaces).lowercased() == name
            else { continue }
            return parts[1].trimmingCharacters(in: .whitespaces)
        }
        return nil
    }
}
