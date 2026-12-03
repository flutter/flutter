// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools/src/android/android_sdk.dart';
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
import 'package:flutter_tools/src/context/tool_context.dart';
import 'package:flutter_tools/src/drive/drive_service.dart';
import 'package:flutter_tools/src/drive/web_driver_service.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/flutter_application_package.dart';
import 'package:flutter_tools/src/hook_runner.dart';
import 'package:flutter_tools/src/ios/plist_parser.dart';
import 'package:flutter_tools/src/isolated/build_targets.dart';
import 'package:flutter_tools/src/macos/xcode.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:flutter_tools/src/version.dart';
import 'package:flutter_tools/src/web/web_runner.dart';
import 'package:flutter_tools/src/windows/visual_studio.dart';
import 'package:package_config/package_config_types.dart';
import 'package:process/process.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../src/common.dart';
import '../src/fakes.dart';
import '../src/test_build_system.dart';

void main() {
  test(
    'WebDriverService catches SocketExceptions cleanly and includes link to documentation',
    () async {
      final service = WebDriverService(
        context: _TestWebDriverServiceContext(),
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

class _TestWebDriverServiceContext
    implements FlutterApplicationPackageFactoryContext, WebDriverServiceContext {
  @override
  final ToolContext toolContext = FakeToolContext();

  @override
  Analytics get analytics => const NoOpAnalytics();

  @override
  AndroidSdk? get androidSdk => null;

  @override
  late final ApplicationPackageFactory applicationPackageFactory = FlutterApplicationPackageFactory(
    context: this,
  );

  @override
  final PlistParser plistParser = FakePlistParser();

  @override
  final TemplatePathProvider templatePathProvider = const TemplatePathProvider(flutterRoot: '');

  @override
  Artifacts get artifacts => toolContext.artifacts;

  @override
  late final AssetBundleFactory assetBundleFactory = AssetBundleFactory.defaultInstance(
    fileSystem: fs,
    flutterRoot: '',
    logger: logger,
    platform: platform,
  );

  @override
  final BuildSystem buildSystem = TestBuildSystem.all(BuildResult(success: true));

  @override
  BuildTargets get buildTargets => const BuildTargetsImpl();

  @override
  Cache get cache => toolContext.cache;

  @override
  Config get config => toolContext.config;

  @override
  final FeatureFlags featureFlags = TestFeatureFlags(isWebEnabled: true);

  @override
  FlutterHookRunner? get flutterHookRunner => null;

  @override
  FlutterVersion get flutterVersion => toolContext.flutterVersion;

  @override
  FileSystem get fs => toolContext.fs;

  @override
  Logger get logger => toolContext.logger;

  @override
  OperatingSystemUtils get os => toolContext.os;

  @override
  OutputPreferences get outputPreferences => toolContext.outputPreferences;

  @override
  Platform get platform => toolContext.platform;

  @override
  ProcessManager get processManager => toolContext.processManager;

  @override
  ProcessUtils get processUtils => toolContext.processUtils;

  @override
  FlutterProjectFactory get projectFactory => toolContext.projectFactory;

  @override
  ShutdownHooks get shutdownHooks => toolContext.shutdownHooks;

  @override
  SystemClock get systemClock => toolContext.systemClock;

  @override
  AnsiTerminal get terminal => toolContext.terminal;

  @override
  VisualStudio get visualStudio => VisualStudio(toolContext: toolContext);

  @override
  WebRunnerFactory? get webRunnerFactory => null;

  @override
  Xcode? get xcode => null;
}
