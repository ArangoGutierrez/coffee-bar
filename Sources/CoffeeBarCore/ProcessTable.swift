// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

/// Who started whom, at one moment.
///
/// It knows a process by its number, its parent and the path of its program. The
/// arguments of a process can hold secrets and are not in here.
public struct ProcessTable: Equatable, Sendable {

    public struct Entry: Equatable, Sendable {
        public let pid: Int32
        public let parent: Int32
        /// Empty when macOS does not tell.
        public let path: String

        public init(pid: Int32, parent: Int32, path: String) {
            self.pid = pid
            self.parent = parent
            self.path = path
        }
    }

    let entries: [Int32: Entry]
    private let children: [Int32: [Int32]]

    public init(_ entries: [Entry]) {
        self.entries = Dictionary(entries.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        self.children = Dictionary(grouping: entries, by: \.parent).mapValues { $0.map(\.pid) }
    }

    public var pids: Set<Int32> { Set(entries.keys) }

    /// Everything that `pid` started, and everything that those started.
    public func descendants(of pid: Int32) -> Set<Int32> {
        var found: Set<Int32> = [], open = [pid]
        while let next = open.popLast() {
            for child in children[next] ?? [] where child != pid && found.insert(child).inserted { open.append(child) }
        }
        return found
    }

    /// What started `pid`, what started that, and so on. launchd starts
    /// everything and is left out.
    public func ancestors(of pid: Int32) -> Set<Int32> {
        var found: Set<Int32> = [], next = pid
        while let parent = entries[next]?.parent, parent > 1, parent != pid, found.insert(parent).inserted {
            next = parent
        }
        return found
    }

    /// The agents with everything they started and everything that started them.
    ///
    /// - Parameter agents: the ones that a hook named. A hook names no process
    ///   when it is the `curl` line, so the table is searched for agents too.
    public func family(ofAgents agents: Set<Int32>) -> Set<Int32> {
        let known = all(agents)
        return known.reduce(into: known) { $0.formUnion(descendants(of: $1).union(ancestors(of: $1))) }
    }

    /// Everything that the agents started, and not the app they run in.
    public func startedByAgents(_ agents: Set<Int32>) -> Set<Int32> {
        all(agents).reduce(into: []) { $0.formUnion(descendants(of: $1)) }
    }

    private func all(_ agents: Set<Int32>) -> Set<Int32> {
        agents.union(entries.values.filter { Self.isAgent($0.path) }.map(\.pid))
    }

    /// Whether a program is an agent, by the name of its file or by the folders
    /// that an agent is installed in: the file of Claude Code can be called
    /// `2.1.358`, and that of Cursor `node`. A folder with the name of an agent
    /// is not enough, since a user or a project can have it too.
    private static func isAgent(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        return ["claude", "codex", "codex-cli", "cursor-agent"].contains(parts.last)
            || zip(parts, parts.dropFirst()).contains { folder, next in
                [["claude", "versions"], ["cursor-agent", "versions"], ["codex-cli", "bin"], ["Caskroom", "codex"]]
                    .contains([folder, next])
            }
    }
}
