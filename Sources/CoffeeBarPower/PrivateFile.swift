// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Darwin
import Foundation

public enum PrivateFileError: Error, Equatable {
    case notCreated(String)
    case notOnDisk(Int32)
}

/// Writes a small file that must survive a crash and that nobody else may read.
enum PrivateFile {

    // Owner-only, per SECURITY.md. Not left to the process umask, which on a
    // stock account is 0755 and 0644: such a file names processes and apps, and
    // a world-writable one would let any local user choose what a later run
    // acts on.
    private static let directoryMode = 0o700
    private static let fileMode = 0o600

    /// Writes to a sibling temp file, forces it to stable storage with
    /// `F_FULLFSYNC`, atomically renames, then barriers the parent directory so
    /// the new NAME is durable and not only the bytes behind it.
    ///
    /// Plain `fsync(2)` on macOS pushes to the drive cache and can be lost on
    /// power failure.
    static func write(_ data: Data, to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: directoryMode])
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: tmp.path, contents: nil,
                                             attributes: [.posixPermissions: fileMode]) else {
            throw PrivateFileError.notCreated(tmp.path)
        }
        do {
            let handle = try FileHandle(forWritingTo: tmp)
            defer { try? handle.close() }
            try handle.write(contentsOf: data)
            if fcntl(handle.fileDescriptor, F_FULLFSYNC) == -1 { throw PrivateFileError.notOnDisk(errno) }
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }

        // `.usingNewMetadataOnly` carries the temp file's mode across the rename
        // rather than the destination's, so a file that an earlier build left at
        // 0644 is repaired by the next write. Changing the mode after the rename
        // would leave a window in which everybody can read it.
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp, options: .usingNewMetadataOnly)

        // The rename is a change of the folder: syncing the file's contents does
        // not make its NAME durable. Best-effort, because the bytes are already
        // on the disk.
        let dirFD = open(dir.path, O_RDONLY)
        if dirFD >= 0 {
            _ = fcntl(dirFD, F_FULLFSYNC)
            close(dirFD)
        }
    }
}
