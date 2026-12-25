// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The lines a user pastes so that an agent reports its token counts here.
///
/// coffee-bar prints them and never writes them. They ask for metrics only:
/// logs and traces carry prompts and commands, so both are turned off by name.
public enum TapSnippet {

    /// In Claude Code's order. The interval stays at its own 60 s, because every
    /// export wakes the processor.
    static func claudeVariables(socketPath: String) -> KeyValuePairs<String, String> {
        [
            "CLAUDE_CODE_ENABLE_TELEMETRY": "1",
            "OTEL_METRICS_EXPORTER": "otlp",
            "OTEL_LOGS_EXPORTER": "none",
            "OTEL_TRACES_EXPORTER": "none",
            // The only protocol with which Claude Code reaches a unix socket.
            "OTEL_EXPORTER_OTLP_METRICS_PROTOCOL": "grpc",
            endpointVariable: endpoint(socketPath: socketPath),
            "OTEL_EXPORTER_OTLP_METRICS_INSECURE": "true",
            // Wins over a setting for all signals. Nothing here unpacks.
            "OTEL_EXPORTER_OTLP_METRICS_COMPRESSION": "none",
            "OTEL_EXPORTER_OTLP_METRICS_TEMPORALITY_PREFERENCE": "delta",
            // The session is how a count finds its repository.
            "OTEL_METRICS_INCLUDE_SESSION_ID": "true",
            "OTEL_METRICS_INCLUDE_ACCOUNT_UUID": "false",
        ]
    }

    static let endpointVariable = "OTEL_EXPORTER_OTLP_METRICS_ENDPOINT"

    /// The path as it is. The exporter does not decode `%20`.
    static func endpoint(socketPath: String) -> String { "unix://" + socketPath }

    /// For `~/.claude/settings.json`.
    public static func claudeCode(socketPath: String) -> String {
        let lines = claudeVariables(socketPath: socketPath)
            .map { "    \"\($0.key)\": \(quoted($0.value))" }
        return "{\n  \"env\": {\n" + lines.joined(separator: ",\n") + "\n  }\n}"
    }

    public static let codexPath = "/v1/metrics"
    public static let codexTokenHeader = "x-coffee-bar-token"

    /// For `~/.codex/config.toml`.
    public static func codex(port: UInt16, token: String) -> String {
        """
        [otel]
        exporter = "none"
        trace_exporter = "none"
        log_user_prompt = false
        metrics_exporter = { otlp-http = { endpoint = "http://127.0.0.1:\(port)\(codexPath)", \
        protocol = "binary", headers = { "\(codexTokenHeader)" = "\(token)" } } }
        """
    }

    private static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

/// Whether Claude Code sends its token counts here, as far as its settings say.
public enum TapWiring: Equatable, Sendable {
    /// Nothing about telemetry anywhere. The lines may be offered.
    case notWired
    case wired
    /// The lines are there, and these are missing or say something else.
    case incomplete([String])
    /// The user sends telemetry to somewhere else, with these.
    case foreign([String])
    /// The organisation decides about telemetry, with these. It wins over
    /// anything the user pastes, so nothing is offered.
    case managed([String])
    /// This managed file could not be read, so what it decides is not known.
    case unreadable(String)
    /// The user's own file could not be read. Sessions that run already go on
    /// sending to where it said before.
    case ownUnreadable
}

extension TapWiring {
    /// What names telemetry in one settings file, sorted. Never a value: an
    /// endpoint or a header of the user's is none of this app's business.
    public static func telemetryNames(in settings: [String: Any]) -> [String] {
        let env = (settings["env"] as? [String: Any]) ?? [:]
        var names = env.keys.filter { $0.hasPrefix("OTEL_") || $0 == "CLAUDE_CODE_ENABLE_TELEMETRY" }
        if settings["otelHeadersHelper"] != nil { names.append("otelHeadersHelper") }
        return names.sorted()
    }

    /// What the user's own settings say.
    public static func reading(ownSettings settings: [String: Any], socketPath: String) -> TapWiring {
        let env = (settings["env"] as? [String: Any]) ?? [:]
        let wrong = TapSnippet.claudeVariables(socketPath: socketPath)
            .filter { env[$0.key] as? String != $0.value }
            .map(\.key)
        if wrong.isEmpty { return .wired }

        // The path may be wrong in lines that are this app's all the same.
        let endpoint = env[TapSnippet.endpointVariable] as? String
        let isOurs = endpoint.map { $0.hasPrefix("unix:") && $0.hasSuffix("/coffee-bar/metrics.sock") }
            ?? (wrong == [TapSnippet.endpointVariable])
        if isOurs { return .incomplete(wrong.sorted()) }
        return sendsSomething(env) ? .foreign(telemetryNames(in: settings)) : .notWired
    }

    /// Whether these settings send telemetry to anywhere. The main switch may be
    /// on in the shell, so only an explicit "off" counts as off.
    private static func sendsSomething(_ env: [String: Any]) -> Bool {
        if let main = env["CLAUDE_CODE_ENABLE_TELEMETRY"],
           ["", "0", "false", "no", "off"].contains("\(main)".lowercased()) { return false }
        return env.contains { name, value in
            guard name.hasPrefix("OTEL_"), !["", "none"].contains("\(value)") else { return false }
            return name.hasSuffix("_ENDPOINT")
                || ["OTEL_METRICS_EXPORTER", "OTEL_LOGS_EXPORTER", "OTEL_TRACES_EXPORTER"].contains(name)
        }
    }
}
