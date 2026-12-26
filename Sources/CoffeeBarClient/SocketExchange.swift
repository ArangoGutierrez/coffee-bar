// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Darwin

/// One request to a running coffee-bar, and its answer.
///
/// **No `Network.framework`, no dependency beyond `CoffeeBarCore`.** A hook runs
/// on every tool call, so process start-up is the dominant cost and the budget
/// is 50 ms. Raw `socket(2)`/`connect(2)`/`write(2)`/`read(2)` it is.
///
/// Every wait takes what is LEFT of one deadline, so the total cannot grow with
/// the number of steps.
public enum SocketExchange {

    public enum Outcome: Equatable, Sendable {
        case answered(Data)
        /// Nothing listens there. coffee-bar not running is the normal state.
        case nobodyThere
        /// This process may not connect. That is what a sandbox looks like.
        case blocked
        /// Somebody listens and said nothing in time. The request may well have
        /// been taken: only the confirmation is missing.
        case noAnswer
    }

    /// How much of the answer the caller needs.
    public enum Answer: Sendable {
        /// Stops at the first line, so that a hook does not wait for the rest.
        case statusLine
        /// Reads until the other side closes.
        case whole

        var maximumBytes: Int {
            switch self {
            case .statusLine: return 256
            case .whole: return 1_048_576
            }
        }
    }

    /// Sends `request` to the socket at `path` and waits for the answer.
    ///
    /// `answerWithin` starts once the request is written, for a caller that has
    /// done its work by then.
    public static func send(_ request: Data, to path: String, connectWithin: TimeInterval,
                            until deadline: DispatchTime, answerWithin: TimeInterval? = nil,
                            reading: Answer = .whole) -> Outcome {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        if descriptor < 0 { return .nobodyThere }
        defer { Darwin.close(descriptor) }

        // Writing to a socket whose peer has closed raises SIGPIPE, and no exit
        // code survives a signal. The listener DOES close early: it answers 413 on
        // the declared length, before the body has arrived. Without this a large
        // payload kills this process and the agent sees a failed hook.
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))

        if let failure = connect(descriptor, to: path, until: min(deadline, .now() + connectWithin)) {
            return failure
        }

        write(request, to: descriptor, until: deadline)

        // A write that stopped short is NOT a reason to leave. The listener
        // refuses an over-cap request on the DECLARED length, before the body
        // arrives: it answers 413 and closes while this process is still writing,
        // so the write fails with EPIPE and the answer is already sitting in the
        // receive buffer. Leaving here threw that answer away, and the user saw
        // nothing at all of a payload that was never stored.
        //
        // Measured, not reasoned about: the end-to-end test for the cap failed on
        // an empty stderr until this stopped exiting early.

        // Half-close, so the listener sees the end of the request even though
        // this process is still here to read the answer.
        shutdown(descriptor, SHUT_WR)

        let limit = answerWithin.map { min(deadline, .now() + $0) } ?? deadline
        let answer = read(reading, from: descriptor, until: limit)
        return answer.isEmpty ? .noAnswer : .answered(answer)
    }

    /// `nil` once connected.
    private static func connect(_ descriptor: Int32, to path: String, until limit: DispatchTime) -> Outcome? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let pathBytes = Array(path.utf8)
        // `sun_path` is 104 bytes in `sys/un.h`. A longer path cannot be
        // expressed, so there is nothing to connect to.
        if pathBytes.count >= MemoryLayout.size(ofValue: address.sun_path) { return .nobodyThere }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: pathBytes) }

        // Non-blocking for the connect, so the wait is OURS and bounded. A local
        // `AF_UNIX` connect normally settles at once, with ENOENT when the app is
        // not running and ECONNREFUSED on a node a crash left behind. A full
        // listen backlog blocks, and that must not become the agent's problem.
        let originalFlags = fcntl(descriptor, F_GETFL, 0)
        guard originalFlags >= 0, fcntl(descriptor, F_SETFL, originalFlags | O_NONBLOCK) == 0 else {
            return .nobodyThere
        }

        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if connected == 0 { return nil }
        if errno == EPERM || errno == EACCES { return .blocked }
        if errno != EINPROGRESS { return .nobodyThere }
        guard ready(descriptor, Int16(POLLOUT), until: limit) else { return .noAnswer }

        // `poll` reports the descriptor writable for a REFUSED connection too.
        // The pending error is the only thing that tells the two apart, and
        // treating a refusal as a success would post into nothing and then wait
        // out the read.
        var pendingError: Int32 = 0
        var size = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &pendingError, &size) == 0,
              pendingError == 0
        else { return .nobodyThere }
        return nil
    }

    private static func write(_ request: Data, to descriptor: Int32, until deadline: DispatchTime) {
        var written = 0
        request.withUnsafeBytes { buffer in
            while written < buffer.count {
                guard ready(descriptor, Int16(POLLOUT), until: deadline) else { break }
                let sent = Darwin.write(descriptor, buffer.baseAddress! + written, buffer.count - written)
                if sent < 0 {
                    if errno == EINTR || errno == EAGAIN { continue }
                    break
                }
                if sent == 0 { break }
                written += sent
            }
        }
    }

    /// Collects a possibly fragmented answer, with a fixed memory bound.
    private static func read(_ wanted: Answer, from descriptor: Int32, until deadline: DispatchTime) -> Data {
        var answer = Data()
        var buffer = [UInt8](repeating: 0, count: min(wanted.maximumBytes, 16_384))
        while answer.count < wanted.maximumBytes,
              ready(descriptor, Int16(POLLIN), until: deadline) {
            let received = Darwin.read(descriptor, &buffer, min(buffer.count, wanted.maximumBytes - answer.count))
            if received < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                break
            }
            if received == 0 { break }
            answer.append(contentsOf: buffer[0..<received])
            if case .statusLine = wanted, answer.contains(10) { break }
        }
        return answer
    }

    /// Waits until `fd` is ready. Every retry uses the same monotonic deadline,
    /// including interrupted calls.
    static func ready(_ fd: Int32, _ events: Int16, until limit: DispatchTime) -> Bool {
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            let end = limit.uptimeNanoseconds
            if now >= end { return false }
            let milliseconds = Int32(min((end - now + 999_999) / 1_000_000, UInt64(Int32.max)))
            var pending = pollfd(fd: fd, events: events, revents: 0)
            let result = poll(&pending, 1, milliseconds)
            if result > 0 { return true }
            if result == 0 || errno != EINTR { return false }
        }
    }
}
