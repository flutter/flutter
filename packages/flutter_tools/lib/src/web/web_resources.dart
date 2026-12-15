// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import '../base/common.dart';
import '../base/file_system.dart';

/// The directory under `web/` that holds flavor-specific web resources.
///
/// This directory is reserved. It is never copied to the build output and it is
/// never served by the development server.
const String _kWebFlavorsDirectoryName = 'flavors';

/// Whether [directory] is the reserved flavors directory on this filesystem.
bool isWebFlavorsDirectory(Directory webDirectory, Directory directory) {
  final Directory flavors = webDirectory.childDirectory(_kWebFlavorsDirectoryName);
  return flavors.existsSync() &&
      directory.existsSync() &&
      webDirectory.fileSystem.identicalSync(directory.path, flavors.path);
}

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

String _getRelativeResourcePath(
  FileSystem fileSystem,
  FileSystemEntity entity,
  Directory directory,
) {
  return fileSystem.path
      .relative(entity.path, from: directory.path)
      .replaceAll(fileSystem.path.separator, '/');
}

/// Resolves the resource directory for [flavor], or returns null when unset.
Directory? _resolveWebFlavorDirectory({required Directory webDirectory, String? flavor}) {
  if (flavor == null) {
    return null;
  }
  final bool hasInvalidName = flavor.isEmpty || flavor == '.' || flavor == '..';
  final bool hasPathCharacters =
      flavor.contains('/') || flavor.contains(r'\') || flavor.contains(':');
  final bool hasControlCharacters = flavor.codeUnits.any((int code) => code < 32 || code == 127);

  if (hasInvalidName || hasPathCharacters || hasControlCharacters) {
    throwToolExit(
      'Invalid web flavor "$flavor". Use a single directory name without path separators, colons, or control characters.',
    );
  }
  return webDirectory.childDirectory(_kWebFlavorsDirectoryName).childDirectory(flavor);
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
  final sharedPaths = <String, String>{};

  void addSharedResource(FileSystemEntity entity) {
    final String path = _getRelativeResourcePath(fileSystem, entity, webDirectory);
    sharedPaths[path.toLowerCase()] = path;
    if (entity is File) {
      resources[path] = WebResource(relativePath: path, file: entity);
    }
  }

  for (final FileSystemEntity entity in webDirectory.listSync()) {
    if (entity is Directory) {
      if (isWebFlavorsDirectory(webDirectory, entity)) {
        continue;
      }
      entity.listSync(recursive: true).forEach(addSharedResource);
    }
    addSharedResource(entity);
  }

  // Add overrides last so the selected flavor wins over shared resources.
  final Directory? flavorDirectory = _resolveWebFlavorDirectory(
    webDirectory: webDirectory,
    flavor: flavor,
  );
  if (flavorDirectory != null && flavorDirectory.existsSync()) {
    for (final FileSystemEntity entity in flavorDirectory.listSync(recursive: true)) {
      String path = _getRelativeResourcePath(fileSystem, entity, flavorDirectory);
      final String? sharedPath = sharedPaths[path.toLowerCase()];
      if (sharedPath != null) {
        final String candidate = fileSystem.path.joinAll(<String>[
          webDirectory.path,
          ...path.split('/'),
        ]);
        final FileSystemEntityType type = fileSystem.typeSync(candidate);
        if ((entity is File && type == FileSystemEntityType.directory) ||
            (entity is Directory && type == FileSystemEntityType.file)) {
          throwToolExit(
            'Conflicting web resources: "$candidate" and "${entity.path}". '
            'One is a file and the other is a directory.',
          );
        }
        // Preserve the shared spelling only if the filesystem matches both names.
        if (type == FileSystemEntityType.file && !resources.containsKey(path)) {
          path = sharedPath;
        }
      }
      if (entity is File) {
        resources[path] = WebResource(relativePath: path, file: entity);
      }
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
