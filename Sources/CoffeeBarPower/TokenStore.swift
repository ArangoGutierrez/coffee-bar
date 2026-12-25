// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import CoffeeBarCore
import Darwin
import Foundation

public protocol TokenStoring: Sendable {
    /// Empty when nothing was saved yet.
    func load() throws -> TokenLedger
    func save(_ ledger: TokenLedger) throws
    /// Keeps a file that cannot be read under another name, so that counting can
    /// go on without destroying it. `nil` when there is no file.
    func setAside(on day: Day) throws -> URL?
    /// The ledger, and every copy that was set aside.
    func delete() throws
}

public enum TokenStoreError: Error, Equatable {
    case notAPlainFile
    case tooLarge
    case system(Int32)
}

/// The ledger as one JSON file that only this user can read.
public struct TokenStore: TokenStoring {

    /// Beside the sockets.
    public static var defaultPath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/coffee-bar/tokens.json")
            .path
    }

    /// 90 full days come to a fraction of this.
    static let largestFile = 64 * 1024 * 1024
    private static let asidePrefix = "tokens-set-aside-"

    private let path: String
    private var folder: String { (path as NSString).deletingLastPathComponent }
    private var temporary: String { path + ".new" }

    public init(path: String = TokenStore.defaultPath) {
        self.path = path
    }

    public func load() throws -> TokenLedger {
        // Without `O_NONBLOCK` a pipe at this path would stop the app here.
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            switch errno {
            case ENOENT: return TokenLedger()
            case ELOOP: throw TokenStoreError.notAPlainFile
            default: throw TokenStoreError.system(errno)
            }
        }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var status = stat()
        guard fstat(descriptor, &status) == 0 else { throw TokenStoreError.system(errno) }
        guard status.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
            throw TokenStoreError.notAPlainFile
        }
        guard status.st_size <= off_t(Self.largestFile) else { throw TokenStoreError.tooLarge }
        return try JSONDecoder().decode(TokenLedger.self, from: file.readToEnd() ?? Data())
    }

    /// Writes a new file and moves it over the old one, so there is a whole
    /// ledger at every moment. A link at the path is replaced, never followed.
    public func save(_ ledger: TokenLedger) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(ledger)

        let files = FileManager.default
        try files.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)

        // One may be left from an app that was stopped while it wrote.
        unlink(temporary)
        let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw TokenStoreError.system(errno) }
        do {
            let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try file.write(contentsOf: data)
            try file.synchronize()
            try file.close()
            guard rename(temporary, path) == 0 else { throw TokenStoreError.system(errno) }
        } catch {
            unlink(temporary)
            throw error
        }
    }

    public func setAside(on day: Day) throws -> URL? {
        for number in 1...99 {
            let name = Self.asidePrefix + day.text + (number == 1 ? "" : "-\(number)") + ".json"
            let target = (folder as NSString).appendingPathComponent(name)
            // Fails when the name is taken, so an earlier copy is never lost.
            if renamex_np(path, target, UInt32(RENAME_EXCL)) == 0 { return URL(fileURLWithPath: target) }
            if errno == ENOENT { return nil }
            guard errno == EEXIST else { throw TokenStoreError.system(errno) }
        }
        throw TokenStoreError.system(EEXIST)
    }

    public func delete() throws {
        let copies = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [])
            .filter { $0.hasPrefix(Self.asidePrefix) && $0.hasSuffix(".json") }
            .map { (folder as NSString).appendingPathComponent($0) }
        for file in [path, temporary] + copies where unlink(file) != 0 && errno != ENOENT {
            throw TokenStoreError.system(errno)
        }
    }
}
