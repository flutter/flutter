// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import '../base/common.dart';
import '../base/file_system.dart';

/// The directory under `web/` that holds flavor-specific web resources.
///
/// This directory is reserved. It is never copied to the build output and it is
/// never served by the development server.
const String kWebFlavorsDirectoryName = 'flavors';

/// A web resource together with the path it is served at.
class WebResource {
  const WebResource({required this.relativePath, required this.file});

  /// Path of the resource relative to the `web/` directory, always using `/` as
  /// the separator.
  final String relativePath;

  /// The file that provides this resource, either in `web/` or in a flavor
  /// directory.
  final File file;
}

String _getRelativeResourcePath(FileSystem fileSystem, File file, Directory directory) {
  return fileSystem.path
      .relative(file.path, from: directory.path)
      .replaceAll(fileSystem.path.separator, '/');
}

/// Resolves the resource directory for [flavor], or returns null when unset.
Directory? _resolveWebFlavorDirectory({required Directory webDirectory, String? flavor}) {
  if (flavor == null) {
    return null;
  }
  final FileSystem fileSystem = webDirectory.fileSystem;
  final Directory flavorsDirectory = webDirectory.childDirectory(kWebFlavorsDirectoryName);
  final Directory directory = flavorsDirectory.childDirectory(flavor);
  final bool hasInvalidName = flavor.isEmpty || flavor == '.' || flavor == '..';
  final bool hasPathCharacters =
      flavor.contains('/') || flavor.contains(r'\') || flavor.contains(':');
  final bool hasControlCharacters = flavor.codeUnits.any((int code) => code < 32 || code == 127);

  if (hasInvalidName ||
      hasPathCharacters ||
      hasControlCharacters ||
      !fileSystem.path.isWithin(flavorsDirectory.path, directory.path)) {
    throwToolExit(
      'Invalid web flavor "$flavor". Use a single directory name without path separators, colons, or control characters.',
    );
  }
  return directory;
}

/// Returns the directories searched for web resources, in precedence order.
///
/// A file in the flavor directory shadows the file with the same relative path
/// in [webDirectory].
List<Directory> getWebResourceSearchRoots({required Directory webDirectory, String? flavor}) {
  final Directory? flavorDirectory = _resolveWebFlavorDirectory(
    webDirectory: webDirectory,
    flavor: flavor,
  );
  return <Directory>[?flavorDirectory, webDirectory];
}

/// Resolves the web resources for the web app with the given [flavor].
///
/// A file in `web/flavors/<flavor>/` replaces the file in [webDirectory] at the
/// same relative path. Directories are merged rather than replaced, and files
/// that only exist in the flavor directory are added. The `web/flavors/`
/// directory itself is never part of the result.
///
/// If [flavor] is null or names a directory that does not exist, the
/// result is the shared resources under [webDirectory].
List<WebResource> resolveWebResources({required Directory webDirectory, String? flavor}) {
  if (!webDirectory.existsSync()) {
    return const <WebResource>[];
  }
  final FileSystem fileSystem = webDirectory.fileSystem;

  final resources = <String, WebResource>{};
  final sharedResourcePaths = <String, String>{};

  void addFile(File file, Directory relativeTo) {
    String relativePath = _getRelativeResourcePath(fileSystem, file, relativeTo);
    final bool isShared = fileSystem.path.equals(relativeTo.path, webDirectory.path);
    if (!isShared && !resources.containsKey(relativePath)) {
      final String? sharedPath = sharedResourcePaths[relativePath.toLowerCase()];
      final File sharedFile = webDirectory.childFile(
        fileSystem.path.joinAll(relativePath.split('/')),
      );
      // Preserve the shared spelling when the filesystem resolves both names
      // to the same path. On a case-sensitive filesystem they stay distinct.
      if (sharedPath != null && sharedFile.existsSync()) {
        relativePath = sharedPath;
      }
    }
    resources[relativePath] = WebResource(relativePath: relativePath, file: file);
    if (isShared) {
      sharedResourcePaths[relativePath.toLowerCase()] = relativePath;
    }
  }

  void addDirectory(Directory directory, Directory relativeTo) {
    for (final File file in directory.listSync(recursive: true).whereType<File>()) {
      addFile(file, relativeTo);
    }
  }

  final Directory flavorsDirectory = webDirectory.childDirectory(kWebFlavorsDirectoryName);
  final bool hasFlavorsDirectory = flavorsDirectory.existsSync();
  for (final FileSystemEntity entity in webDirectory.listSync()) {
    if (entity is File) {
      addFile(entity, webDirectory);
    } else if (entity is Directory &&
        (!hasFlavorsDirectory || !fileSystem.identicalSync(entity.path, flavorsDirectory.path))) {
      // Compare directory identity so differently cased names cannot expose
      // the reserved sources on a case-insensitive filesystem.
      addDirectory(entity, webDirectory);
    }
  }

  // Add overrides last so the selected flavor wins over shared resources.
  final Directory? flavorDirectory = _resolveWebFlavorDirectory(
    webDirectory: webDirectory,
    flavor: flavor,
  );
  if (flavorDirectory != null && flavorDirectory.existsSync()) {
    addDirectory(flavorDirectory, flavorDirectory);
  }

  final List<WebResource> result = resources.values.toList()
    ..sort((WebResource a, WebResource b) => a.relativePath.compareTo(b.relativePath));
  return result;
}

/// Resolves a single web resource with the relative path [relativePath].
///
/// Returns the flavor-specific file when it exists, otherwise the shared file.
/// Returns null when neither exists.
///
/// [relativePath] is trusted. It is joined to the search roots as given and is
/// not sanitized or restricted to them.
File? resolveWebResourceFile({
  required Directory webDirectory,
  required String relativePath,
  String? flavor,
}) {
  final FileSystem fileSystem = webDirectory.fileSystem;
  final List<String> segments = relativePath.split('/');
  for (final Directory root in getWebResourceSearchRoots(
    webDirectory: webDirectory,
    flavor: flavor,
  )) {
    final File candidate = fileSystem.file(
      fileSystem.path.joinAll(<String>[root.path, ...segments]),
    );
    if (candidate.existsSync()) {
      return candidate;
    }
  }
  return null;
}
