// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/memory.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/project_validator.dart';
import 'package:flutter_tools/src/project_validator_result.dart';

import '../src/common.dart';
import '../src/fake_process_manager.dart';
import '../src/fakes.dart';

void main() {
  test('GeneralInfoProjectValidator skips Android checks for a web-only app', () async {
    final fileSystem = MemoryFileSystem.test();
    final Directory directory = fileSystem.currentDirectory;
    directory.childFile('pubspec.yaml').writeAsStringSync('name: web_app');
    directory.childDirectory('web').childFile('index.html').createSync(recursive: true);
    final logger = BufferLogger.test();
    final FlutterProject project = FlutterProject.fromDirectory(directory, logger: logger);
    final processManager = FakeProcessManager.empty();
    final validator = GeneralInfoProjectValidator(
      androidContext: FakeAndroidContext(),
      logger: logger,
      processManager: processManager,
    );

    final List<ProjectValidatorResult> results = await validator.start(project);

    expect(results.singleWhere((result) => result.name == 'Supported Platforms').value, 'web');
    expect(
      results.map((result) => result.name),
      isNot(contains('Java/Gradle/KGP/Android Gradle Plugin')),
    );
    expect(processManager, hasNoRemainingExpectations);
  });
}
