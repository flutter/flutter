// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/memory.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/user_messages.dart';
import 'package:flutter_tools/src/base/version.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/ios/xcodeproj.dart';
import 'package:flutter_tools/src/macos/xcode.dart';
import 'package:unified_analytics/unified_analytics.dart';

import 'fake_process_manager.dart';

/// Concrete test implementation of [XcodeProjectInterpreterContext].
class TestXcodeProjectInterpreterContext({
  @override required final Analytics analytics,
  @override required final Config config,
  @override required final FileSystem fs,
  @override required final Logger logger,
  @override required final OperatingSystemUtils os,
  @override required final Platform platform,
  @override required final ProcessUtils processUtils,
}) implements XcodeProjectInterpreterContext;

/// Concrete test implementation of [XcodeContext].
class TestXcodeContext({
  @override required final Cache cache,
  @override required final FileSystem fs,
  @override required final Logger logger,
  @override required final Platform platform,
  @override required final ProcessUtils processUtils,
  @override required final UserMessages userMessages,
  @override required final XcodeProjectInterpreter xcodeProjectInterpreter,
}) implements XcodeContext;

/// Creates a test [XcodeProjectInterpreter] with sensible macOS defaults.
XcodeProjectInterpreter createTestXcodeProjectInterpreter({
  ProcessManager? processManager,
  Analytics? analytics,
  Config? config,
  FileSystem? fileSystem,
  Logger? logger,
  OperatingSystemUtils? os,
  Platform? platform,
  Version? version = const Version.withText(1000, 0, 0, '1000.0.0'),
  String? build = '13C100',
}) {
  final Logger resolvedLogger = logger ?? BufferLogger.test();
  final FileSystem resolvedFs = fileSystem ?? MemoryFileSystem.test();
  final Platform resolvedPlatform =
      platform ?? FakePlatform(operatingSystem: 'macos', environment: <String, String>{});
  final ProcessManager resolvedProcessManager = processManager ?? FakeProcessManager.empty();
  return XcodeProjectInterpreter.test(
    context: TestXcodeProjectInterpreterContext(
      analytics: analytics ?? const NoOpAnalytics(),
      config: config ?? Config.test(),
      fs: resolvedFs,
      logger: resolvedLogger,
      os:
          os ??
          OperatingSystemUtils(
            fileSystem: resolvedFs,
            logger: resolvedLogger,
            platform: resolvedPlatform,
            processManager: resolvedProcessManager,
          ),
      platform: resolvedPlatform,
      processUtils: ProcessUtils(processManager: resolvedProcessManager, logger: resolvedLogger),
    ),
    version: version,
    build: build,
  );
}

/// Creates a test [Xcode] with sensible macOS defaults.
Xcode createTestXcode({
  required ProcessManager processManager,
  Analytics? analytics,
  Cache? cache,
  Config? config,
  FileSystem? fileSystem,
  String? flutterRoot,
  Logger? logger,
  OperatingSystemUtils? os,
  Platform? platform,
  UserMessages? userMessages,
  XcodeProjectInterpreter? xcodeProjectInterpreter,
}) {
  final Logger resolvedLogger = logger ?? BufferLogger.test();
  final FileSystem resolvedFs = fileSystem ?? MemoryFileSystem.test();
  final Platform resolvedPlatform =
      platform ?? FakePlatform(operatingSystem: 'macos', environment: <String, String>{});
  final processUtils = ProcessUtils(processManager: processManager, logger: resolvedLogger);
  final Cache resolvedCache =
      cache ??
      Cache.test(
        fileSystem: resolvedFs,
        flutterRoot: flutterRoot,
        logger: resolvedLogger,
        platform: resolvedPlatform,
        processManager: processManager,
      );
  final XcodeProjectInterpreter resolvedInterpreter =
      xcodeProjectInterpreter ??
      XcodeProjectInterpreter.test(
        context: TestXcodeProjectInterpreterContext(
          analytics: analytics ?? const NoOpAnalytics(),
          config: config ?? Config.test(),
          fs: resolvedFs,
          logger: resolvedLogger,
          os:
              os ??
              OperatingSystemUtils(
                fileSystem: resolvedFs,
                logger: resolvedLogger,
                platform: resolvedPlatform,
                processManager: processManager,
              ),
          platform: resolvedPlatform,
          processUtils: processUtils,
        ),
      );
  return Xcode.test(
    context: TestXcodeContext(
      cache: resolvedCache,
      fs: resolvedFs,
      logger: resolvedLogger,
      platform: resolvedPlatform,
      processUtils: processUtils,
      userMessages: userMessages ?? UserMessages(),
      xcodeProjectInterpreter: resolvedInterpreter,
    ),
  );
}
