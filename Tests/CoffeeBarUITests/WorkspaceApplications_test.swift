// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import AppKit
import Testing
import CoffeeBarCore
@testable import CoffeeBarUI

private func bundle(_ id: String, at url: URL) throws {
    let contents = url.appending(path: "Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id], format: .xml, options: 0)
    try info.write(to: contents.appending(path: "Info.plist"))
}

/// A Mac of a developer has several copies of one app, and macOS picks one of
/// them for an identifier.
@Test func theAppThatIsOpenedAgainIsTheOneThatWasQuit() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "cb-open-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let mine = folder.appending(path: "Mine.app"), other = folder.appending(path: "Other.app")
    let chosenByMacOS = folder.appending(path: "Built.app")
    try bundle("com.example.game", at: mine)
    try bundle("com.example.else", at: other)
    func opened(_ path: String) -> URL? {
        WorkspaceApplications.location(
            of: QuitApp(id: "com.example.game", name: "Game", quitAt: Date(), path: path, pids: []),
            otherwise: { $0 == "com.example.game" ? chosenByMacOS : nil })
    }
    #expect(opened(mine.path)?.path == mine.path)
    #expect(opened(other.path) == chosenByMacOS, "another app is there now")
    #expect(opened(folder.appending(path: "Gone.app").path) == chosenByMacOS, "it was moved or deleted")
    #expect(opened("") == chosenByMacOS)
}

@Test(.enabled(if: !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").isEmpty,
               "needs a Mac on which somebody is logged in"))
func aRunningAppIsKnownWithThePlaceItIsIn() {
    let finder = WorkspaceApplications().runningApplications().first { $0.id == "com.apple.finder" }
    #expect(finder?.path == "/System/Library/CoreServices/Finder.app")
}
