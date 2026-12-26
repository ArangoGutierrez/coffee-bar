// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Darwin
import Network

@_silgen_name("flock")
private func lockSocketFile(_ descriptor: Int32, _ operation: Int32) -> Int32

/// A unix socket only this user can reach, and only one listener can own.
///
/// It holds what every socket of this app needs before a byte is read: the 0700
/// directory, the lock, the check for another owner, the 0600 mode, the identity
/// of the node and the cap on connections. What a connection says is its
/// caller's business.
final class PrivateSocket: @unchecked Sendable {

    /// `sun_path[104]` in `sys/un.h`, minus the terminating NUL.
    private static let maximumPathBytes = 103

    private let path: String
    private let maximumConnections: Int
    private let lock = NSLock()
    private(set) var listener: NWListener?
    private var activeConnections = 0

    /// Keep the lock file in place and retain its lease until cancellation.
    private final class SocketLease: @unchecked Sendable {
        private var descriptor: Int32

        init(path: String) throws {
            let lockPath = path + ".lock"
            let fd = Darwin.open(lockPath, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
            guard fd >= 0 else { throw IngestError.socketPathBlocked(lockPath) }
            var opened = stat()
            var named = stat()
            guard fstat(fd, &opened) == 0, lstat(lockPath, &named) == 0,
                  opened.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
                  opened.st_uid == geteuid(), opened.st_nlink == 1,
                  opened.st_mode & 0o077 == 0,
                  opened.st_dev == named.st_dev, opened.st_ino == named.st_ino else {
                Darwin.close(fd)
                throw IngestError.socketPathBlocked(lockPath)
            }
            guard lockSocketFile(fd, LOCK_EX | LOCK_NB) == 0 else {
                let error = errno
                Darwin.close(fd)
                if error == EWOULDBLOCK { throw IngestError.alreadyServing(path) }
                throw IngestError.socketPathBlocked(lockPath)
            }
            descriptor = fd
        }

        deinit { release() }

        func release() {
            guard descriptor >= 0 else { return }
            // A child that is being started has a copy of the descriptor until
            // its `exec`, and the lock would last as long as that.
            _ = lockSocketFile(descriptor, LOCK_UN)
            Darwin.close(descriptor)
            descriptor = -1
        }

        private func identity(_ path: String) -> String? {
            var node = stat()
            guard lstat(path, &node) == 0,
                  node.st_mode & mode_t(S_IFMT) == mode_t(S_IFSOCK) else { return nil }
            return "\(node.st_dev):\(node.st_ino):\(node.st_birthtimespec.tv_sec):\(node.st_birthtimespec.tv_nsec)"
        }

        func ownsNode(at path: String) -> Bool {
            guard let identity = identity(path) else { return false }
            var bytes = [UInt8](repeating: 0, count: 256)
            let count = pread(descriptor, &bytes, bytes.count, 0)
            guard count > 0 else { return false }
            return String(bytes: bytes.prefix(count), encoding: .utf8) == identity
        }

        func recordNode(at path: String) {
            guard let identity = identity(path) else { return }
            let bytes = Array(identity.utf8)
            guard ftruncate(descriptor, 0) == 0 else { return }
            _ = bytes.withUnsafeBytes { pwrite(descriptor, $0.baseAddress, $0.count, 0) }
        }
    }

    /// Which socket node this listener bound, captured when it reported
    /// `.ready`. Non-nil IS "ready". See `isReady`.
    ///
    /// It replaces a plain `Bool`. Two fields that have to agree would be one
    /// more invariant to keep, and this one carries strictly more than the flag
    /// did. The write sites are here, the `.ready` state, `stop()`, and
    /// `forget(_:)` for a listener that failed.
    private var boundNode: NodeIdentity?

    /// Identifies one node on one filesystem.
    ///
    /// Device AND inode. An inode number is unique only within a filesystem,
    /// and the socket path is user-configurable at the initialiser, so the two
    /// have to travel together.
    private struct NodeIdentity: Equatable {
        let device: dev_t
        let inode: ino_t
    }

    init(path: String, maximumConnections: Int) {
        self.path = path
        self.maximumConnections = maximumConnections
    }

    /// True once the socket is bound AND its mode has been tightened.
    ///
    /// The tests use it to wait for the bind instead of racing it: the node
    /// appears at bind time but the mode only changes on `.ready`, so
    /// `fileExists` is not the same question.
    ///
    /// It is the panel's answer to "is this process serving", which no read of
    /// the user's settings file can give.
    ///
    /// A stored flag alone answered for the PAST. It was written at exactly
    /// three sites (the initialiser, the `.ready` state and `stop()`), so
    /// `stop()` was the only thing that ever cleared it, and a node that went
    /// away while the process ran left it true. Measured: the user deletes the
    /// node, `curl` fails at exit 7, every event is lost, and the panel reports
    /// no problem at all, because `ingestListening` was this value.
    ///
    /// So the flag became a precondition and the node became the proof. The
    /// question asked is IDENTITY, not existence: is the node at the path the
    /// one this listener bound. A type check cannot answer it. The scenario
    /// recorded at the `occupant` call site below (a second binder unlinks the
    /// node and binds its own, and this listener is left `.ready` on an
    /// unlinked inode, deaf for ever) leaves a socket of exactly the right
    /// type at the path. Only device and inode tell the two apart.
    ///
    /// `lstat`, never `stat`. A symlink at the path answers false even when it
    /// resolves to this listener's own socket. The node has then left the 0700
    /// directory, which is the whole access control of design §4, so answering
    /// true would report a security property the app no longer has.
    ///
    /// The lock is released BEFORE the syscall. This is polled in tight loops,
    /// not only on the 30 s refresh, and `admit` takes the same lock on every
    /// connection. Measured at 1.3 µs per call, which is 0.0067 % of a core at
    /// one call per 20 ms. No ratio against the bare flag is quoted: that
    /// multiplier moves with machine load, where both absolutes reproduce.
    ///
    /// `stop()` still clears the identity, and that is still load-bearing: it
    /// leaves the node in place on purpose, so the node alone cannot say that
    /// this listener stopped.
    var isReady: Bool {
        lock.lock()
        let bound = boundNode
        lock.unlock()
        guard let bound else { return false }
        return Self.nodeIdentity(atPath: path) == bound
    }

    /// How many connections are being served right now.
    ///
    /// Internal, so the connection-cap tests can sequence a flood deterministically
    /// rather than guessing when the listener has accepted.
    var activeConnectionCount: Int {
        lock.lock(); defer { lock.unlock() }
        return activeConnections
    }

    /// Binds the path and hands every admitted connection to `onConnection`.
    ///
    /// Both closures get a connection already started on the main queue. The
    /// caller of `onConnection` owes one `connectionEnded()` for it; a refused
    /// connection holds no slot and owes nothing.
    /// `onChange` is called on the main thread once the bind is decided, and
    /// again if the listener fails later. `isReady` then has the answer.
    func start(onConnection: @escaping @Sendable (NWConnection) -> Void,
               onRefused: @escaping @Sendable (NWConnection) -> Void,
               onChange: @escaping @Sendable () -> Void = {}) throws {
        let path = self.path
        guard path.utf8.count <= Self.maximumPathBytes else {
            throw IngestError.socketPathTooLong(path.utf8.count)
        }

        lock.lock()
        let alreadyRunning = listener != nil
        lock.unlock()
        // Checked before the probe below, which cannot tell our own live node
        // from another process's. Reported rather than silently ignored: a
        // second `start()` that does nothing leaves the caller's NEW handler
        // unwired while events keep reaching the old one.
        guard !alreadyRunning else { throw IngestError.alreadyServing(path) }

        let directory = (path as NSString).deletingLastPathComponent

        // The 0700 directory is created BEFORE the bind, and that ordering is
        // load-bearing. A bare bind under umask 022 creates the node at 0755,
        // measured, and the change to 0600 only lands once the listener reports
        // `.ready`. Inside that window the socket is world-connectable. A parent
        // directory no other user can traverse closes it outright.
        do {
            try FileManager.default.createDirectory(
                atPath: directory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            // `createDirectory` applies the attributes only when it CREATES the
            // directory, so an existing one keeps whatever mode it had.
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: directory)
        } catch {
            throw IngestError.directoryUnwritable(directory)
        }

        // Held from here on, so no other listener of this version can bind the
        // path. Versions up to 0.3.1 do not take this lock, so a node it does
        // not name is checked for a living holder below before it is removed.
        let lease = try SocketLease(path: path)

        // Never take a path something else is answering on. Measured: a second
        // instance that unlinked and rebound left the first one `.ready` on an
        // unlinked inode, deaf forever and with no error to report.
        switch Self.occupant(atPath: path) {
        case .absent:
            break
        case .live:
            throw IngestError.alreadyServing(path)
        case .blocked:
            throw IngestError.socketPathBlocked(path)
        case .stale:
            // The lock file does not name this socket: 0.3.1 left it, or 0.3.1
            // ran after this version did. Refusing it outright kept ingest dead
            // on every launch after an upgrade. The refused connection is not
            // proof that it is dead, so the kernel is asked who holds it.
            if Self.nodeType(atPath: path) == mode_t(S_IFSOCK), !lease.ownsNode(at: path),
               SocketHolders.anyProcessHolds(path) {
                throw IngestError.alreadyServing(path)
            }
            // A force-quit leaves the node behind and the next bind would fail
            // on it. Removing a node NOTHING answers on is how every unix-socket
            // server starts.
            try? FileManager.default.removeItem(atPath: path)
            // The AFTER-STATE, not the return. `try?` is right here: the node
            // may legitimately have gone by itself between the probe and this
            // line, and that error means nothing. But a node that SURVIVES
            // means everything. Measured: a dangling symlink plus
            // `lchflags(path, UF_IMMUTABLE)`, a USER flag any process under this
            // account can set on its own link, made the delete fail silently.
            // The bind then went THROUGH the surviving link and the socket
            // landed at the far end, which is the relocation this probe exists
            // to stop, reached by a second route.
            //
            // Refusing is the only honest answer. Recovery is what makes
            // `.stale` the right classification for a link, and where the
            // recovery cannot happen there is nothing left to prefer it for.
            guard Self.nodeType(atPath: path) == nil else {
                throw IngestError.socketPathBlocked(path)
            }
        }

        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .unix(path: path)
        parameters.allowLocalEndpointReuse = true

        let listener = try NWListener(using: parameters)

        listener.stateUpdateHandler = { [weak self, weak listener, lease] state in
            switch state {
            case .cancelled:
                lease.release()
                return
            // `.waiting` too. A local socket has nothing to wait for, and nobody
            // would be told that it never came.
            case .failed, .waiting:
                // Before the lock is let go. The node outlives its listener, so
                // `isReady` would go on answering for a dead one.
                let wasCurrent = listener.map { self?.forget($0) == true } == true
                lease.release()
                listener?.cancel()
                if wasCurrent { onChange() }
                return
            case .ready:
                lease.recordNode(at: path)
            default:
                return
            }
            // The node exists only once the bind has happened.
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600], ofItemAtPath: path)
            guard let self else { return }
            defer { onChange() }
            // Identity, not existence. A capture that fails means no socket of
            // ours is at the path, which is what `isReady` would answer in any
            // case, so nothing is stored and this listener reports false.
            guard let identity = Self.nodeIdentity(atPath: path) else { return }
            self.lock.lock()
            self.boundNode = identity
            self.lock.unlock()
        }

        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            self.admit(connection, onConnection: onConnection, onRefused: onRefused)
        }

        // This queue carries `stateUpdateHandler` and `newConnectionHandler`.
        // Both take the lock and are correct on any queue; `.main` is chosen so
        // that the listener, every connection and every idle timer are
        // serialised by ONE queue.
        //
        // It is NOT the line that pins the delivery thread. Measured by
        // mutation: moving this alone to `.global()` left
        // `deliveryHappensOnTheMainThread` GREEN. The line that carries that
        // invariant is `connection.start(queue: .main)` in `admit`.
        //
        // Kept first, so that a failure on the main queue finds it.
        lock.lock()
        self.listener = listener
        self.activeConnections = 0
        lock.unlock()
        listener.start(queue: .main)
    }

    /// Drops a listener that failed by itself, and says whether it was still the
    /// current one.
    private func forget(_ failed: NWListener) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard listener === failed else { return false }
        listener = nil
        boundNode = nil
        return true
    }

    private func admit(_ connection: NWConnection,
                       onConnection: (NWConnection) -> Void,
                       onRefused: (NWConnection) -> Void) {
        lock.lock()
        let admitted = activeConnections < maximumConnections
        if admitted { activeConnections += 1 }
        lock.unlock()

        // `.main` is load-bearing, not a default. THIS is the queue every
        // receive callback runs on, so it is the queue events are delivered on.
        // `ServingModel` reaches the main actor from that callback with
        // `MainActor.assumeIsolated`, the same discipline `startMonitoring`
        // already uses for its `Timer`, and delivering from any other queue
        // makes that call TRAP at runtime. Proved by mutation: `.global()` here
        // turns `deliveryHappensOnTheMainThread` red.
        connection.start(queue: .main)

        if admitted { onConnection(connection) } else { onRefused(connection) }
    }

    /// Gives back the slot of one admitted connection.
    func connectionEnded() {
        lock.lock(); defer { lock.unlock() }
        // Clamped because `stop()` zeroes the counter while connections may
        // still be draining.
        activeConnections = max(0, activeConnections - 1)
    }

    /// Cancels the listener and LEAVES the socket node in place.
    ///
    /// Unlinking here was a measured defect. The node at the path is not always
    /// ours: once a second instance had rebound it, this call deleted the LIVE
    /// node of the instance that had replaced us, and ingest was dead while the
    /// app looked healthy. Nothing is lost by leaving it: `start()` removes a
    /// node nothing answers on.
    func stop() {
        lock.lock()
        let cancelling = listener
        listener = nil
        activeConnections = 0
        boundNode = nil
        lock.unlock()
        cancelling?.cancel()
    }

    // MARK: - Who owns the node

    private enum Occupant {
        /// Nothing at the path.
        case absent
        /// Something is there, and nothing answers on it.
        case stale
        /// Something answers, or we cannot prove otherwise.
        case live
        /// Something is there that must not, or cannot, be cleared out.
        case blocked
    }

    /// Asks the node itself whether anybody is serving on it.
    ///
    /// Existence proves nothing: the node outlives the process that bound it.
    /// A connection can prove a live owner, but refusal alone cannot prove death.
    private static func occupant(atPath path: String) -> Occupant {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
           isDirectory.boolValue {
            // `removeItem` on a directory takes everything under it, and a
            // directory answers exactly like a leftover regular file does
            // (ENOTSOCK). Refuse rather than delete.
            return .blocked
        }

        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        // Unprovable is treated as live throughout: refusing to start is
        // recoverable and visible, and taking a live node away from another
        // instance is neither.
        guard descriptor >= 0 else { return .live }
        defer { Darwin.close(descriptor) }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            return .live
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }

        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if connected == 0 { return .live }

        // Measured on macOS, not read from a manual page: ENOENT for no node at
        // all, ECONNREFUSED for a bound node whose owner has gone, ENOTSOCK for
        // a plain file left at the path.
        switch errno {
        case ENOENT:
            // `connect` FOLLOWS a symlink, so a DANGLING one answers ENOENT,
            // the same errno an empty path gives. `lstat` tells the two apart,
            // because it does not follow the link.
            //
            // Answering `.absent` for both was measured to RELOCATE the live
            // socket. `.absent` removes nothing, so `NWListener` bound through
            // the link and created the node at the link's target. The 0700
            // directory above then guarded a path nothing was serving on. The
            // 0755 bind window documented there is not created by the link and
            // measured 0.2 ms; what the link does is move that known window out
            // of the directory that closes it. The loss is defence in depth.
            //
            // `.stale` rather than `.blocked`, deliberately. `removeItem` does
            // not follow a symlink, so it takes the LINK, and a dangling link
            // has no target left to take. Recovery is free for a dangling link.
            //
            // That is a preference, not an absolute. A refusal is NOT uniquely
            // bad: a link to a directory already gives a standing refusal this
            // app cannot clear itself, and the design accepts that outcome. So
            // `.blocked` is chosen wherever recovery is not free, including a
            // delete that fails, above.
            //
            // ENOENT also describes a dangling symlink.
            return Self.nodeType(atPath: path) == mode_t(S_IFLNK) ? .stale : .absent
        case ECONNREFUSED:
            // The target may be a live legacy socket with a full backlog.
            return Self.nodeType(atPath: path) == mode_t(S_IFLNK) ? .live : .stale
        case ENOTSOCK: return .stale
        default: return .live
        }
    }

    /// The type bits of the node AT `path`, or nil when there is nothing there.
    ///
    /// `lstat`, never `stat`. Both callers ask about the object at the path
    /// itself rather than about what it resolves to.
    private static func nodeType(atPath path: String) -> mode_t? {
        var status = stat()
        guard lstat(path, &status) == 0 else { return nil }
        return status.st_mode & mode_t(S_IFMT)
    }

    /// Which SOCKET node is at `path`, or nil when the path does not hold one.
    ///
    /// `lstat`, never `stat`, for the reason `isReady` gives: a symlink must
    /// answer nil even when it resolves to this listener's own socket.
    private static func nodeIdentity(atPath path: String) -> NodeIdentity? {
        var status = stat()
        guard lstat(path, &status) == 0 else { return nil }
        guard status.st_mode & mode_t(S_IFMT) == mode_t(S_IFSOCK) else { return nil }
        return NodeIdentity(device: status.st_dev, inode: status.st_ino)
    }
}
