// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

/// Counts a request once that two reporters may tell about.
///
/// The plugin of Claude Code reports a request when it has ended, and the telemetry
/// reports the same one within a minute. Neither is sure to come: a session that was
/// open before the telemetry was set up never sends any, and one without the plugin
/// sends nothing else. So nothing decides between them. For each session and kind of
/// token the larger of their two sums counts, and a report adds only what goes beyond
/// what was counted already.
///
/// The sums are over all models, because the two may spell one differently.
public struct ReportedTwice: Sendable {
    public enum Reporter: Sendable { case plugin, telemetry }

    private struct Sums {
        var plugin = 0, telemetry = 0
    }

    /// Enough for every session that can still report something.
    private static let mostSessions = 256
    /// What Claude Code asks for itself, in the words of its telemetry. The plugin
    /// is never shown such a request.
    private static let ownRequests = "auxiliary"

    private var sessions: [String: [TokenKind: Sums]] = [:]
    /// The one that reported last at the end.
    private var order: [String] = []
    private var pluginReports = false

    public init() {}

    var count: Int { sessions.count }

    /// How much of `sample` was not counted before.
    ///
    /// LIMIT: telemetry that names no session cannot be compared. It counts until the
    /// plugin reports something, and from then on only the plugin does.
    public mutating func new(in sample: TokenSample, from reporter: Reporter) -> Int {
        if reporter == .plugin { pluginReports = true }
        if reporter == .telemetry, sample.source == Self.ownRequests { return sample.count }
        guard let session = sample.sessionID, session.utf8.count <= HookEvent.longestSessionID else {
            return pluginReports ? 0 : sample.count
        }

        use(session)
        var sums = sessions[session]?[sample.kind] ?? Sums()
        let before = max(sums.plugin, sums.telemetry)
        switch reporter {
        case .plugin: sums.plugin = Self.sum(sums.plugin, sample.count)
        case .telemetry: sums.telemetry = Self.sum(sums.telemetry, sample.count)
        }
        sessions[session, default: [:]][sample.kind] = sums
        return max(sums.plugin, sums.telemetry) - before
    }

    private mutating func use(_ session: String) {
        if let place = order.lastIndex(of: session) { order.remove(at: place) }
        order.append(session)
        if order.count > Self.mostSessions { sessions[order.removeFirst()] = nil }
    }

    private static func sum(_ left: Int, _ right: Int) -> Int {
        let (sum, overflow) = left.addingReportingOverflow(right)
        return overflow ? .max : sum
    }
}
