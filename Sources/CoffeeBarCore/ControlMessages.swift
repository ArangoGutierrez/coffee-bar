// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// What an agent can ask for on the socket, beside reading the status.
///
/// The command and the listener share this type, so neither can send or expect
/// something the other does not know.
public enum ControlRequest: Equatable, Sendable {
    case hold(LeaseRequest)
    case release(id: String)

    public static let holdEndpoint = "/hold"
    public static let releaseEndpoint = "/release"
    public static let endpoints: Set<String> = [holdEndpoint, releaseEndpoint]

    private struct Release: Codable { let id: String }

    /// Reads what was posted to one of `endpoints`.
    public init(endpoint: String, body: Data) throws(LeaseProblem) {
        do {
            switch endpoint {
            case Self.holdEndpoint:
                self = .hold(try JSONDecoder().decode(LeaseRequest.self, from: body))
            case Self.releaseEndpoint:
                self = .release(id: try JSONDecoder().decode(Release.self, from: body).id)
            default: throw LeaseProblem(words: Self.unknown)
            }
        } catch let problem as LeaseProblem {
            throw problem
        } catch {
            throw LeaseProblem(words: Self.unknown)
        }
    }

    private static let unknown = "This is not a request coffee-bar knows."

    public var endpoint: String {
        switch self {
        case .hold: return Self.holdEndpoint
        case .release: return Self.releaseEndpoint
        }
    }

    public func body() throws -> Data {
        switch self {
        case .hold(let request): return try JSONEncoder().encode(request)
        case .release(let id): return try JSONEncoder().encode(Release(id: id))
        }
    }
}

/// What coffee-bar says to a request.
///
/// A refusal is an answer and not an error: the request was understood. Fields
/// that say nothing are left out.
public struct ControlAnswer: Codable, Equatable, Sendable {
    public enum Result: String, Codable, Sendable {
        case granted, refused, released, unknown, invalid
    }

    public let result: Result
    public private(set) var id: String?
    /// What is left of the lease, or of the pause.
    public private(set) var seconds: Int?
    public private(set) var because: LeaseRefusal?
    public private(set) var charge: Int?
    public private(set) var floor: Int?
    public private(set) var problem: String?
    /// With a lease: whether closing the lid would end the work all the same. A
    /// lease keeps an idle Mac awake, and no lease can hold a closed one.
    public private(set) var lidCausesSleep: Bool?
    /// The process that the lease ends with. Left out when time alone ends it.
    public private(set) var pid: Int32?

    private init(_ result: Result) { self.result = result }

    public static func granted(id: String, seconds: Int, pid: Int32? = nil, lidCausesSleep: Bool?) -> Self {
        var answer = Self(.granted)
        answer.pid = pid
        answer.lidCausesSleep = lidCausesSleep
        answer.id = id
        answer.seconds = seconds
        return answer
    }

    public static func refused(_ because: LeaseRefusal, seconds: Int? = nil,
                               charge: Int? = nil, floor: Int? = nil) -> Self {
        var answer = Self(.refused)
        answer.because = because
        answer.seconds = seconds
        answer.charge = charge
        answer.floor = floor
        return answer
    }

    public static let released = Self(.released)
    /// There is no such lease. It may have ended by itself.
    public static let unknown = Self(.unknown)

    public static func invalid(_ problem: String) -> Self {
        var answer = Self(.invalid)
        answer.problem = problem
        return answer
    }
}
