// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// macOS experiment for idle, trusted Flutter checkouts on the same APFS volume.
// Pass physical Flutter project paths for Android (default), --ios or --macos.
// For --swiftpm pass absolute SourcePackages directories, including their name.
// Stop builds and package resolution before applying. See usage below.
// Replacement preserves mtime but changes the inode and creation time.
// Rebuilding or resolving packages can undo sharing.

import Darwin
import Foundation

private let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY

private enum Scope: String {
  case android = "--android"
  case ios = "--ios"
  case macos = "--macos"
  case swiftpm = "--swiftpm"
}

private struct Candidate {
  let directory: String
  let name: String
}

private func readManifest(_ root: Int32, _ path: String) throws -> Data {
  let fd = openat(root, path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK)
  guard fd >= 0 else { throw systemError() }
  let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
  var info = stat()
  guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
    info.st_size > 0, info.st_size <= 16 * 1024 * 1024,
    let data = try file.read(upToCount: Int(info.st_size)), data.count == info.st_size
  else { throw POSIXError(.EINVAL) }
  return data
}

private func component(_ name: String) -> Bool {
  !name.isEmpty && !name.hasPrefix(".") && !name.contains("/") && !name.contains("\0")
}

// Read SwiftPM's index without writing to it. Only use paths under this
// workspace's artifacts/<identity>/<target>/ directory, never checkouts.
private func swiftPackages(_ root: Int32, _ path: String) throws -> [String: Candidate] {
  let state = try JSONSerialization.jsonObject(with: readManifest(root, "workspace-state.json"))
  guard let json = state as? [String: Any], let object = json["object"] as? [String: Any],
    let artifacts = object["artifacts"] as? [[String: Any]]
  else { throw POSIXError(.EINVAL) }
  var result = [String: Candidate]()
  for artifact in artifacts {
    guard let source = artifact["source"] as? [String: Any], source["type"] as? String == "remote",
      let checksum = source["checksum"] as? String,
      checksum.utf8.count == 64, checksum.allSatisfy({ $0.isASCII && $0.isHexDigit }),
      let package = artifact["packageRef"] as? [String: Any],
      let identity = package["identity"] as? String, component(identity),
      let target = artifact["targetName"] as? String, component(target),
      let location = artifact["path"] as? String
    else { continue }
    let base = "artifacts/\(identity)/\(target)"
    let prefix = "\(path)/\(base)/"
    guard location.hasPrefix(prefix) else { continue }
    let bundle = String(location.dropFirst(prefix.count))
    guard component(bundle), bundle.hasSuffix(".xcframework") else { continue }
    let directory = "\(base)/\(bundle)"
    let data = try readManifest(root, "\(directory)/Info.plist")
    let info = try PropertyListSerialization.propertyList(from: data, format: nil)
    guard let plist = info as? [String: Any],
      let libraries = plist["AvailableLibraries"] as? [[String: Any]]
    else { throw POSIXError(.EINVAL) }
    for library in libraries {
      guard let slice = library["LibraryIdentifier"] as? String, component(slice),
        let framework = library["LibraryPath"] as? String, component(framework),
        framework.hasSuffix(".framework"), let binary = library["BinaryPath"] as? String
      else { continue }
      let name = String(framework.dropLast(".framework".count))
      guard component(name),
        binary == "\(framework)/\(name)" || binary == "\(framework)/Versions/A/\(name)"
      else { continue }
      let parent = String(binary.dropLast(name.count + 1))
      // The package identity can differ for two local root packages.
      result["\(checksum)/\(target)/\(bundle)/\(slice)/\(binary)"] = Candidate(
        directory: "\(directory)/\(slice)/\(parent)", name: name)
    }
  }
  return result
}

private func candidates(_ scope: Scope, root: Int32, path: String) throws -> [String: Candidate] {
  let base: String
  let files: [String]
  switch scope {
  case .android:
    base = "build/app/intermediates/merged_native_libs/debug/mergeDebugNativeLibs/out/lib/arm64-v8a"
    files = ["libflutter.so", "libVkLayer_khronos_validation.so"]
  case .ios:
    base = "build/ios/Debug-iphoneos"
    files = ["Flutter.framework/Flutter", "App.framework/flutter_assets/isolate_snapshot_data"]
  case .macos:
    base = "build/macos/Build/Products/Debug"
    files = [
      "FlutterMacOS.framework/Versions/A/FlutterMacOS",
      "App.framework/Versions/A/Resources/flutter_assets/isolate_snapshot_data",
    ]
  case .swiftpm:
    guard path.hasPrefix("/"), path.hasSuffix("/SourcePackages") else { throw POSIXError(.EINVAL) }
    return try swiftPackages(root, path)
  }
  var manifest = stat()
  guard fstatat(root, "pubspec.yaml", &manifest, AT_SYMLINK_NOFOLLOW) == 0,
    manifest.st_mode & S_IFMT == S_IFREG
  else { throw POSIXError(.EINVAL) }
  let fd = openat(root, base, directoryFlags)
  guard fd >= 0 else { throw systemError() }
  close(fd)
  var result = [String: Candidate]()
  for file in files {
    let name = (file as NSString).lastPathComponent
    let parent = ("\(base)/\(file)" as NSString).deletingLastPathComponent
    result[file] = Candidate(directory: parent, name: name)
  }
  return result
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

private func run(_ scope: Scope, paths: [String], apply: Bool) throws {
  let source = open(paths[0], directoryFlags)
  guard source >= 0 else { throw systemError() }
  defer { close(source) }
  let inputs = try candidates(scope, root: source, path: paths[0])
  for path in paths.dropFirst() {
    let target = open(path, directoryFlags)
    guard target >= 0 else { throw systemError() }
    defer { close(target) }
    let outputs = try candidates(scope, root: target, path: path)
    for key in inputs.keys.sorted() {
      guard let input = inputs[key], let output = outputs[key], input.name == output.name else {
        continue
      }
      let from = openat(source, input.directory, directoryFlags)
      guard from >= 0 else { throw systemError() }
      defer { close(from) }
      let to = openat(target, output.directory, directoryFlags)
      guard to >= 0 else { throw systemError() }
      defer { close(to) }
      let bytes = try share(input.name, from: from, to: to, apply: apply)
      if bytes > 0 {
        let file = "\(path)/\(output.directory)/\(output.name)"
        print("\(apply ? "Cloned" : "Would clone") \(file) (\(bytes) logical bytes)")
      }
    }
  }
}

private func usage() -> Never {
  fputs(
    """
    Usage: xcrun swift packages/flutter_tools/bin/share_build_artifacts.swift [--apply] [--android|--ios|--macos|--swiftpm] SOURCE TARGET...
    Use idle physical project directories or, for SwiftPM, absolute SourcePackages directories.
    Preview only unless --apply is given.

    """, stderr)
  exit(64)
}

private var args = CommandLine.arguments.dropFirst()
private var selected: Scope?
private var apply = false
while let flag = args.first, flag.hasPrefix("-") {
  if flag == "--apply" && !apply {
    apply = true
  } else if let scope = Scope(rawValue: flag), selected == nil {
    selected = scope
  } else {
    usage()
  }
  args = args.dropFirst()
}
guard args.count >= 2, !args.contains(where: { $0.hasPrefix("-") || $0.isEmpty }) else { usage() }
do {
  try run(
    selected ?? .android, paths: args.map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 },
    apply: apply)
} catch {
  fputs("Could not share build artifacts (\(error)).\n", stderr)
  exit(1)
}
