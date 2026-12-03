// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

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

/// Whether [flavor] can be used as a directory name under `web/flavors/`.
///
/// The flavor comes from the command line and is used as a path segment, so
/// values that could escape `web/` are rejected.
bool isValidWebFlavorName(String flavor) {
  if (flavor.isEmpty || flavor == '.' || flavor == '..') {
    return false;
  }
  return !flavor.contains('/') && !flavor.contains(r'\');
}

/// Whether [relativePath] is inside the reserved `web/flavors/` directory.
bool isWebFlavorsPath(String relativePath) {
  final String cleanPath = relativePath.startsWith('/') ? relativePath.substring(1) : relativePath;
  final String firstSegment = cleanPath.split('/').first;
  return firstSegment == kWebFlavorsDirectoryName;
}

String _relativePath(FileSystem fileSystem, File file, Directory directory) {
  return fileSystem.path
      .relative(file.path, from: directory.path)
      .replaceAll(fileSystem.path.separator, '/');
}

/// The directory that holds the resources for [flavor], or null when [flavor]
/// is null or is not a usable directory name.
Directory? webFlavorDirectory({required Directory webDirectory, String? flavor}) {
  if (flavor == null || !isValidWebFlavorName(flavor)) {
    return null;
  }
  return webDirectory.childDirectory(kWebFlavorsDirectoryName).childDirectory(flavor);
}

/// The directories searched for web resources, in precedence order.
///
/// A file in the flavor directory shadows the file with the same relative path
/// in [webDirectory].
List<Directory> webResourceSearchRoots({required Directory webDirectory, String? flavor}) {
  final Directory? flavorDirectory = webFlavorDirectory(webDirectory: webDirectory, flavor: flavor);
  return <Directory>[?flavorDirectory, webDirectory];
}

/// Resolves the web resources for the web app with the given [flavor].
///
/// A file in `web/flavors/<flavor>/` replaces the file in [webDirectory] at the
/// same relative path. Directories are merged rather than replaced, and files
/// that only exist in the flavor directory are added. The `web/flavors/`
/// directory itself is never part of the result.
///
/// If [flavor] is null, invalid, or names a directory that does not exist, the
/// result is the shared resources under [webDirectory].
List<WebResource> resolveWebResources({required Directory webDirectory, String? flavor}) {
  if (!webDirectory.existsSync()) {
    return const <WebResource>[];
  }
  final FileSystem fileSystem = webDirectory.fileSystem;

  // Keyed by relative path so that a flavor file shadows the shared file.
  final resources = <String, WebResource>{};

  void addFile(File file, Directory relativeTo) {
    final String relativePath = _relativePath(fileSystem, file, relativeTo);
    resources.putIfAbsent(relativePath, () => WebResource(relativePath: relativePath, file: file));
  }

  void addDirectory(Directory directory, Directory relativeTo) {
    for (final File file in directory.listSync(recursive: true).whereType<File>()) {
      addFile(file, relativeTo);
    }
  }

  // The flavor directory goes first so that its files win.
  final Directory? flavorDirectory = webFlavorDirectory(webDirectory: webDirectory, flavor: flavor);
  if (flavorDirectory != null && flavorDirectory.existsSync()) {
    addDirectory(flavorDirectory, flavorDirectory);
  }

  // The reserved directory is skipped instead of visited and filtered.
  for (final FileSystemEntity entity in webDirectory.listSync()) {
    if (entity is File) {
      addFile(entity, webDirectory);
    } else if (entity is Directory &&
        fileSystem.path.basename(entity.path) != kWebFlavorsDirectoryName) {
      addDirectory(entity, webDirectory);
    }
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
  for (final Directory root in webResourceSearchRoots(webDirectory: webDirectory, flavor: flavor)) {
    final File candidate = fileSystem.file(
      fileSystem.path.joinAll(<String>[root.path, ...segments]),
    );
    if (candidate.existsSync()) {
      return candidate;
    }
  }
  return null;
}
