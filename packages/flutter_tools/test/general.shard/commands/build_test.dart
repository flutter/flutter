// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:args/command_runner.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/commands/build.dart';
import 'package:flutter_tools/src/commands/build_subcommand.dart';

import '../../src/android_common.dart';
import '../../src/common.dart';
import '../../src/fake_build_command.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';
import '../../src/test_build_system.dart';

void main() {
  test('Include only supported sub commands', () {
    final logger = BufferLogger.test();
    final fs = MemoryFileSystem.test();
    final BuildCommand command = createFakeBuildCommand(
      androidBuilder: FakeAndroidBuilder(),
      androidSdk: FakeAndroidSdk(),
      artifacts: FakeArtifacts(),
      buildSystem: TestBuildSystem.all(BuildResult(success: true)),
      cache: FakeCache(),
      config: FakeConfig(),
      featureFlags: TestFeatureFlags(),
      fileSystem: fs,
      fileSystemUtils: FakeFileSystemUtils(),
      flutterVersion: FakeFlutterVersion(),
      logger: logger,
      osUtils: FakeOperatingSystemUtils(),
      platform: FakePlatform(),
      plistParser: FakePlistParser(),
      processManager: FakeProcessManager.any(),
      processUtils: FakeProcessUtils(),
      templateRenderer: FakeTemplateRenderer(),
      terminal: FakeTerminal(),
      xcode: FakeXcode(),
    );
    for (final Command<void> x in command.subcommands.values) {
      expect((x as BuildSubCommand).supported, isTrue);
    }
  });
}
