// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// macOS experiment for idle, trusted Flutter checkouts on the same APFS volume.
// Run with xcrun swift dev/tools/share_android_debug_libs.swift [--apply] SOURCE TARGET...
// Pass physical project paths. Stop builds and file writers before applying.
// Each target keeps its own writable files. Replacement changes the inode and
// creation time but preserves the modification time. Rebuilds can undo sharing.

import Darwin
import Foundation

private let directory =
  "build/app/intermediates/merged_native_libs/debug/mergeDebugNativeLibs/out/lib/arm64-v8a"
private let libraries = ["libflutter.so", "libVkLayer_khronos_validation.so"]

private func openDirectory(_ root: String) -> Int32 {
  let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY
  let project = open(root, flags)
  guard project >= 0 else { return -1 }
  defer { close(project) }
  var manifest = stat()
  guard fstatat(project, "pubspec.yaml", &manifest, AT_SYMLINK_NOFOLLOW) == 0,
    manifest.st_mode & S_IFMT == S_IFREG
  else { return -1 }
  return openat(project, directory, flags)
}

private func systemError() -> POSIXError {
  POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
}

// APFS exposes a common ID for files sharing an origin. Conservatively skip
// relatives, including clones whose blocks may since have diverged.
private func cloneID(_ fd: Int32) throws -> [UInt32] {
  var attributes = attrlist()
  attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
  attributes.forkattr = UInt32(ATTR_CMNEXT_CLONEID)
  // getattrlist packs the 64-bit ID immediately after a 32-bit length.
  var words = [UInt32](repeating: 0, count: 3)
  guard fgetattrlist(fd, &attributes, &words, 12, UInt32(FSOPT_ATTR_CMN_EXTENDED)) == 0
  else { throw systemError() }
  guard words[0] == 12 else { throw POSIXError(.ENOTSUP) }
  return words
}

private struct Metadata: Equatable {
  let mode: mode_t
  let group: gid_t
  let device: dev_t
  let size: off_t
  let provenance: [UInt8]

  init?(_ fd: Int32, _ info: stat) {
    guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_size > 0,
      info.st_uid == geteuid(), info.st_flags == 0, info.st_mode & 0o7000 == 0
    else { return nil }
    if let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) {
      acl_free(UnsafeMutableRawPointer(acl))
      return nil
    }
    guard errno == ENOENT else { return nil }
    // Reject custom metadata. macOS can add provenance to every build output.
    let key = "com.apple.provenance"
    var names = [CChar](repeating: 0, count: key.utf8CString.count)
    switch flistxattr(fd, &names, names.count, 0) {
    case 0:
      provenance = []
    case names.count where names == Array(key.utf8CString):
      var value = [UInt8](repeating: 0, count: 256)
      let count = fgetxattr(fd, key, &value, value.count, 0, 0)
      guard count > 0 else { return nil }
      provenance = Array(value.prefix(count))
    default:
      return nil
    }
    mode = info.st_mode
    group = info.st_gid
    device = info.st_dev
    size = info.st_size
  }
}

private func equalBytes(_ lhs: Int32, _ rhs: Int32, _ size: off_t) -> Bool {
  let chunk = 1024 * 1024
  var a = [UInt8](repeating: 0, count: chunk)
  var b = a
  var offset: off_t = 0
  while offset < size {
    let count = min(chunk, Int(size - offset))
    guard pread(lhs, &a, count, offset) == count, pread(rhs, &b, count, offset) == count,
      memcmp(a, b, count) == 0
    else { return false }
    offset += off_t(count)
  }
  return true
}

private func unchanged(_ parent: Int32, _ name: String, _ original: stat) -> Bool {
  var current = stat()
  return fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0
    && current.st_dev == original.st_dev && current.st_ino == original.st_ino
    && current.st_size == original.st_size
    && current.st_ctimespec.tv_sec == original.st_ctimespec.tv_sec
    && current.st_ctimespec.tv_nsec == original.st_ctimespec.tv_nsec
    && current.st_mtimespec.tv_sec == original.st_mtimespec.tv_sec
    && current.st_mtimespec.tv_nsec == original.st_mtimespec.tv_nsec
}

private func share(_ name: String, from source: Int32, to target: Int32, apply: Bool) throws
  -> off_t
{
  let flags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK
  let src = openat(source, name, flags)
  guard src >= 0 else { return 0 }
  defer { close(src) }
  let dst = openat(target, name, flags)
  guard dst >= 0 else { return 0 }
  defer { close(dst) }
  var a = stat()
  var b = stat()
  guard fstat(src, &a) == 0, fstat(dst, &b) == 0, a.st_ino != b.st_ino,
    let metadata = Metadata(src, a), metadata == Metadata(dst, b),
    try cloneID(src) != cloneID(dst)
  else { return 0 }

  if !apply {
    return equalBytes(src, dst, b.st_size) ? b.st_size : 0
  }

  // Compare the staged clone itself so the bytes we checked are the bytes
  // installed. Never fall back to a hard link or an ordinary copy.
  let temp = ".flutter-clone-" + UUID().uuidString
  guard fclonefileat(src, target, temp, 0) == 0 else { throw systemError() }
  var installed = false
  defer {
    if !installed { unlinkat(target, temp, 0) }
  }
  let clone = openat(target, temp, flags)
  guard clone >= 0 else { throw systemError() }
  defer { close(clone) }
  var staged = stat()
  guard fstat(clone, &staged) == 0 else { throw systemError() }
  guard metadata == Metadata(clone, staged) else { throw POSIXError(.EINVAL) }
  guard equalBytes(clone, dst, b.st_size) else { return 0 }
  guard futimens(clone, [b.st_atimespec, b.st_mtimespec]) == 0,
    fstat(clone, &staged) == 0
  else { throw systemError() }
  guard unchanged(target, temp, staged),
    unchanged(source, name, a), unchanged(target, name, b)
  else { throw POSIXError(.EBUSY) }
  guard renameat(target, temp, target, name) == 0 else { throw systemError() }
  installed = true
  return b.st_size
}

private var roots = CommandLine.arguments.dropFirst()
private let apply = roots.first == "--apply"
if apply { roots = roots.dropFirst() }
guard roots.count >= 2, !roots.contains(where: { $0.hasPrefix("-") }) else {
  fputs("Usage: share_android_debug_libs.swift [--apply] SOURCE TARGET...\n", stderr)
  exit(64)
}
private let source = openDirectory(roots.removeFirst())
guard source >= 0 else {
  fputs("Missing or unsafe source Android arm64 debug directory.\n", stderr)
  exit(1)
}
defer { close(source) }
private var failed = false
for root in roots {
  let target = openDirectory(root)
  guard target >= 0 else {
    fputs("Missing or unsafe Android arm64 debug directory in \(root).\n", stderr)
    failed = true
    continue
  }
  defer { close(target) }
  for name in libraries {
    do {
      let bytes = try share(name, from: source, to: target, apply: apply)
      if bytes > 0 {
        print(
          "\(apply ? "Cloned" : "Would clone") \(root)/\(directory)/\(name) (\(bytes) logical bytes)"
        )
      }
    } catch {
      fputs("Could not safely clone \(name) in \(root) (\(error)).\n", stderr)
      failed = true
    }
  }
}
if failed { exit(1) }
