// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools/src/application_package.dart';
import 'package:flutter_tools/src/asset.dart';
import 'package:flutter_tools/src/base/common.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/build_targets.dart';
import 'package:flutter_tools/src/drive/drive_service.dart';
import 'package:flutter_tools/src/drive/web_driver_service.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/flutter_application_package.dart';
import 'package:flutter_tools/src/isolated/build_targets.dart';
import 'package:flutter_tools/src/macos/xcode.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:package_config/package_config_types.dart';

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

class _TestWebDriverServiceContext extends FakeToolDependencies implements WebDriverServiceContext {
  _TestWebDriverServiceContext()
    : super(templatePathProvider: const TemplatePathProvider(flutterRoot: ''));

  @override
  late final ApplicationPackageFactory applicationPackageFactory = FlutterApplicationPackageFactory(
    context: this,
  );

  late final AssetBundleFactory _assetBundleFactory = AssetBundleFactory.defaultInstance(
    fileSystem: fs,
    flutterRoot: '',
    logger: logger,
    platform: platform,
  );

  @override
  AssetBundleFactory get assetBundleFactory => _assetBundleFactory;

  @override
  final BuildSystem buildSystem = TestBuildSystem.all(BuildResult(success: true));

  @override
  BuildTargets get buildTargets => const BuildTargetsImpl();

  @override
  final FeatureFlags featureFlags = TestFeatureFlags(isWebEnabled: true);

  @override
  Xcode get xcode => FakeXcode();
}
