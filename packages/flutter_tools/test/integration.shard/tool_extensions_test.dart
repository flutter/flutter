// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:isolate';

import 'package:file/file.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/experimental/extension_discovery.dart';
import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:yaml/yaml.dart';

import '../src/common.dart';
import '../src/package_config.dart';
import 'test_utils.dart';

const _linuxPrototypePackageName = 'flutter_tools_extension_linux_prototype';

Future<(Uri, Uri, ExtensionPackageConfig)> _resolveLinuxPrototypeExtension() async {
  final Uri? libUri = await Isolate.resolvePackageUri(
    Uri.parse('package:$_linuxPrototypePackageName/$_linuxPrototypePackageName.dart'),
  );
  expect(libUri, isNotNull);
  final Uri entrypointUri = libUri!.resolve('../bin/$_linuxPrototypePackageName.dart');
  final Uri? packageConfigUri = await Isolate.packageConfig;
  expect(packageConfigUri, isNotNull);

  final Uri configUri = libUri.resolve('../extension/flutter_tools/config.yaml');
  final rawYaml = loadYaml(fileSystem.file(configUri).readAsStringSync()) as YamlMap;
  final expectedConfig = ExtensionPackageConfig.fromMap(
    rawYaml.cast<String, Object?>(),
    packageName: _linuxPrototypePackageName,
  );
  return (entrypointUri, packageConfigUri!, expectedConfig);
}

void main() {
  final bool isLinux = const LocalPlatform().isLinux;
  late Directory tempHome;
  late Map<String, String> baseEnv;

  setUpAll(() {
    tempHome = createResolvedTempDirectorySync('tool_extensions_home.');
    baseEnv = <String, String>{
      'HOME': tempHome.path,
      'USERPROFILE': tempHome.path,
      'APPDATA': tempHome.path,
      'BOT': 'true',
    };
  });

  tearDownAll(() {
    tryToDelete(tempHome);
  });

  test('flutter doctor executes extension validators when enabled', () async {
    final ProcessResult result = await processManager.run(
      <String>[flutterBin, 'doctor', '-v'],
      environment: <String, String>{...baseEnv, 'FLUTTER_TOOL_EXTENSIONS': 'true'},
    );

    if (isLinux) {
      expect(result.stdout, contains('[✓] Linux Custom Extension Prototype'));
      expect(result.stdout, contains('Linux custom extension toolchain is operational'));
    } else {
      expect(result.stdout, isNot(contains('Linux Custom Extension Prototype')));
    }
    expect(result.exitCode, 0);
  });

  test('flutter config outputs extension settings when enabled', () async {
    final ProcessResult result = await processManager.run(
      <String>[flutterBin, 'config', '--list'],
      environment: <String, String>{...baseEnv, 'FLUTTER_TOOL_EXTENSIONS': 'true'},
    );

    if (isLinux) {
      expect(result.stdout, contains('Extension Settings:'));
      expect(
        result.stdout,
        contains(
          '  Linux Custom Extension Prototype (package:flutter_tools_extension_linux_prototype):',
        ),
      );
      expect(result.stdout, contains('    enable-linux-custom-prototype:'));
    } else {
      expect(result.stdout, isNot(contains('Extension Settings:')));
    }
    expect(result.exitCode, 0);
  });

  test('flutter config sets and clears extension settings via ConfigAction when enabled', () async {
    if (!isLinux) {
      return;
    }
    final env = <String, String>{...baseEnv, 'FLUTTER_TOOL_EXTENSIONS': 'true'};

    final ProcessResult setResult = await processManager.run(<String>[
      flutterBin,
      'config',
      '--linux-gtk-version=4',
    ], environment: env);
    expect(
      setResult.exitCode,
      0,
      reason: 'stdout: ${setResult.stdout}\nstderr: ${setResult.stderr}',
    );
    expect(setResult.stdout, contains('Setting "linux-gtk-version" value to "4".'));

    final ProcessResult listAfterSet = await processManager.run(<String>[
      flutterBin,
      'config',
      '--list',
    ], environment: env);
    expect(listAfterSet.exitCode, 0);
    expect(listAfterSet.stdout, contains('    linux-gtk-version: 4'));

    final ProcessResult clearActionResult = await processManager.run(<String>[
      flutterBin,
      'config',
      '--clear-linux-custom-settings',
    ], environment: env);
    expect(
      clearActionResult.exitCode,
      0,
      reason: 'stdout: ${clearActionResult.stdout}\nstderr: ${clearActionResult.stderr}',
    );
    expect(clearActionResult.stdout, contains('Removing "linux-gtk-version" value.'));

    final ProcessResult listAfterClear = await processManager.run(<String>[
      flutterBin,
      'config',
      '--list',
    ], environment: env);
    expect(listAfterClear.exitCode, 0);
    expect(listAfterClear.stdout, contains('    linux-gtk-version: 3'));
  });

  test('flutter devices outputs custom extension device when enabled', () async {
    final ProcessResult result = await processManager.run(
      <String>[flutterBin, 'devices'],
      environment: <String, String>{...baseEnv, 'FLUTTER_TOOL_EXTENSIONS': 'true'},
    );

    if (isLinux) {
      expect(result.stdout, contains('Linux Custom Extension Prototype Device'));
    } else {
      expect(result.stdout, isNot(contains('Linux Custom Extension Prototype Device')));
    }
    expect(result.exitCode, 0);
  });

  test('tool extensions are disabled by default', () async {
    final ProcessResult doctorResult = await processManager.run(<String>[
      flutterBin,
      'doctor',
      '-v',
    ], environment: baseEnv);
    expect(doctorResult.stdout, isNot(contains('Linux Custom Extension Prototype')));
    expect(doctorResult.exitCode, 0);
    final ProcessResult configResult = await processManager.run(<String>[
      flutterBin,
      'config',
      '--list',
    ], environment: baseEnv);
    expect(configResult.stdout, isNot(contains('Extension Settings:')));
    expect(configResult.exitCode, 0);

    final ProcessResult devicesResult = await processManager.run(<String>[
      flutterBin,
      'devices',
    ], environment: baseEnv);
    expect(devicesResult.stdout, isNot(contains('Linux Custom Extension Prototype Device')));
    expect(devicesResult.exitCode, 0);
  });

  test(
    'flutter run --use-application-binary launches prebuilt binary on extension device with engine switches and entrypoint args',
    () async {
      final Directory projectDir = tempHome.childDirectory('custom_app_prebuilt');
      if (projectDir.existsSync()) {
        projectDir.deleteSync(recursive: true);
      }
      projectDir.childDirectory('linux').createSync(recursive: true);
      projectDir.childFile('pubspec.yaml').writeAsStringSync('''
name: custom_app_prebuilt
environment:
  sdk: ^3.0.0
''');

      final File envOutFile = projectDir.childFile('prebuilt_env.txt');
      final File envTmpFile = projectDir.childFile('prebuilt_env.txt.tmp');
      final File prebuiltScript = projectDir.childFile('prebuilt_app.sh')
        ..writeAsStringSync('''
#!/bin/sh
trap '' TERM
{
  echo "ARGS=\$*"
  echo "SWITCHES=\$FLUTTER_ENGINE_SWITCHES"
  echo "SWITCH_1=\$FLUTTER_ENGINE_SWITCH_1"
  echo "SWITCH_2=\$FLUTTER_ENGINE_SWITCH_2"
} > "${envTmpFile.path}" && mv "${envTmpFile.path}" "${envOutFile.path}"
exit 0
''');
      await processManager.run(<String>['chmod', '+x', prebuiltScript.path]);

      final ProcessResult runResult = await processManager.run(
        <String>[
          flutterBin,
          'run',
          '-d',
          'custom_linux_device',
          '--release',
          '--no-resident',
          '--no-pub',
          '--use-application-binary=${prebuiltScript.path}',
          '--route=/custom-route',
          '--dart-entrypoint-args=--custom-arg',
        ],
        workingDirectory: projectDir.path,
        environment: <String, String>{...baseEnv, 'FLUTTER_TOOL_EXTENSIONS': 'true'},
      );

      expect(
        runResult.exitCode,
        0,
        reason: 'stdout: ${runResult.stdout}\nstderr: ${runResult.stderr}',
      );
      final stopwatch = Stopwatch()..start();
      while (!envOutFile.existsSync() && stopwatch.elapsed < const Duration(seconds: 10)) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(
        envOutFile.existsSync(),
        isTrue,
        reason: 'stdout: ${runResult.stdout}\nstderr: ${runResult.stderr}',
      );
      final String captured = envOutFile.readAsStringSync();
      expect(captured, contains('ARGS=--custom-arg'));
      expect(captured, contains('SWITCH_1=enable-dart-profiling=true'));
      expect(captured, contains('SWITCH_2=route=/custom-route'));
    },
    skip: !isLinux, // [intended] Linux prototype device only registers on Linux hosts.
  );

  test(
    'flutter emulators does not expose prototype emulators or alter built-in behavior when enabled',
    () async {
      final String missingAndroidSdk = tempHome.childDirectory('missing_android_sdk').path;
      final envWithoutAndroid = <String, String>{
        ...baseEnv,
        'ANDROID_HOME': missingAndroidSdk,
        'ANDROID_SDK_ROOT': missingAndroidSdk,
      };
      final ProcessResult baseline = await processManager.run(
        <String>[flutterBin, 'emulators'],
        environment: <String, String>{...envWithoutAndroid, 'FLUTTER_TOOL_EXTENSIONS': 'false'},
      );
      final ProcessResult enabled = await processManager.run(
        <String>[flutterBin, 'emulators'],
        environment: <String, String>{...envWithoutAndroid, 'FLUTTER_TOOL_EXTENSIONS': 'true'},
      );

      expect(enabled.stdout, isNot(contains('Linux Custom Extension Prototype')));
      expect(
        enabled.exitCode,
        baseline.exitCode,
        reason:
            'baseline stdout: ${baseline.stdout}\nbaseline stderr: ${baseline.stderr}\n'
            'enabled stdout: ${enabled.stdout}\nenabled stderr: ${enabled.stderr}',
      );
      if (!const LocalPlatform().isMacOS || baseline.exitCode != 0) {
        expect(enabled.exitCode, 1);
        expect(enabled.stderr, contains('Unable to find any emulator sources.'));
      }
    },
  );

  test(
    'flutter install with --use-application-binary succeeds on custom extension device when enabled',
    () async {
      final Directory projectDir = tempHome.childDirectory('custom_install_app');
      if (projectDir.existsSync()) {
        projectDir.deleteSync(recursive: true);
      }
      projectDir.createSync(recursive: true);
      projectDir.childFile('pubspec.yaml').writeAsStringSync('''
name: custom_install_app
environment:
  sdk: ^3.7.0-0
''');
      final File binaryFile = projectDir.childFile('prebuilt_bundle.bin')
        ..writeAsStringSync('binary-payload');

      final ProcessResult result = await processManager.run(
        <String>[
          flutterBin,
          'install',
          '-d',
          'custom_linux_device',
          '--use-application-binary=${binaryFile.path}',
        ],
        workingDirectory: projectDir.path,
        environment: <String, String>{...baseEnv, 'FLUTTER_TOOL_EXTENSIONS': 'true'},
      );

      expect(result.exitCode, 0, reason: 'stdout: ${result.stdout}\nstderr: ${result.stderr}');
      expect(
        result.stdout,
        contains('Installing prebuilt_bundle.bin to Linux Custom Extension Prototype Device...'),
      );

      final ProcessResult uninstallResult = await processManager.run(
        <String>[flutterBin, 'install', '-d', 'custom_linux_device', '--uninstall-only'],
        workingDirectory: projectDir.path,
        environment: <String, String>{...baseEnv, 'FLUTTER_TOOL_EXTENSIONS': 'true'},
      );
      expect(
        uninstallResult.exitCode,
        0,
        reason: 'stdout: ${uninstallResult.stdout}\nstderr: ${uninstallResult.stderr}',
      );
      expect(
        uninstallResult.stdout,
        contains('Uninstalling custom_install_app from Linux Custom Extension Prototype Device...'),
      );
    },
    skip: !isLinux, // [intended] Prototype device extension only runs on Linux.
  );

  test('flutter devices -v gracefully shuts down active tool extensions on exit', () async {
    final ProcessResult result = await processManager.run(
      <String>[flutterBin, 'devices', '-v'],
      environment: <String, String>{...baseEnv, 'FLUTTER_TOOL_EXTENSIONS': 'true'},
    );

    expect(result.exitCode, 0, reason: 'stdout: ${result.stdout}\nstderr: ${result.stderr}');
    if (isLinux) {
      expect(
        result.stdout,
        contains('[ToolExtensionIsolate] Handling extension.shutdown request.'),
      );
      expect(result.stdout, contains('ExtensionConnection disposing isolate connection.'));
    }
  });

  test('flutter assemble with custom TargetPlatform and ExtensionPluginPlatformKey generates custom platform Dart plugin registrant', () async {
    final Directory workspaceDir = tempHome.childDirectory('custom_assemble_workspace')
      ..createSync(recursive: true);
    final Directory projectDir = workspaceDir.childDirectory('my_app')..createSync(recursive: true);
    final Directory customPluginDir = workspaceDir.childDirectory('path_provider_custom_os')
      ..createSync(recursive: true);
    final Directory otherPluginDir = workspaceDir.childDirectory('path_provider_other')
      ..createSync(recursive: true);
    final Directory flutterStubDir = workspaceDir.childDirectory('flutter_stub')
      ..createSync(recursive: true);
    flutterStubDir
        .childDirectory('lib')
        .childDirectory('src')
        .childFile('dart_plugin_registrant.dart')
        .createSync(recursive: true);

    customPluginDir.childFile('pubspec.yaml').writeAsStringSync('''
name: path_provider_custom_os
environment:
  sdk: ^3.7.0-0
  flutter: ">=1.20.0"
flutter:
  plugin:
    implements: path_provider
    platforms:
      custom_os:
        dartPluginClass: PathProviderCustomOs
''');
    customPluginDir.childDirectory('lib').childFile('path_provider_custom_os.dart')
      ..createSync(recursive: true)
      ..writeAsStringSync('''
class PathProviderCustomOs {
  static void registerWith() {}
}
''');

    otherPluginDir.childFile('pubspec.yaml').writeAsStringSync('''
name: path_provider_other
environment:
  sdk: ^3.7.0-0
  flutter: ">=1.20.0"
flutter:
  plugin:
    implements: path_provider
    platforms:
      other_os:
        dartPluginClass: PathProviderOther
''');
    otherPluginDir.childDirectory('lib').childFile('path_provider_other.dart')
      ..createSync(recursive: true)
      ..writeAsStringSync('''
class PathProviderOther {
  static void registerWith() {}
}
''');

    projectDir.childFile('pubspec.yaml').writeAsStringSync('''
name: my_app
environment:
  sdk: ^3.7.0-0
dependencies:
  path_provider_custom_os:
    path: ../path_provider_custom_os
  path_provider_other:
    path: ../path_provider_other
flutter:
  uses-material-design: false
''');
    projectDir.childDirectory('lib').childFile('main.dart')
      ..createSync(recursive: true)
      ..writeAsStringSync('void main() {}\n');
    writePackageConfigFiles(
      directory: projectDir,
      mainLibName: 'my_app',
      packages: <String, String>{
        'flutter': flutterStubDir.uri.toString(),
        'path_provider_custom_os': customPluginDir.uri.toString(),
        'path_provider_other': otherPluginDir.uri.toString(),
      },
    );

    final Directory outputDir = projectDir.childDirectory('build').childDirectory('custom_out');
    final assembleArgs = <String>[
      flutterBin,
      'assemble',
      '--no-version-check',
      '--output=${outputDir.path}',
      '-dTargetPlatform=custom-arm64',
      '-dExtensionPluginPlatformKey=custom_os',
      '-dBuildMode=debug',
      '-dTargetFile=lib/main.dart',
      'kernel_snapshot_program',
    ];
    final ProcessResult disabledResult = await processManager.run(
      assembleArgs,
      workingDirectory: projectDir.path,
      environment: baseEnv,
    );
    expect(disabledResult.exitCode, isNot(0));
    expect(disabledResult.stderr, contains('require the tool extensions feature to be enabled'));

    final ProcessResult result = await processManager.run(
      assembleArgs,
      workingDirectory: projectDir.path,
      environment: <String, String>{...baseEnv, 'FLUTTER_TOOL_EXTENSIONS': 'true'},
    );

    expect(result.exitCode, 0, reason: 'stdout: ${result.stdout}\nstderr: ${result.stderr}');
    final File registrantFile = projectDir
        .childDirectory('.dart_tool')
        .childDirectory('flutter_build')
        .childFile('dart_plugin_registrant.dart');
    expect(registrantFile.existsSync(), isTrue);
    final String registrantContent = registrantFile.readAsStringSync();
    expect(
      registrantContent,
      contains("const String.fromEnvironment('FLUTTER_CUSTOM_PLATFORM') == 'custom_os'"),
    );
    expect(
      registrantContent,
      contains('path_provider_custom_os.PathProviderCustomOs.registerWith()'),
    );
    expect(registrantContent, isNot(contains('PathProviderOther')));
  });

  // Regression tests moved from general.shard for https://github.com/flutter/flutter/issues/195966.
  test('ExtensionConnection.spawnUri spawns extension script and completes handshake', () async {
    final logger = BufferLogger.test();
    final (Uri entrypointUri, Uri packageConfigUri, ExtensionPackageConfig expectedConfig) =
        await _resolveLinuxPrototypeExtension();

    final ExtensionConnection connection = await ExtensionConnection.spawnUri(
      entrypointUri,
      expectedConfig: expectedConfig,
      extensionName: _linuxPrototypePackageName,
      logger: logger,
      packageConfigUri: packageConfigUri,
    );
    addTearDown(connection.dispose);

    expect(connection.extensionName, _linuxPrototypePackageName);
    expect(
      connection.capabilities.services,
      containsAll(const <String>['diagnostics', 'config', 'build', 'template']),
    );
  });

  test('ExtensionConnection.spawnUri throws StateError when expectedConfig does not match capabilities', () async {
    final logger = BufferLogger.test();
    final (Uri entrypointUri, Uri packageConfigUri, ExtensionPackageConfig prototypeConfig) =
        await _resolveLinuxPrototypeExtension();

    await expectLater(
      ExtensionConnection.spawnUri(
        entrypointUri,
        expectedConfig: ExtensionPackageConfig(
          name: _linuxPrototypePackageName,
          hostPlatforms: prototypeConfig.hostPlatforms,
          services: const <String>{'diagnostics'},
        ),
        logger: logger,
        packageConfigUri: packageConfigUri,
      ),
      throwsA(
        isA<StateError>().having(
          (StateError e) => e.message,
          'message',
          contains('capabilities mismatch: extension/flutter_tools/config.yaml declares services'),
        ),
      ),
    );

    await expectLater(
      ExtensionConnection.spawnUri(
        entrypointUri,
        expectedConfig: ExtensionPackageConfig(
          name: _linuxPrototypePackageName,
          hostPlatforms: const <String>{'macos'},
          services: prototypeConfig.services,
        ),
        logger: logger,
        packageConfigUri: packageConfigUri,
      ),
      throwsA(
        isA<StateError>().having(
          (StateError e) => e.message,
          'message',
          contains(
            'capabilities mismatch: extension/flutter_tools/config.yaml declares host_platforms',
          ),
        ),
      ),
    );
  });

  test(
    'ExtensionConnection.spawnUri sanitizes const Map and CastMap payloads under --enable-asserts',
    () async {
      var assertsEnabled = false;
      assert(() {
        assertsEnabled = true;
        return true;
      }());
      expect(assertsEnabled, isTrue);

      final Directory tempDir = createResolvedTempDirectorySync('const_map_ext.');
      addTearDown(() => tryToDelete(tempDir));

      final File scriptFile = tempDir.childFile('const_map_extension.dart')
        ..writeAsStringSync(r'''
import 'dart:async';

import 'package:flutter_tools_extension/flutter_tools_extension.dart';

final class _ConstMapService extends ToolExtensionService {
  @override
  String get namespace => 'echo';

  @override
  Future<Map<String, ExtensionRpcHandler>> initialize() async => <String, ExtensionRpcHandler>{
    'roundTrip': (Map<String, Object?> params) {
      final Object? top = params['hostKey'];
      final Map<String, Object?> nested = params['hostNested']! as Map<String, Object?>;
      final List<Object?> items = params['hostItems']! as List<Object?>;
      final Map<String, Object?> itemMap = items.first! as Map<String, Object?>;
      if (top != 'hostVal' || nested['inner'] != 'fromHost' || itemMap['item'] != 1) {
        throw StateError('Unexpected params: $params');
      }
      // Return a const map distinct from the host's const map so receiver
      // canonicalization cannot mask an unsanitized extension-to-host response.
      return const <String, Object?>{
        'extKey': 'extVal',
        'extNested': <String, Object?>{'inner': 'fromExt'},
        'extItems': <Object?>[
          <String, Object?>{'item': 2},
        ],
      };
    },
    'echoCast': (Map<String, Object?> params) =>
        <Object?, Object?>{'extCastKey': params['hostCastKey']}.cast<String, Object?>(),
  };
}

void main(List<String> args, Object? sendPort) {
  unawaited(
    ToolExtensionEntryPoint.run(
      sendPort,
      <ToolExtensionService>[_ConstMapService()],
      extensionName: 'const_map_ext',
    ),
  );
}
''');

      final Uri? packageConfigUri = await Isolate.packageConfig;
      expect(packageConfigUri, isNotNull);

      final logger = BufferLogger.test();
      final ExtensionConnection connection = await ExtensionConnection.spawnUri(
        scriptFile.uri,
        extensionName: 'const_map_ext',
        logger: logger,
        packageConfigUri: packageConfigUri!,
      );
      addTearDown(connection.dispose);

      final Object? response = await connection.sendRequest(
        'echo.roundTrip',
        params: const <String, Object?>{
          'hostKey': 'hostVal',
          'hostNested': <String, Object?>{'inner': 'fromHost'},
          'hostItems': <Object?>[
            <String, Object?>{'item': 1},
          ],
        },
      );
      expect(response, isA<Map<String, Object?>>());
      final resultMap = response! as Map<String, Object?>;
      expect(resultMap['extKey'], 'extVal');
      expect((resultMap['extNested']! as Map<String, Object?>)['inner'], 'fromExt');
      expect(((resultMap['extItems']! as List<Object?>).first! as Map<String, Object?>)['item'], 2);

      final rawCastSource = <Object?, Object?>{'hostCastKey': 'castVal'};
      final Object? castResponse = await connection.sendRequest(
        'echo.echoCast',
        params: rawCastSource.cast<String, Object?>(),
      );
      expect(castResponse, isA<Map<String, Object?>>());
      expect((castResponse! as Map<String, Object?>)['extCastKey'], 'castVal');
    },
  );
}
