// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Dispatch
import Foundation
import CoffeeBarCore

/// Why there is no answer that can be used.
public enum Silence: Equatable, CaseIterable, Sendable {
    case notRunning
    /// Something keeps this process from the socket. Agents run commands in a
    /// sandbox that does.
    case blocked
    /// The app is older or newer than this program and says something else.
    case otherVersion
    case noAnswer
}

public enum ControlOutcome: Equatable, Sendable {
    case answered(ControlAnswer)
    case nothing(Silence)
}

public enum StatusOutcome: Equatable, Sendable {
    /// What was understood, and every byte that came.
    case answered(IngestStatus, json: Data)
    case nothing(Silence)
}

/// Whoever passes a request to coffee-bar.
public protocol ControlSending: Sendable {
    func send(_ request: ControlRequest) -> ControlOutcome
    func status() -> StatusOutcome
}

/// Asks the coffee-bar that listens at a socket.
public struct SocketControl: ControlSending {
    /// The app answers on its main thread, which may be busy. Whoever gives up
    /// too early does not learn that the request was granted.
    private static let limit: TimeInterval = 8

    private let path: String

    public init(path: String) { self.path = path }

    public func send(_ request: ControlRequest) -> ControlOutcome {
        guard let body = try? request.body() else { return .nothing(.noAnswer) }
        switch exchange("POST", request.endpoint, body) {
        case .failure(let silence): return .nothing(silence.reason)
        case .success(let json):
            guard let answer = try? JSONDecoder().decode(ControlAnswer.self, from: json) else {
                return .nothing(.otherVersion)
            }
            return .answered(answer)
        }
    }

    public func status() -> StatusOutcome {
        switch exchange("GET", IngestStatus.endpoint, Data()) {
        case .failure(let silence): return .nothing(silence.reason)
        case .success(let json):
            guard let status = try? JSONDecoder().decode(IngestStatus.self, from: json),
                  status.schemaVersion == IngestStatus.currentSchemaVersion
            else { return .nothing(.otherVersion) }
            return .answered(status, json: json)
        }
    }

    private struct NoAnswer: Error { let reason: Silence }

    /// The body of the answer, when there is one to read.
    private func exchange(_ method: String, _ target: String, _ body: Data) -> Result<Data, NoAnswer> {
        var request = Data("""
            \(method) \(target) HTTP/1.1\r
            Host: localhost\r
            Content-Type: application/json\r
            Content-Length: \(body.count)\r
            Connection: close\r
            \r

            """.utf8)
        request.append(body)
        switch SocketExchange.send(request, to: path, connectWithin: HookShim.connectTimeout,
                                   until: .now() + Self.limit) {
        case .nobodyThere: return .failure(NoAnswer(reason: .notRunning))
        case .blocked: return .failure(NoAnswer(reason: .blocked))
        case .noAnswer: return .failure(NoAnswer(reason: .noAnswer))
        case .answered(let answer):
            guard let end = answer.range(of: Data("\r\n\r\n".utf8)) else {
                return .failure(NoAnswer(reason: .noAnswer))
            }
            switch HookShim.statusCode(inResponse: answer) {
            // 400 says in its body what is wrong with the request.
            case 200, 400: return .success(answer[end.upperBound...])
            // A build from before the route.
            case 404: return .failure(NoAnswer(reason: .otherVersion))
            default: return .failure(NoAnswer(reason: .noAnswer))
            }
        }
    }
}
