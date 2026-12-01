// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/memory.dart';
import 'package:flutter_tools/src/application_package.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/asset.dart';
import 'package:flutter_tools/src/base/common.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:flutter_tools/src/base/time.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/build_targets.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/drive/drive_service.dart';
import 'package:flutter_tools/src/drive/web_driver_service.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/hook_runner.dart';
import 'package:flutter_tools/src/isolated/build_targets.dart';
import 'package:flutter_tools/src/macos/xcode.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/version.dart';
import 'package:flutter_tools/src/web/web_runner.dart';
import 'package:flutter_tools/src/windows/visual_studio.dart';
import 'package:package_config/package_config_types.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../src/common.dart';
import '../src/fake_process_manager.dart';
import '../src/fakes.dart';
import '../src/test_build_system.dart';

void main() {
  test(
    'WebDriverService catches SocketExceptions cleanly and includes link to documentation',
    () async {
      final FileSystem fs = MemoryFileSystem.test();
      final Logger logger = BufferLogger.test();
      final Platform platform = FakePlatform();
      final config = Config.test();
      final OperatingSystemUtils os = FakeOperatingSystemUtils();
      final ProcessManager processManager = FakeProcessManager.any();
      final processUtils = ProcessUtils(processManager: processManager, logger: logger);
      final service = WebDriverService(
        context: _TestWebDriverServiceContext(
          analytics: const NoOpAnalytics(),
          applicationPackageFactory: _FakeApplicationPackageFactory(),
          artifacts: Artifacts.test(),
          assetBundleFactory: AssetBundleFactory.defaultInstance(
            fileSystem: fs,
            flutterRoot: '',
            logger: logger,
            platform: platform,
          ),
          buildSystem: TestBuildSystem.all(BuildResult(success: true)),
          buildTargets: const BuildTargetsImpl(),
          cache: Cache.test(processManager: processManager),
          config: config,
          featureFlags: TestFeatureFlags(isWebEnabled: true),
          flutterHookRunner: null,
          fs: fs,
          projectFactory: FlutterProjectFactory(config: config, fileSystem: fs, logger: logger),
          flutterVersion: FakeFlutterVersion(),
          logger: logger,
          os: os,
          outputPreferences: OutputPreferences.test(),
          platform: platform,
          processManager: processManager,
          processUtils: processUtils,
          shutdownHooks: ShutdownHooks(),
          systemClock: const SystemClock(),
          terminal: AnsiTerminal(stdio: FakeStdio(), platform: platform),
          visualStudio: VisualStudio(
            context: _TestVisualStudioContext(
              fs: fs,
              logger: logger,
              os: os,
              platform: platform,
              processUtils: processUtils,
            ),
          ),
          webRunnerFactory: null,
          xcode: FakeXcode(),
        ),
        dartSdkPath: 'dart',
      );
      const link = 'https://flutter.dev/to/integration-test-on-web';
      try {
        await service.startTest(
          'foo.test',
          DriveTestSpecification(
            packageConfig: PackageConfig(<Package>[Package('test', Uri.base)]),
            driverPort: 1,
            headless: true,
            browserName: 'chrome',
          ),
        );
        fail('WebDriverService did not throw as expected.');
      } on ToolExit catch (error) {
        expect(error.message, isNot(contains('SocketException')));
        expect(error.message, contains(link));
      }
    },
  );
}

class _FakeApplicationPackageFactory extends Fake implements ApplicationPackageFactory {}

/// Concrete test implementation of [WebDriverServiceContext].
class _TestWebDriverServiceContext({
  @override required final Analytics analytics,
  @override required final ApplicationPackageFactory applicationPackageFactory,
  @override required final Artifacts artifacts,
  @override required final AssetBundleFactory assetBundleFactory,
  @override required final BuildSystem buildSystem,
  @override required final BuildTargets buildTargets,
  @override required final Cache cache,
  @override required final Config config,
  @override required final FeatureFlags featureFlags,
  @override required final FlutterHookRunner? flutterHookRunner,
  @override required final FileSystem fs,
  @override required final FlutterProjectFactory projectFactory,
  @override required final FlutterVersion flutterVersion,
  @override required final Logger logger,
  @override required final OperatingSystemUtils os,
  @override required final OutputPreferences outputPreferences,
  @override required final Platform platform,
  @override required final ProcessManager processManager,
  @override required final ProcessUtils processUtils,
  @override required final ShutdownHooks shutdownHooks,
  @override required final SystemClock systemClock,
  @override required final AnsiTerminal terminal,
  @override required final VisualStudio visualStudio,
  @override required final WebRunnerFactory? webRunnerFactory,
  @override required final Xcode xcode,
}) implements WebDriverServiceContext;

/// Concrete test implementation of [VisualStudioContext].
class _TestVisualStudioContext({
  @override required final FileSystem fs,
  @override required final Logger logger,
  @override required final OperatingSystemUtils os,
  @override required final Platform platform,
  @override required final ProcessUtils processUtils,
}) implements VisualStudioContext;
