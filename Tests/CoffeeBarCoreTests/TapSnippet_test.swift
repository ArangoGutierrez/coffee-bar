// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import CoffeeBarCore

// Every line here was run against the real tool on 2026-12-25: Claude Code
// 2.1.358 over gRPC on a unix socket, Codex 0.180.0 over HTTP on loopback.

private let socket = "/Users/person/Library/Application Support/coffee-bar/metrics.sock"

@Test func theClaudeCodeLinesAreExactlyTheMeasuredOnes() {
    // The space in the path stays a space. Written as %20 the export fails.
    #expect(TapSnippet.claudeCode(socketPath: socket) == """
        {
          "env": {
            "CLAUDE_CODE_ENABLE_TELEMETRY": "1",
            "OTEL_METRICS_EXPORTER": "otlp",
            "OTEL_LOGS_EXPORTER": "none",
            "OTEL_TRACES_EXPORTER": "none",
            "OTEL_EXPORTER_OTLP_METRICS_PROTOCOL": "grpc",
            "OTEL_EXPORTER_OTLP_METRICS_ENDPOINT": "unix:///Users/person/Library/Application Support/coffee-bar/metrics.sock",
            "OTEL_EXPORTER_OTLP_METRICS_INSECURE": "true",
            "OTEL_EXPORTER_OTLP_METRICS_COMPRESSION": "none",
            "OTEL_EXPORTER_OTLP_METRICS_TEMPORALITY_PREFERENCE": "delta",
            "OTEL_METRICS_INCLUDE_SESSION_ID": "true",
            "OTEL_METRICS_INCLUDE_ACCOUNT_UUID": "false"
          }
        }
        """)
}

@Test func theClaudeCodeLinesAreJSONWhateverTheFolderIsCalled() throws {
    let path = "/Users/a\"b\\c/metrics.sock"
    let object = try #require(try JSONSerialization.jsonObject(
        with: Data(TapSnippet.claudeCode(socketPath: path).utf8)) as? [String: [String: String]])
    #expect(object["env"]?["OTEL_EXPORTER_OTLP_METRICS_ENDPOINT"] == "unix://" + path)
    #expect(object["env"]?.count == 11)
}

@Test func theCodexLinesAreExactlyTheMeasuredOnes() {
    #expect(TapSnippet.codex(port: 8788, token: "0123456789abcdef0123456789abcdef") == """
        [otel]
        exporter = "none"
        trace_exporter = "none"
        log_user_prompt = false
        metrics_exporter = { otlp-http = { endpoint = "http://127.0.0.1:8788/v1/metrics", protocol = "binary", headers = { "x-coffee-bar-token" = "0123456789abcdef0123456789abcdef" } } }
        """)
}

@Test func neitherToolIsAskedForMoreThanNumbers() {
    // Named bug this catches: a line that turns on logs or traces, which carry
    // prompts and commands.
    for text in [TapSnippet.claudeCode(socketPath: socket), TapSnippet.codex(port: 1, token: "t")] {
        for name in ["OTEL_LOG_USER_PROMPTS", "OTEL_LOG_TOOL", "log_user_prompt = true",
                     "BETA", "HEADERS", "INTERVAL"] {
            #expect(!text.contains(name), "\(name)")
        }
    }
}
