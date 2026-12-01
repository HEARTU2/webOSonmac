// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Darwin

// MARK: - Permission-restricted IPC directories

/// mkdirat/openat keeps each lookup relative to a verified directory descriptor.
/// Refuse pre-created symlinks and other owners. Tighten legacy permissions only
/// through a verified descriptor, never by chmodding an attacker-replaceable path.
package enum SecureIPC {
    package static func prepare(base: URL, namespace: String, device: String) throws {
        guard [namespace, device].allSatisfy({ name in
            !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
        }) else { throw SocketError(message: "invalid IPC directory name") }
        // /tmp is a system-managed symlink on macOS. Resolve this trusted base
        // only; neither untrusted child component is ever resolved as a path.
        // Use realpath(3): Foundation's resolvingSymlinksInPath() leaves "/tmp"
        // unresolved, and O_NOFOLLOW then refuses it.
        guard let resolvedBase = Darwin.realpath(base.path, nil) else { throw errnoMessage("resolve IPC base") }
        defer { free(resolvedBase) }
        let trustedBase = String(cString: resolvedBase)
        let baseFD = Darwin.open(trustedBase, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard baseFD >= 0 else { throw errnoMessage("open IPC base") }
        defer { Darwin.close(baseFD) }
        var baseInfo = stat()
        guard fstat(baseFD, &baseInfo) == 0,
              baseInfo.st_uid == 0 || baseInfo.st_uid == getuid(),
              (baseInfo.st_mode & 0o022 == 0 || baseInfo.st_mode & S_ISVTX != 0) else {
            throw SocketError(message: "IPC base must be owned by root/current user and not freely replaceable")
        }
        let namespaceFD = try createPrivateChild(parent: baseFD, name: namespace)
        defer { Darwin.close(namespaceFD) }
        let deviceFD = try createPrivateChild(parent: namespaceFD, name: device)
        Darwin.close(deviceFD)
    }

    private static func createPrivateChild(parent: Int32, name: String) throws -> Int32 {
        if mkdirat(parent, name, 0o700) != 0 && errno != EEXIST {
            throw errnoMessage("create private IPC directory")
        }
        let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw errnoMessage("IPC directory is not a real directory") }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFDIR else {
            Darwin.close(fd)
            throw SocketError(message: "IPC directory must be a real directory owned by this user: \(name)")
        }
        if info.st_mode & 0o7777 != 0o700 {
            guard fchmod(fd, 0o700) == 0, fstat(fd, &info) == 0, info.st_mode & 0o7777 == 0o700 else {
                Darwin.close(fd)
                throw SocketError(message: "cannot restrict IPC directory to mode 0700: \(name)")
            }
        }
        return fd
    }
}

/// One VM across native app instances and CLI launchers. The descriptor is also
/// inherited as QEMU's unused standard input so an app crash cannot release the
/// lock while its guest is still alive. Never explicitly unlock a shared open
/// description; closing the final owner releases the advisory lock.
package final class VMExecutionLock {
    package let file: FileHandle

    package init(directory: URL, busyMessage: String = "Another device is running. Stop it before starting this device.") throws {
        let parent = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw errnoMessage("open execution lock directory") }
        defer { Darwin.close(parent) }
        var parentInfo = stat()
        guard fstat(parent, &parentInfo) == 0, parentInfo.st_uid == getuid(), parentInfo.st_mode & 0o7777 == 0o700 else {
            throw SocketError(message: "execution lock directory is not private")
        }
        let fd = openat(parent, "vm.lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw errnoMessage("open execution lock") }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFREG,
              info.st_mode & 0o7777 == 0o600 else {
            Darwin.close(fd)
            throw SocketError(message: "execution lock must be a private user-owned regular file")
        }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(fd)
            throw SocketError(message: busyMessage)
        }
        file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    deinit { try? file.close() }
}
