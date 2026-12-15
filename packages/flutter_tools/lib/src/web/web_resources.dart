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

  /// Where this resource is copied in the built web app.
  String outputPath(Directory outputDirectory) {
    return outputDirectory.fileSystem.path.joinAll(<String>[
      outputDirectory.path,
      ...relativePath.split('/'),
    ]);
  }
}

String _resourcePath(FileSystemEntity entity, {required Directory relativeTo}) {
  final FileSystem fs = relativeTo.fileSystem;
  return fs.path.relative(entity.path, from: relativeTo.path).replaceAll(fs.path.separator, '/');
}

/// Resolves the resource directory for [flavor], or returns null when unset.
Directory? _resolveWebFlavorDirectory({required Directory webDirectory, String? flavor}) {
  if (flavor == null) {
    return null;
  }
  final bool hasInvalidName = flavor.isEmpty || flavor == '.' || flavor == '..';
  final bool hasInvalidCharacters = flavor.contains(RegExp(r'[<>:"/\\|?*]'));
  final bool hasControlCharacters = flavor.codeUnits.any((int code) => code < 32 || code == 127);

  if (hasInvalidName || hasInvalidCharacters || hasControlCharacters) {
    throwToolExit(
      'Invalid web flavor "$flavor". Use a single directory name without control characters '
      r'or any of these characters: < > : " / \ | ? *',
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
  final resources = <String, WebResource>{};
  // Include directories so we can detect file/directory conflicts before copying.
  final sharedPathsByLowerCase = <String, String>{};
  for (final FileSystemEntity entity in _sharedEntries(webDirectory)) {
    final String path = _resourcePath(entity, relativeTo: webDirectory);
    sharedPathsByLowerCase[path.toLowerCase()] = path;
    if (entity is File) {
      resources[path] = WebResource(relativePath: path, file: entity);
    }
  }

  // Apply the selected flavor last so its files replace shared files.
  final Directory? flavorDirectory = _resolveWebFlavorDirectory(
    webDirectory: webDirectory,
    flavor: flavor,
  );
  final bool hasOverrides = flavorDirectory != null && flavorDirectory.existsSync();
  if (hasOverrides) {
    for (final FileSystemEntity entry in flavorDirectory.listSync(recursive: true)) {
      final String path = _resourcePath(entry, relativeTo: flavorDirectory);
      final String outputPath = _resolveOverridePath(
        entry,
        webDirectory: webDirectory,
        path: path,
        sharedPath: resources.containsKey(path) ? path : sharedPathsByLowerCase[path.toLowerCase()],
      );
      if (entry is File) {
        resources[outputPath] = WebResource(relativePath: outputPath, file: entry);
      }
    }
  }

  final List<WebResource> result = resources.values.toList()
    ..sort((WebResource a, WebResource b) => a.relativePath.compareTo(b.relativePath));
  return result;
}

/// Skip the reserved directory before recursing so we never scan other flavors.
Iterable<FileSystemEntity> _sharedEntries(Directory webDirectory) sync* {
  for (final FileSystemEntity entry in webDirectory.listSync()) {
    if (entry is Directory) {
      if (isWebFlavorsDirectory(webDirectory, entry)) {
        continue;
      }
      yield* entry.listSync(recursive: true);
    }
    yield entry;
  }
}

/// Keep the shared spelling when the filesystem treats both paths as the same file.
String _resolveOverridePath(
  FileSystemEntity entry, {
  required Directory webDirectory,
  required String path,
  required String? sharedPath,
}) {
  if (sharedPath == null) {
    return path;
  }

  // A case-insensitive lookup only suggests a match. Check the flavor's
  // spelling on disk so that distinct files on case-sensitive volumes survive.
  final FileSystem fs = webDirectory.fileSystem;
  final String candidate = fs.path.joinAll(<String>[webDirectory.path, ...path.split('/')]);
  final FileSystemEntityType type = fs.typeSync(candidate);
  final bool fileReplacesDirectory = entry is File && type == FileSystemEntityType.directory;
  final bool directoryReplacesFile = entry is Directory && type == FileSystemEntityType.file;
  if (fileReplacesDirectory || directoryReplacesFile) {
    throwToolExit(
      'Conflicting web resources: "$candidate" and "${entry.path}". '
      'One is a file and the other is a directory.',
    );
  }
  return type == FileSystemEntityType.file ? sharedPath : path;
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
  final List<Directory> searchRoots = getWebResourceSearchRoots(
    webDirectory: webDirectory,
    flavor: flavor,
  );
  for (final root in searchRoots) {
    final File candidate = fileSystem.file(
      fileSystem.path.joinAll(<String>[root.path, ...segments]),
    );
    if (candidate.existsSync()) {
      return candidate;
    }
  }
  return null;
}
