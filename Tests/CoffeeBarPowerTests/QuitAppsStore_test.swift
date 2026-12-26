// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
import CoffeeBarCore
import CoffeeBarPower

private let folder = FileManager.default.temporaryDirectory.appending(path: "cb-quit-\(UUID().uuidString)")
private let apps = [QuitApp(id: "com.example.music", name: "Music", quitAt: Date(timeIntervalSince1970: 1_000_000),
                            path: "/Applications/Music.app", pids: [7]),
                    QuitApp(id: "com.example.browser", name: "Browser", quitAt: Date(timeIntervalSince1970: 1_000_060),
                            path: "/Applications/Browser.app", pids: [8, 9])]

@Test func theAppsThatWereQuitSurviveACrashInAFileOfTheUser() throws {
    let url = folder.appending(path: "a/quit-apps.json")
    defer { try? FileManager.default.removeItem(at: folder.appending(path: "a")) }
    let store = QuitAppsStore(url: url)
    #expect(store.load() == [])
    try store.save(apps)
    #expect(QuitAppsStore(url: url).load() == apps)
    let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    #expect(mode == 0o600)
    #expect(try String(contentsOf: url, encoding: .utf8).contains("1970-01-12T13:46:40Z"))
    try store.save([])
    #expect(!FileManager.default.fileExists(atPath: url.path), "nothing to remember, no file")
}

@Test func aFileThatIsNoListIsNoOffer() throws {
    let url = folder.appending(path: "b/quit-apps.json")
    defer { try? FileManager.default.removeItem(at: folder.appending(path: "b")) }
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("not json".utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
    let store = QuitAppsStore(url: url)
    #expect(store.load() == [])
    try store.save(apps)
    #expect(store.load() == apps)
    let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    #expect(mode == 0o600, "others could read the file that was there before")
}

@Test func theStoreIsBesideTheOtherStateOfTheApp() {
    #expect(QuitAppsStore.userURL.path.hasSuffix("/Library/Application Support/coffee-bar/state/quit-apps.json"))
}
