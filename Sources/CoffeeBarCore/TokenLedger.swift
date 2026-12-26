// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// One day on the user's own wall, written `2026-12-25`.
public struct Day: Hashable, Comparable, Codable, Sendable {
    public let year, month, day: Int

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    public init(_ date: Date, in zone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        self.init(year: parts.year ?? 0, month: parts.month ?? 0, day: parts.day ?? 0)
    }

    public init(from decoder: any Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { throw TokenLedgerError.invalid }
        self.init(year: parts[0], month: parts[1], day: parts[2])
        guard text == self.text, adding(0) == self else { throw TokenLedgerError.invalid }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(text)
    }

    public var text: String { String(format: "%04d-%02d-%02d", year, month, day) }

    public func adding(_ days: Int) -> Day {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let parts = DateComponents(year: year, month: month, day: day + days, hour: 12)
        return calendar.date(from: parts).map { Day($0, in: .gmt) } ?? self
    }

    public static func < (left: Day, right: Day) -> Bool {
        (left.year, left.month, left.day) < (right.year, right.month, right.day)
    }
}

public enum TokenLedgerError: Error, Equatable {
    /// Written by a version this one does not know.
    case unknownVersion(Int)
    case invalid
}

/// Whose work the battery that was lost is put beside.
public enum BatteryOwner: Hashable, Sendable {
    case repository(String)
    /// Several repositories worked, or one that has no name.
    case shared
}

/// What is kept about tokens: a count per day, tool, repository, model, source
/// and type, and the battery that went while a repository worked. No session,
/// no account, no text.
public struct TokenLedger: Equatable, Sendable {
    public static let currentVersion = 1
    public static let daysKept = 90

    /// Any process of this user can invent model and repository names, so a day
    /// has room for this many rows. What comes after is counted under `other`.
    static let mostRows = 400
    private static let mostBatteryRows = 100
    private static let overflowModel = "other"

    public struct Row: Equatable, Sendable, Codable {
        public let day: Day
        public let tool: AgentTool
        public let repository: String?
        public let model: String
        public let source: String?
        public let kind: TokenKind
        public let tokens: Int
    }

    public struct BatteryRow: Equatable, Sendable, Codable {
        public let day: Day
        /// `nil` for what several repositories share.
        public let repository: String?
        /// Of a full battery.
        public let percent: Double
    }

    private struct Key: Hashable {
        let day: Day
        let tool: AgentTool
        let repository: String?
        let model: String
        let source: String?
        let kind: TokenKind
    }

    private struct BatteryKey: Hashable {
        let day: Day
        let repository: String?
    }

    private var tokens: [Key: Int] = [:]
    /// How many rows of `tokens` each day has. `add` asks for every new name, and
    /// anybody who can send counts can invent names.
    private var rowsOn: [Day: Int] = [:]
    private var percents: [BatteryKey: Double] = [:]

    public init() {}

    public var isEmpty: Bool { tokens.isEmpty && percents.isEmpty }

    /// In the order they are written and exported.
    public var rows: [Row] {
        tokens.map { key, count in
            Row(day: key.day, tool: key.tool, repository: key.repository, model: key.model,
                source: key.source, kind: key.kind, tokens: count)
        }.sorted { Self.order($0) < Self.order($1) }
    }

    public var battery: [BatteryRow] {
        percents.map { BatteryRow(day: $0.key.day, repository: $0.key.repository, percent: $0.value) }
            .sorted { ($0.day, $0.repository == nil ? 1 : 0, $0.repository ?? "")
                < ($1.day, $1.repository == nil ? 1 : 0, $1.repository ?? "") }
    }

    private static func order(_ row: Row) -> (Day, String, String, String, String) {
        (row.day, row.tool.rawValue, row.repository ?? "", row.model,
         (row.source ?? "") + " " + row.kind.rawValue)
    }

    // MARK: - Writing

    public mutating func add(_ sample: TokenSample, repository: String?, on day: Day) {
        guard sample.count > 0 else { return }
        var key = Key(day: day, tool: sample.tool, repository: repository.flatMap(PrintableName.cut),
                      model: sample.model, source: sample.source, kind: sample.kind)
        if tokens[key] == nil, rowsOn[day, default: 0] >= Self.mostRows {
            key = Key(day: day, tool: sample.tool, repository: nil,
                      model: Self.overflowModel, source: nil, kind: sample.kind)
        }
        count(sample.count, in: key)
    }

    private mutating func count(_ more: Int, in key: Key) {
        if tokens[key] == nil { rowsOn[key.day, default: 0] += 1 }
        tokens[key] = Self.sum(tokens[key] ?? 0, more)
    }

    /// `percent` of a full battery.
    public mutating func addBattery(_ percent: Double, to owner: BatteryOwner, on day: Day) {
        guard percent > 0, percent.isFinite else { return }
        var key = BatteryKey(day: day, repository: nil)
        if case .repository(let name) = owner {
            let own = BatteryKey(day: day, repository: PrintableName.cut(name))
            if percents[own] != nil
                || percents.keys.count(where: { $0.day == day }) < Self.mostBatteryRows { key = own }
        }
        percents[key, default: 0] += percent
    }

    /// The oldest of the `daysKept` days, today included.
    public static func firstDay(today: Day) -> Day { today.adding(1 - daysKept) }

    /// Forgets every day before `firstDay(today:)`.
    public mutating func prune(today: Day) {
        let first = Self.firstDay(today: today)
        tokens = tokens.filter { $0.key.day >= first }
        rowsOn = rowsOn.filter { $0.key >= first }
        percents = percents.filter { $0.key.day >= first }
    }

    private static func sum(_ left: Int, _ right: Int) -> Int {
        let (sum, overflow) = left.addingReportingOverflow(right)
        return overflow ? .max : sum
    }

    // MARK: - Reading

    public func summary(of days: ClosedRange<Day>) -> TokenSummary {
        var byTool: [AgentTool: Int] = [:], byRepository: [String?: Int] = [:]
        var read = 0, cached = 0, total = 0
        for (key, count) in tokens where days.contains(key.day) {
            total = Self.sum(total, count)
            byTool[key.tool] = Self.sum(byTool[key.tool] ?? 0, count)
            // Codex does not say where it worked, so it has a line of its own.
            if key.tool != .codex { byRepository[key.repository] = Self.sum(byRepository[key.repository] ?? 0, count) }
            if key.kind != .output { read = Self.sum(read, count) }
            if key.kind == .cacheRead { cached = Self.sum(cached, count) }
        }

        var battery: [String: Double] = [:], shared = 0.0
        for (key, percent) in percents where days.contains(key.day) {
            if let name = key.repository { battery[name, default: 0] += percent } else { shared += percent }
        }

        let names = Set(byRepository.keys).union(battery.keys.map { $0 })
        return TokenSummary(
            total: total, tokens: byTool,
            cacheReadShare: read > 0 ? Double(cached) / Double(read) : nil,
            sharedBatteryPercent: shared,
            repositories: names.map { name in
                TokenSummary.Repository(name: name, tokens: byRepository[name] ?? 0,
                                        batteryPercent: name.flatMap { battery[$0] } ?? 0)
            }.sorted { ($0.tokens, $0.batteryPercent, $1.name ?? "")
                > ($1.tokens, $1.batteryPercent, $0.name ?? "") })
    }

    public var csv: String {
        let head = "day,tool,repository,model,source,type,tokens,battery_percent"
        let counted = rows.map { row in
            [row.day.text, row.tool.rawValue, Self.cell(row.repository), Self.cell(row.model),
             Self.cell(row.source), row.kind.rawValue, String(row.tokens), ""]
        }
        let lost = battery.map { row in
            [row.day.text, "", row.repository.map { Self.cell($0) } ?? "(several or unknown)", "", "", "", "",
             String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), row.percent)]
        }
        return ([head] + (counted + lost).map { $0.joined(separator: ",") })
            .joined(separator: "\n") + "\n"
    }

    /// A cell that starts like a formula would be run by the spreadsheet that
    /// opens the file, and the names in it came from outside.
    private static func cell(_ text: String?) -> String {
        guard var text else { return "" }
        if let first = text.first, "=+-@".contains(first) { text = "'" + text }
        guard text.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else { return text }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

extension TokenLedger: Codable {
    private enum CodingKeys: String, CodingKey { case version, rows, battery }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .version)
        guard version == Self.currentVersion else { throw TokenLedgerError.unknownVersion(version) }
        for row in try container.decode([Row].self, forKey: .rows) {
            guard row.tokens > 0 else { throw TokenLedgerError.invalid }
            let key = Key(day: row.day, tool: row.tool, repository: row.repository, model: row.model,
                          source: row.source, kind: row.kind)
            count(row.tokens, in: key)
        }
        for row in try container.decode([BatteryRow].self, forKey: .battery) {
            guard row.percent > 0, row.percent.isFinite else { throw TokenLedgerError.invalid }
            percents[BatteryKey(day: row.day, repository: row.repository), default: 0] += row.percent
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.currentVersion, forKey: .version)
        try container.encode(rows, forKey: .rows)
        try container.encode(battery, forKey: .battery)
    }
}

/// The ledger added up over some days, for a window to show.
public struct TokenSummary: Equatable, Sendable {
    public struct Repository: Equatable, Sendable {
        /// `nil` for work whose repository is not known.
        public let name: String?
        public let tokens: Int
        public let batteryPercent: Double

        public init(name: String?, tokens: Int, batteryPercent: Double) {
            self.name = name
            self.tokens = tokens
            self.batteryPercent = batteryPercent
        }
    }

    public let total: Int
    /// A tool that reported nothing is absent, which is not the same as 0.
    public let tokens: [AgentTool: Int]
    /// Of everything the model read, how much came from the cache.
    public let cacheReadShare: Double?
    /// Lost while several repositories worked at once.
    public let sharedBatteryPercent: Double
    /// Most tokens first. Without Codex, which names no repository.
    public let repositories: [Repository]

    public var batteryPercent: Double {
        repositories.reduce(sharedBatteryPercent) { $0 + $1.batteryPercent }
    }
}
