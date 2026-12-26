// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Darwin
import Foundation

/// Asks the kernel whether any process still holds a unix socket bound to a path.
///
/// A refused connection cannot answer that. A socket file nobody serves refuses,
/// and so does a live listener whose queue is full, for as long as it stays full.
/// The first must be taken over after an upgrade and the second must never be.
enum SocketHolders {

    /// `true` when a process holds it, and also when the process list cannot be
    /// read: taking a live socket leaves its owner deaf with no error to report,
    /// while refusing to start is visible in the panel.
    ///
    /// Another user's processes cannot be inspected and are skipped. They cannot
    /// reach the 0700 directory the socket is in.
    static func anyProcessHolds(_ path: String) -> Bool {
        let expected = proc_listallpids(nil, 0)
        guard expected > 0 else { return true }
        // Room for processes that start between the two calls.
        var pids = [pid_t](repeating: 0, count: Int(expected) + 64)
        let listed = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        guard listed > 0 else { return true }
        let wanted = canonical(path)
        return pids.prefix(Int(listed)).contains { $0 > 0 && process($0, holds: wanted) }
    }

    private static func process(_ pid: pid_t, holds wanted: String) -> Bool {
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return false }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(),
                                        count: Int(bytes) / stride + 16)
        let filled = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &descriptors,
                                  Int32(descriptors.count * stride))
        guard filled > 0 else { return false }
        return descriptors.prefix(Int(filled) / stride).contains {
            guard $0.proc_fdtype == PROX_FDTYPE_SOCKET,
                  let bound = boundPath(of: $0.proc_fd, in: pid) else { return false }
            return canonical(bound) == wanted
        }
    }

    private static func boundPath(of descriptor: Int32, in pid: pid_t) -> String? {
        var info = socket_fdinfo()
        let size = Int32(MemoryLayout<socket_fdinfo>.size)
        guard proc_pidfdinfo(pid, descriptor, PROC_PIDFDSOCKETINFO, &info, size) == size,
              info.psi.soi_kind == SOCKINFO_UN else { return nil }
        let path = withUnsafeBytes(of: &info.psi.soi_proto.pri_un.unsi_addr.ua_sun.sun_path) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }

    /// The directory resolved and the last component left alone, so `/var` and
    /// `/private/var` compare equal and a link AT the path is not followed.
    private static func canonical(_ path: String) -> String {
        let directory = (path as NSString).deletingLastPathComponent
        guard let resolved = realpath(directory, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved) + "/" + (path as NSString).lastPathComponent
    }
}
