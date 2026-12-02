// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import '../base/file_system.dart';
import '../base/logger.dart';
import '../project.dart';

/// The name of the test configuration file that will be discovered by the
/// test harness if it exists in the project directory hierarchy.
const _kTestConfigFileName = 'flutter_test_config.dart';

/// The name of the file that signals the root of the project and that will
/// cause the test harness to stop scanning for configuration files.
const _kProjectRootSentinel = 'pubspec.yaml';

/// Find the `flutter_test_config.dart` file for a specific test file.
File? findTestConfigFile(File testFile, Logger logger) {
  File? testConfigFile;
  Directory directory = testFile.parent;
  while (directory.path != directory.parent.path) {
    final File configFile = directory.childFile(_kTestConfigFileName);
    if (configFile.existsSync()) {
      logger.printTrace('Discovered $_kTestConfigFileName in ${directory.path}');
      testConfigFile = configFile;
      break;
    }
    if (directory.childFile(_kProjectRootSentinel).existsSync()) {
      logger.printTrace(
        'Stopping scan for $_kTestConfigFileName; '
        'found project root at ${directory.path}',
      );
      break;
    }
    directory = directory.parent;
  }
  return testConfigFile;
}

/// Returns the most specific workspace project in [rootProject] (including
/// [rootProject] itself and nested workspace members) whose directory contains
/// [testPath], or [rootProject] if no workspace project matches.
FlutterProject resolveTestProject(FlutterProject rootProject, String testPath) {
  final FileSystem fs = rootProject.directory.fileSystem;
  final String normalizedTestPath = fs.path.canonicalize(testPath);

  FlutterProject? findDeepest(FlutterProject project) {
    final String dirPath = fs.path.canonicalize(project.directory.path);
    if (!fs.path.equals(dirPath, normalizedTestPath) &&
        !fs.path.isWithin(dirPath, normalizedTestPath)) {
      return null;
    }
    var best = project;
    var bestPath = dirPath;
    for (final FlutterProject member in project.workspaceProjects) {
      if (findDeepest(member) case final FlutterProject candidate) {
        final String candidatePath = fs.path.canonicalize(candidate.directory.path);
        if (fs.path.isWithin(bestPath, candidatePath)) {
          best = candidate;
          bestPath = candidatePath;
        }
      }
    }
    return best;
  }

  final FlutterProject? match = findDeepest(rootProject);
  if (match != null) {
    return match;
  }
  final FlutterProject? workspaceRoot = rootProject.workspaceRoot;
  return workspaceRoot == null ? rootProject : findDeepest(workspaceRoot) ?? rootProject;
}
