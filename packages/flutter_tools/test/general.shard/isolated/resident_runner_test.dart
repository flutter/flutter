// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/memory.dart';
import 'package:flutter_tools/src/asset.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/flutter_application_package.dart';
import 'package:flutter_tools/src/isolated/build_targets.dart';
import 'package:flutter_tools/src/resident_runner.dart';
import 'package:flutter_tools/src/run_hot.dart';
import 'package:flutter_tools/src/template.dart';

import '../../src/common.dart';
import '../../src/contexts.dart' show TestFlutterCommandContext;
import '../../src/fake_vm_services.dart';
import '../../src/fakes.dart';
import '../../src/test_build_system.dart';
import '../resident_runner_helpers.dart';

void main() {
  late FakeDevFS devFS;
  late MemoryFileSystem fileSystem;
  FakeVmServiceHost? fakeVmServiceHost;

  setUp(() {
    fileSystem = MemoryFileSystem.test();
    fileSystem.file(fileSystem.path.join('build', 'app.dill'))
      ..createSync(recursive: true)
      ..writeAsStringSync('ABC');
    devFS = FakeDevFS();
  });

  test('use the nativeAssetsYamlFile when provided', () async {
    final logger = BufferLogger.test();
    final commandContext = TestFlutterCommandContext(fs: fileSystem, logger: logger);
    final device = FakeDevice(targetPlatform: TargetPlatform.darwin, sdkNameAndVersion: 'Macos');
    final residentCompiler = FakeResidentCompiler();
    final flutterDevice = FakeFlutterDevice()
      ..testUri = testUri
      ..vmServiceHost = (() => fakeVmServiceHost)
      ..device = device
      ..fakeDevFS = devFS
      ..targetPlatform = TargetPlatform.darwin
      ..generator = residentCompiler;

    fakeVmServiceHost = FakeVmServiceHost(requests: <VmServiceExpectation>[listViews, listViews]);
    fileSystem.file(fileSystem.path.join('lib', 'main.dart')).createSync(recursive: true);
    final HotRunner residentRunner = HotRunner(
      <FlutterDevice>[flutterDevice],
      context: createWebRunnerContext(
        analytics: getInitializedFakeAnalyticsInstance(
          fs: MemoryFileSystem.test(),
          fakeFlutterVersion: FakeFlutterVersion(),
        ),
        applicationPackageFactory: FlutterApplicationPackageFactory(
          androidSdkBuilder: () => null,
          plistParserBuilder: FakePlistParser.new,
          templatePathProvider: const TemplatePathProvider(flutterRoot: ''),
          context: commandContext,
        ),
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fileSystem,
          flutterRoot: getFlutterRoot(),
          logger: logger,
          platform: FakePlatform(),
        ),
        buildSystem: TestBuildSystem.all(BuildResult(success: true)),
        buildTargets: const BuildTargetsImpl(),
        featureFlags: TestFeatureFlags(isNativeAssetsEnabled: true, isMacOSEnabled: true),
        commandContext: commandContext,
      ),
      stayResident: false,
      debuggingOptions: DebuggingOptions.enabled(
        const BuildInfo(
          BuildMode.debug,
          '',
          treeShakeIcons: false,
          trackWidgetCreation: true,
          packageConfigPath: '.dart_tool/package_config.json',
        ),
      ),
      target: 'main.dart',
      xcode: null,
      nativeAssetsYamlFile: 'foo.yaml',
    );

    final int result = await residentRunner.run();
    expect(result, 0);

    expect(residentCompiler.recompileCalled, true);
    expect(residentCompiler.receivedNativeAssetsYaml, fileSystem.path.toUri('foo.yaml'));
  });
}
