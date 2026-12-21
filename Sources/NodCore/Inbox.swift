import Foundation
import Darwin
import os

public struct Ticket: Sendable {
  public let id: UUID
  public let request: PushRequest
  public let bundle: URL
  public func cleanup() {
    unlink(bundle.path)
    rmdir(bundle.deletingLastPathComponent().path)
  }
}

/// The inbox is entirely untrusted. Only read fixed, bounded regular files via
/// directory descriptors. Never open a working directory supplied by a caller.
public actor Inbox {
  public enum Failure: String, LocalizedError {
    case unsafe = "Cannot secure the Nod inbox."
    case running = "Another Nod broker is already running."
    case invalid = "Invalid or oversized Nod request."
    case write = "Could not write to the Nod inbox."
    public var errorDescription: String? { rawValue }
  }

  private let root: URL
  private let fd: Int32
  private var lastBeat = Date.distantPast
  private var held = Set<UUID>()
  private var blocked = Set<UUID>()
  private let stopped = OSAllocatedUnfairLock(initialState: false)
  public init(directory: URL = URL(fileURLWithPath: "/private/tmp/nod-\(getuid())")) throws {
    root = directory
    guard mkdir(directory.path, 0o700) == 0 || errno == EEXIST else { throw Failure.unsafe }
    let d = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard d >= 0 else { throw Failure.unsafe }
    do {
      try Self.validateDirectory(d)
      guard flock(d, LOCK_EX | LOCK_NB) == 0 else { throw Failure.running }
    } catch { close(d); throw error }
    fd = d
  }
  deinit { close(fd) }

  private static func validateDirectory(_ handle: Int32) throws {
    var st = stat()
    guard fstat(handle, &st) == 0, st.st_uid == getuid(),
      st.st_mode & 0o777 == 0o700
    else { throw Failure.unsafe }
  }

  private nonisolated func write(_ data: Data, to name: String, replace: Bool = false) throws {
    let tmp = ".\(UUID().uuidString)"
    let file = openat(fd, tmp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
    guard file >= 0 else { throw Failure.write }
    let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
    defer { unlinkat(fd, tmp, 0) }
    try handle.write(contentsOf: data)
    try handle.close()
    let flags: UInt32 = replace ? 0 : UInt32(RENAME_EXCL)
    guard renameatx_np(fd, tmp, fd, name, flags) == 0 else { throw Failure.write }
  }

  private static func enumerate(_ directory: Int32, _ visit: (String) throws -> Void) throws {
    // dup() would share the previous scan's directory offset.
    let scan = openat(directory, ".", O_DIRECTORY | O_RDONLY | O_CLOEXEC)
    guard scan >= 0 else { throw Failure.unsafe }
    guard let stream = fdopendir(scan) else { close(scan); throw Failure.unsafe }
    defer { closedir(stream) }
    while true {
      errno = 0
      guard let entry = readdir(stream) else {
        if errno != 0 { throw Failure.unsafe }
        return
      }
      let length = Int(entry.pointee.d_namlen)
      let name = withUnsafeBytes(of: &entry.pointee.d_name) {
        String(decoding: $0.prefix(length), as: UTF8.self)
      }
      if name != "." && name != ".." { try visit(name) }
    }
  }

  private func ids() throws -> [UUID] {
    var current = stat(), original = stat()
    guard lstat(root.path, &current) == 0, fstat(fd, &original) == 0,
      current.st_dev == original.st_dev, current.st_ino == original.st_ino
    else { throw Failure.unsafe }
    try Self.validateDirectory(fd)
    var result: [UUID] = []
    try Self.enumerate(fd) { name in
      guard name.hasSuffix(".request"),
        let id = UUID(uuidString: String(name.dropLast(8))),
        name == id.uuidString.lowercased() + ".request",
        !blocked.contains(id)
      else { return }
      result.append(id)
    }
    return result
  }

  // Claim a request before reading it. If cleanup cannot remove the directory
  // (e.g. unknown content), the remainder stays outside the polling namespace.
  private func claim(_ id: UUID) -> String? {
    let name = id.uuidString.lowercased() + ".request"
    let claimed = ".\(UUID().uuidString).quarantine"
    guard renameatx_np(fd, name, fd, claimed, UInt32(RENAME_EXCL)) == 0 else {
      if errno != ENOENT { blocked.insert(id) }
      return nil
    }
    return claimed
  }

  private nonisolated func clearReady() throws {
    if unlinkat(fd, "ready", 0) != 0 && errno != ENOENT {
      // A directory cannot be atomically replaced by a file. Preserve
      // unexpected contents without following or deleting anything inside.
      let stale = ".\(UUID().uuidString).quarantine"
      guard
        renameatx_np(fd, "ready", fd, stale, UInt32(RENAME_EXCL)) == 0
          || errno == ENOENT
      else { throw Failure.write }
      unlinkat(fd, stale, AT_REMOVEDIR)
    }
  }

  public func start() throws {
    // Never resume an authorization or replay orphaned requests on launch.
    try clearReady()
    for id in try ids() {
      guard let name = claim(id) else { continue }
      removeRequest(name)
      try? reply(id, .unknown("Broker restarted. Verify the destination before retrying."))
    }
    lastBeat = .distantPast
    try heartbeat()
  }

  public func heartbeat() throws {
    var st = stat()
    let exists = fstatat(fd, "ready", &st, AT_SYMLINK_NOFOLLOW) == 0
    let type = st.st_mode & S_IFMT
    if exists && type == S_IFREG && Date().timeIntervalSince(lastBeat) < 4 { return }
    try stopped.withLock { stopped in
      guard !stopped else { return }
      if exists && type == S_IFDIR { try clearReady() }
      try write(Data("Nod 1\n".utf8), to: "ready", replace: true)
    }
    lastBeat = Date()
  }
  public nonisolated func stop() {
    stopped.withLock { stopped in
      stopped = true
      unlinkat(fd, "ready", 0)
    }
  }

  public nonisolated func cancelled(_ id: UUID) -> Bool {
    var st = stat()
    return fstatat(fd, id.uuidString.lowercased() + ".cancel", &st, AT_SYMLINK_NOFOLLOW) == 0 || errno != ENOENT
  }

  private func removeRequest(_ name: String) {
    let dir = openat(fd, name, O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC)
    guard dir >= 0 else { unlinkat(fd, name, 0); return }
    defer { close(dir) }
    // Do not traverse or recursively delete unexpected content.
    unlinkat(dir, "bundle.git", 0)
    unlinkat(dir, "request.json", 0)
    unlinkat(fd, name, AT_REMOVEDIR)
  }

  private func readFile(_ dir: Int32, _ name: String, limit: Int, into output: FileHandle? = nil) throws -> Data {
    let file = openat(dir, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
    guard file >= 0 else { throw Failure.invalid }
    let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
    defer { try? handle.close() }
    var st = stat()
    guard fstat(file, &st) == 0, st.st_uid == getuid(), st.st_nlink == 1,
      st.st_mode & S_IFMT == S_IFREG, st.st_mode & 0o077 == 0,
      st.st_size > 0, st.st_size <= limit
    else { throw Failure.invalid }
    var total = 0
    var data = Data()
    while let chunk = try handle.read(upToCount: 65536), !chunk.isEmpty {
      total += chunk.count
      guard total <= limit else { throw Failure.invalid }
      if let output { try output.write(contentsOf: chunk) } else { data.append(chunk) }
    }
    guard total == st.st_size else { throw Failure.invalid }
    return data
  }

  private func take(_ id: UUID, from name: String) throws -> Ticket {
    let dir = openat(fd, name, O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC)
    guard dir >= 0 else { throw Failure.invalid }
    defer { close(dir) }
    try Self.validateDirectory(dir)
    var expected: Set<String> = ["request.json", "bundle.git"]
    try Self.enumerate(dir) { name in
      guard expected.remove(name) != nil else { throw Failure.invalid }
    }
    guard expected.isEmpty else { throw Failure.invalid }
    let data = try readFile(dir, "request.json", limit: 4096)
    let request = try JSONDecoder().decode(PushRequest.self, from: data)
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let bundle = folder.appendingPathComponent("input.bundle")
    guard mkdir(folder.path, 0o700) == 0 else { throw Failure.write }
    let ticket = Ticket(id: id, request: request, bundle: bundle)
    do {
      let f = open(bundle.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
      guard f >= 0 else { throw Failure.write }
      let output = FileHandle(fileDescriptor: f, closeOnDealloc: true)
      _ = try readFile(dir, "bundle.git", limit: 128 * 1024 * 1024, into: output)
      try output.close()
      return ticket
    } catch { ticket.cleanup(); throw error }
  }

  public func next() throws -> Ticket? {
    for id in try ids().prefix(16) {
      guard let name = claim(id) else { continue }
      defer { removeRequest(name) }
      var st = stat()
      let result = id.uuidString.lowercased() + ".result"
      guard !held.contains(id),
        fstatat(fd, result, &st, AT_SYMLINK_NOFOLLOW) != 0,
        errno == ENOENT
      else { continue }
      if cancelled(id) {
        try? reply(id, .denied)
        continue
      }
      do {
        let ticket = try take(id, from: name)
        held.insert(id)
        return ticket
      } catch {
        try? reply(id, .failed(Failure.invalid.rawValue))
      }
    }
    return nil
  }

  public func reply(_ id: UUID, _ outcome: Outcome) throws {
    let status: String, message: String
    switch outcome {
    case .pushed: (status, message) = ("pushed", "Approved and pushed.")
    case .denied: (status, message) = ("denied", "Request declined or cancelled.")
    case .failed(let reason): (status, message) = ("failed", reason)
    case .unknown(let reason): (status, message) = ("unknown", reason)
    }
    let key = id.uuidString.lowercased()
    defer { held.remove(id); unlinkat(fd, key + ".cancel", 0) }
    let result = ["status": status, "message": String(message.prefix(480))]
    try write(JSONEncoder().encode(result), to: key + ".result")
  }
}
