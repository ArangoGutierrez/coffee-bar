// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import Foundation

/// Reads the files that decide where Claude Code sends metrics. It writes none.
///
/// Read again every time: an organisation can take the decision over while the
/// app runs. A managed source counts whichever of them Claude Code would pick,
/// because which one that is depends on the organisation's setup.
public struct TapWiringReader: Sendable {

    private static let managedFolder = "/Library/Application Support/ClaudeCode"
    private static let profile = "com.anthropic.claudecode.plist"
    private static let settingsFile = "managed-settings.json"
    private static let dropInFolder = "managed-settings.d"

    private let managedFolder: URL
    private let managedPreferences: [URL]
    private let remoteSettings: URL
    private let ownSettings: URL

    /// Where Claude Code looks on this Mac.
    public init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.init(managedFolder: URL(fileURLWithPath: Self.managedFolder),
                  managedPreferences: [
                      URL(fileURLWithPath: "/Library/Managed Preferences/\(Self.profile)"),
                      URL(fileURLWithPath: "/Library/Managed Preferences/\(NSUserName())/\(Self.profile)"),
                  ],
                  remoteSettings: home.appending(path: ".claude/remote-settings.json"),
                  ownSettings: home.appending(path: ".claude/settings.json"))
    }

    init(managedFolder: URL, managedPreferences: [URL], remoteSettings: URL, ownSettings: URL) {
        self.managedFolder = managedFolder
        self.managedPreferences = managedPreferences
        self.remoteSettings = remoteSettings
        self.ownSettings = ownSettings
    }

    static var livePaths: [String] {
        let live = TapWiringReader()
        return ([live.managedFolder.appending(path: settingsFile), live.managedFolder.appending(path: dropInFolder)]
            + live.managedPreferences + [live.remoteSettings, live.ownSettings]).map(\.path)
    }

    public func claudeWiring(socketPath: String) -> TapWiring {
        do {
            var decided: Set<String> = []
            for file in try managedFiles() {
                guard let settings = try read(file) else { continue }
                // A program makes these settings, and what it says is not here.
                guard settings["policyHelper"] == nil else { throw Unreadable(name: file.lastPathComponent) }
                decided.formUnion(TapWiring.telemetryNames(in: settings))
            }
            guard decided.isEmpty else { return .managed(decided.sorted()) }
        } catch {
            return .unreadable((error as? Unreadable)?.name ?? "")
        }
        do {
            return try read(ownSettings).map { .reading(ownSettings: $0, socketPath: socketPath) } ?? .notWired
        } catch {
            return .ownUnreadable
        }
    }

    private struct Unreadable: Error { let name: String }

    private func managedFiles() throws -> [URL] {
        let folder = managedFolder.appending(path: Self.dropInFolder)
        var files = [managedFolder.appending(path: Self.settingsFile)]
        do {
            files += try FileManager.default.contentsOfDirectory(atPath: folder.path)
                .filter { $0.hasSuffix(".json") }.sorted()
                .map { folder.appending(path: $0) }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // Most Macs have none.
        } catch {
            throw Unreadable(name: Self.dropInFolder)
        }
        return files + managedPreferences + [remoteSettings]
    }

    /// `nil` when there is no such file.
    private func read(_ file: URL) throws -> [String: Any]? {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        } catch {
            throw Unreadable(name: file.lastPathComponent)
        }
        let object = file.pathExtension == "plist"
            ? try? PropertyListSerialization.propertyList(from: data, format: nil)
            : try? JSONSerialization.jsonObject(with: data)
        guard let settings = object as? [String: Any] else { throw Unreadable(name: file.lastPathComponent) }
        return settings
    }
}
