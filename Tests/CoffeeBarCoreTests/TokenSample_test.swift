// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Testing
import Foundation
@testable import CoffeeBarCore

// What an agent reports about its own tokens. The three fixtures are messages
// Claude Code 2.1.358 and codex-cli 0.180.0 sent on 2026-12-25. Their account
// values were replaced, and the keys were left in place, so that a decoder which
// kept one would be caught. The expected counts are the ones each tool printed
// for the same run.

private func fixture(_ name: String) throws -> Data {
    try Data(contentsOf: URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Fixtures/otlp/\(name)"))
}

private func counts(_ samples: [TokenSample]) -> [TokenKind: Int] {
    Dictionary(samples.map { ($0.kind, $0.count) }, uniquingKeysWith: +)
}

// MARK: - A message built by hand, for what no capture contains

private func varint(_ value: Int) -> [UInt8] {
    var rest = value, out: [UInt8] = []
    repeat {
        let low = UInt8(rest & 0x7f)
        rest >>= 7
        out.append(rest == 0 ? low : low | 0x80)
    } while rest != 0
    return out
}

private func field(_ number: Int, _ body: [UInt8]) -> [UInt8] {
    varint(number << 3 | 2) + varint(body.count) + body
}

private func field(_ number: Int, _ value: Double) -> [UInt8] {
    varint(number << 3 | 1) + withUnsafeBytes(of: value.bitPattern.littleEndian, Array.init)
}

private func field(_ number: Int, integer value: Int64) -> [UInt8] {
    varint(number << 3 | 1) + withUnsafeBytes(of: value.littleEndian, Array.init)
}

private func attributes(_ values: KeyValuePairs<String, String>, field number: Int) -> [UInt8] {
    values.flatMap { key, value in
        field(number, field(1, Array(key.utf8)) + field(2, field(1, Array(value.utf8))))
    }
}

/// One export with one sum metric. `temporality` 1 is delta, 2 is cumulative.
private func message(_ metric: String = "claude_code.token.usage", temporality: Int = 1,
                     points: [[UInt8]]) -> Data {
    let sum = points.flatMap { field(1, $0) } + varint(2 << 3) + varint(temporality)
    return Data(field(1, field(2, field(2, field(1, Array(metric.utf8)) + field(7, sum)))))
}

private func point(_ type: String = "output", model: String = "m",
                   value: [UInt8] = field(4, 7.0)) -> [UInt8] {
    attributes(["type": type, "model": model], field: 7) + value
}

// MARK: - The counts

@Test func claudeCodeCountsAreTheOnesItPrinted() throws {
    let out = try OTLPMetrics.decode(fixture("claude.bin"))
    #expect(counts(out.samples)
            == [.input: 2, .output: 4, .cacheRead: 28_434, .cacheWrite: 5_507])
    #expect(out.samples.allSatisfy { $0.tool == .claudeCode })
    #expect(Set(out.samples.map(\.model)) == ["claude-haiku-5-5"])
    #expect(Set(out.samples.map(\.source)) == ["main"])
    #expect(Set(out.samples.map(\.sessionID)) == ["11111111-2222-3333-4444-555555555555"])
    #expect(out.droppedCumulative == 0)
    #expect(out.unknownTokenMetrics.isEmpty)
}

@Test func codexCountsAreTheOnesItPrinted() throws {
    // `total` and `reasoning_output` repeat what the others already say.
    let out = try OTLPMetrics.decode(fixture("codex.bin"))
    #expect(counts(out.samples) == [.input: 18_330, .output: 5])
    #expect(out.samples.allSatisfy { $0.tool == .codex && $0.sessionID == nil })
    #expect(Set(out.samples.map(\.model)) == ["gpt-6.2-sol"])
    #expect(out.unknownTokenMetrics.isEmpty)
}

@Test func theSecondCopyCodexSendsIsNotCounted() throws {
    // Codex sends the same turn again as `codex.turn.v2.token_usage`, in a
    // message of its own. Named bug this catches: every Codex number doubled.
    let out = try OTLPMetrics.decode(fixture("codex-v2.bin"))
    #expect(out.samples.isEmpty)
    #expect(out.unknownTokenMetrics.isEmpty, "a known copy is not news")
}

/// One export with one of Codex's histograms.
private func usage(_ values: KeyValuePairs<String, Double>, metric: String = "codex.turn.token_usage",
                   model: String? = "g") -> Data {
    let points = values.flatMap { type, sum in
        field(1, attributes(["token_type": type], field: 9)
            + (model.map { attributes(["model": $0], field: 9) } ?? []) + field(5, sum))
    }
    let histogram = points + varint(2 << 3) + varint(1)
    return Data(field(1, field(2, field(2, field(1, Array(metric.utf8)) + field(9, histogram)))))
}

@Test func codexInputIsCountedWithoutItsCachedPart() throws {
    // Codex counts cached tokens inside `input` and Claude Code does not. Left
    // alone, the cached part would be counted twice and the two tools could not
    // be compared.
    let split = try OTLPMetrics.decode(
        usage(["input": 1_000, "cached_input": 700, "cache_write_input": 100, "output": 50]))
    #expect(counts(split.samples) == [.input: 200, .cacheRead: 700, .cacheWrite: 100, .output: 50])

    let odd = try OTLPMetrics.decode(usage(["input": 10, "cached_input": 700]))
    #expect(counts(odd.samples) == [.cacheRead: 700], "input never goes below zero")
}

// The names and what they hold are from the source of codex-cli 0.180.0.
@Test(arguments: ["codex.goal.token_count", "codex.memory.phase2.token_usage",
                  "codex.guardian.review.token_usage", "codex.guardian.context.request_tokens"])
func whatCodexSaysASecondTimeIsNeitherCountedNorNews(_ metric: String) throws {
    let out = try OTLPMetrics.decode(usage(["input": 10, "output": 5], metric: metric))
    #expect(out.samples.isEmpty)
    #expect(out.unknownTokenMetrics.isEmpty)
}

@Test func theMemoriesCodexWritesOutsideATurnAreCounted() throws {
    // The turn counter never sees these, and they name no model.
    let memory = usage(["total": 105, "input": 100, "cached_input": 60, "cache_write_input": 0,
                        "output": 5, "reasoning_output": 2],
                       metric: "codex.memory.phase1.token_usage", model: nil)
    let alone = try OTLPMetrics.decode(memory)
    #expect(counts(alone.samples) == [.input: 40, .cacheRead: 60, .output: 5])
    #expect(Set(alone.samples.map(\.model)) == ["unknown"])
    #expect(alone.unknownTokenMetrics.isEmpty)

    let both = try OTLPMetrics.decode(memory + usage(["input": 10, "output": 1]))
    #expect(counts(both.samples) == [.input: 50, .cacheRead: 60, .output: 6])
}

// MARK: - What is dropped

@Test func nothingPersonalSurvivesDecoding() throws {
    let raw = try fixture("claude.bin")
    for planted in ["person@example.com", "USER-ID", "ORG-ID"] {
        #expect(raw.range(of: Data(planted.utf8)) != nil, "\(planted) left the fixture")
    }
    let decoded = String(reflecting: try OTLPMetrics.decode(raw))
    for planted in ["example.com", "USER-ID", "ORG-ID", "REDACTED"] {
        #expect(!decoded.contains(planted), "\(planted) was kept")
    }
}

@Test func aRunningTotalIsDroppedAndReported() throws {
    // Adding up running totals gives numbers that are wrong by orders of
    // magnitude and still look plausible.
    let out = try OTLPMetrics.decode(message(temporality: 2, points: [point(), point("input")]))
    #expect(out.samples.isEmpty)
    #expect(out.droppedCumulative == 2)
}

@Test func aNewTokenMetricIsNamedAndNotGuessed() throws {
    let renamed = try OTLPMetrics.decode(message("claude_code.tokens.total", points: [point()]))
    #expect(renamed.samples.isEmpty)
    #expect(renamed.unknownTokenMetrics == ["claude_code.tokens.total"])

    let newKind = try OTLPMetrics.decode(message(points: [point("speculative"), point()]))
    #expect(counts(newKind.samples) == [.output: 7])
    #expect(newKind.unknownTokenMetrics == ["claude_code.token.usage speculative"])

    let other = try OTLPMetrics.decode(message("claude_code.cost.usage", points: [point()]))
    #expect(other.samples.isEmpty)
    #expect(other.unknownTokenMetrics.isEmpty)
}

@Test func aSenderCannotFloodTheListOfNewNames() throws {
    let many = Data((0..<50).flatMap { index in
        message("token.\(index)." + String(repeating: "x", count: 500), points: [point()])
    })
    let names = try OTLPMetrics.decode(many).unknownTokenMetrics
    #expect(names.count == 8)
    #expect(names.allSatisfy { $0.count <= 64 })
}

@Test(arguments: [Double.nan, .infinity, -.infinity, -1, 0, 1e13, .greatestFiniteMagnitude])
func aCountThatCannotBeRightIsDropped(_ value: Double) throws {
    #expect(try OTLPMetrics.decode(message(points: [point(value: field(4, value))])).samples.isEmpty)
}

@Test func wholeNumberPointsAreReadToo() throws {
    #expect(try counts(OTLPMetrics.decode(
        message(points: [point(value: field(6, integer: 41))])).samples) == [.output: 41])
    #expect(try OTLPMetrics.decode(
        message(points: [point(value: field(6, integer: .min))])).samples.isEmpty)
}

@Test func aModelNameIsCutToSomethingPrintable() throws {
    func model(_ name: String) throws -> String? {
        try OTLPMetrics.decode(message(points: [point(model: name)])).samples.first?.model
    }
    #expect(try model("claude\n\u{202E}-x\u{0}") == "claude-x")
    #expect(try model(String(repeating: "m", count: 5_000)) == String(repeating: "m", count: 64))
    #expect(try model("") == "unknown")
    #expect(try model(" \n ") == "unknown")
}

@Test(arguments: [
    // The 12 digits are the account.
    ("arn:aws:bedrock:us-east-1:123456789012:application-inference-profile/abc123", "abc123"),
    ("arn:aws:sagemaker:us-east-1:123456789012:my-endpoint", "my-endpoint"),
    ("/Users/jane/models/qwen.gguf", "qwen.gguf"),
    ("/Users/jane/" + String(repeating: "deep/", count: 200) + "qwen.gguf", "qwen.gguf"),
    ("projects/acme-secret/locations/eu/models/claude-x", "claude-x"),
    ("/Users/jane/models/", "unknown"),
    // A version is no path.
    ("anthropic.claude-haiku-5-5-v1:0", "anthropic.claude-haiku-5-5-v1:0"),
    ("claude-opus-5-6[1m]", "claude-opus-5-6[1m]"),
])
func aModelNameSaysNothingAboutTheAccountOrTheFolder(_ sent: String, _ kept: String) throws {
    let claude = try OTLPMetrics.decode(message(points: [point(model: sent)]))
    #expect(claude.samples.map(\.model) == [kept])
    let codex = try OTLPMetrics.decode(usage(["output": 5], model: sent))
    #expect(codex.samples.map(\.model) == [kept])
}

// MARK: - Bytes nobody should have sent

@Test func aMessageOfEmptyPointsIsRefusedBeforeItCostsTime() throws {
    // Two bytes each, so 4 MiB hold two million. Decoding runs on the main
    // thread, and every one of them would be cleaned as a new name.
    let metric = field(1, Array("claude_code.token.usage".utf8))
    func empty(_ points: Int) -> Data {
        let sum = (0..<points).flatMap { _ in [0x0a, 0x00] as [UInt8] } + varint(2 << 3) + varint(1)
        return Data(field(1, field(2, field(2, metric + field(7, sum)))))
    }
    // The metric they are in is one more.
    #expect(try OTLPMetrics.decode(empty(19_999)).unknownTokenMetrics == ["claude_code.token.usage"])
    #expect(throws: OTLPError.malformed) { try OTLPMetrics.decode(empty(20_000)) }

    // The same with metrics in the place of points.
    func named(_ metrics: Int) -> Data {
        Data(field(1, field(2, (0..<metrics).flatMap { _ in field(2, field(1, Array("token".utf8))) })))
    }
    #expect(try OTLPMetrics.decode(named(20_000)).unknownTokenMetrics == ["token"])
    #expect(throws: OTLPError.malformed) { try OTLPMetrics.decode(named(20_001)) }
}

@Test func noPrefixOfAMessageTraps() throws {
    for name in ["claude.bin", "codex.bin", "codex-v2.bin"] {
        let whole = try fixture(name)
        var refused = 0
        for length in 0..<whole.count {
            do { _ = try OTLPMetrics.decode(whole.prefix(length)) } catch { refused += 1 }
        }
        #expect(refused > whole.count / 2, "\(name): a cut message is not an error")
    }
}

@Test(arguments: [
    [UInt8](repeating: 0xff, count: 11),              // a varint that never ends
    [0x0a, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01], // a length past Int
    [0x08, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x02], // a varint past 64 bits
    [0x0a, 0x05, 0x01],                               // a length past the end
    [0x0b],                                           // wire type 3, a group
    [0x0c],                                           // wire type 4, its end
    [0x0e], [0x0f],                                   // wire types that do not exist
    [0x09, 0x01],                                     // eight bytes, one present
])
func hostileBytesAreRefused(_ bytes: [UInt8]) {
    #expect(throws: OTLPError.malformed) { try OTLPMetrics.decode(Data(bytes)) }
}

@Test func anEmptyMessageCarriesNothing() throws {
    let out = try OTLPMetrics.decode(Data())
    #expect(out.samples.isEmpty)
    #expect(out.unknownTokenMetrics.isEmpty)
}

@Test func aMessageCutOutOfALargerBufferIsReadFromItsOwnStart() throws {
    // `Data` slices keep the indices of the buffer they came from.
    let whole = try fixture("claude.bin")
    let slice = (Data([1, 2, 3, 4, 5]) + whole).dropFirst(5)
    #expect(try counts(OTLPMetrics.decode(slice).samples)[.cacheRead] == 28_434)
}
