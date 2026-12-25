// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import Foundation

public protocol QuitAppsStoring: Sendable {
    func load() -> [QuitApp]
    func save(_ apps: [QuitApp]) throws
}

/// The apps that the user let coffee-bar quit, on the disk until they run again.
/// Without it a crash of coffee-bar would forget what was open.
public struct QuitAppsStore: QuitAppsStoring {

    public static let userURL = FileDemotionJournalStore.userURL.deletingLastPathComponent()
        .appendingPathComponent("quit-apps.json")

    private let url: URL

    public init(url: URL = QuitAppsStore.userURL) {
        self.url = url
    }

    /// Empty also for a file that cannot be read. All that is lost then is an
    /// offer to open some apps.
    public func load() -> [QuitApp] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([QuitApp].self, from: Data(contentsOf: url))) ?? []
    }

    public func save(_ apps: [QuitApp]) throws {
        guard !apps.isEmpty else {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            return
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try PrivateFile.write(encoder.encode(apps), to: url)
    }
}
