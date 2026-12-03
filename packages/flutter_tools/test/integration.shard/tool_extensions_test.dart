// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:isolate';

import 'package:file/file.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/experimental/extension_discovery.dart';
import 'package:package_config/package_config.dart';

import '../src/common.dart';
import 'test_utils.dart';

void _seedProjectWithLinuxPrototypeExtension(Directory projectDir) {
  projectDir.createSync(recursive: true);
  final String flutterRoot = getFlutterRoot();
  final Directory flutterToolsDir = fileSystem
      .directory(flutterRoot)
      .childDirectory('packages')
      .childDirectory('flutter_tools');
  final Directory prototypeDir = flutterToolsDir
      .childDirectory('packages')
      .childDirectory('flutter_tools_extension_linux_prototype');

  final File pubspecFile = projectDir.childFile('pubspec.yaml');
  if (!pubspecFile.existsSync()) {
    pubspecFile.writeAsStringSync('''
name: test_ext_project
environment:
  sdk: ^3.7.0-0
dev_dependencies:
  flutter_tools_extension_linux_prototype:
    path: ${prototypeDir.path}
''');
  }

  final File sourcePackageConfig = flutterToolsDir
      .childDirectory('.dart_tool')
      .childFile('package_config.json');
  final PackageConfig sourceConfig = PackageConfig.parseBytes(
    sourcePackageConfig.readAsBytesSync(),
    sourcePackageConfig.absolute.uri,
  );
  final buffer = StringBuffer();
  PackageConfig.writeString(sourceConfig, buffer);
  projectDir.childDirectory('.dart_tool').childFile('package_config.json')
    ..createSync(recursive: true)
    ..writeAsStringSync(buffer.toString());
}

const _linuxPrototypePackageName = 'flutter_tools_extension_linux_prototype';

Future<(Uri, Uri)> _resolveLinuxPrototypeExtension() async {
  final Uri? libUri = await Isolate.resolvePackageUri(
    Uri.parse('package:$_linuxPrototypePackageName/$_linuxPrototypePackageName.dart'),
  );
  expect(libUri, isNotNull);
  final Uri entrypointUri = libUri!.resolve('../extension/flutter_tools/extension.dart');
  final Uri? packageConfigUri = await Isolate.packageConfig;
  expect(packageConfigUri, isNotNull);
  return (entrypointUri, packageConfigUri!);
}

void main() {
  final bool isLinux = const LocalPlatform().isLinux;
  late Directory tempHome;
  late Directory workspaceProjectDir;
  late Map<String, String> baseEnv;

  setUpAll(() {
    tempHome = createResolvedTempDirectorySync('tool_extensions_home.');
    workspaceProjectDir = tempHome.childDirectory('workspace_project');
    _seedProjectWithLinuxPrototypeExtension(workspaceProjectDir);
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
      workingDirectory: workspaceProjectDir.path,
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
      workingDirectory: workspaceProjectDir.path,
      environment: <String, String>{...baseEnv, 'FLUTTER_TOOL_EXTENSIONS': 'true'},
    );

    if (isLinux) {
      expect(result.stdout, contains('Extension Settings:'));
      expect(result.stdout, contains('  Linux Custom Extension Prototype:'));
      expect(result.stdout, contains('    enable-linux-custom-prototype:'));
    } else {
      expect(result.stdout, isNot(contains('Extension Settings:')));
    }
    expect(result.exitCode, 0);
  });

  test('flutter devices outputs custom extension device when enabled', () async {
    final ProcessResult result = await processManager.run(
      <String>[flutterBin, 'devices'],
      workingDirectory: workspaceProjectDir.path,
      environment: <String, String>{...baseEnv, 'FLUTTER_TOOL_EXTENSIONS': 'true'},
    );

    if (isLinux) {
      expect(result.stdout, contains('Linux Custom Extension Prototype Device'));
    } else {
      expect(result.stdout, isNot(contains('Linux Custom Extension Prototype Device')));
    }
    expect(result.exitCode, 0);
  });

  test('tool extensions are disabled by default and in safe mode', () async {
    final ProcessResult doctorResult = await processManager.run(
      <String>[flutterBin, 'doctor', '-v'],
      workingDirectory: workspaceProjectDir.path,
      environment: baseEnv,
    );
    expect(doctorResult.stdout, isNot(contains('Linux Custom Extension Prototype')));
    expect(doctorResult.exitCode, 0);

    final ProcessResult configResult = await processManager.run(
      <String>[flutterBin, 'config', '--list'],
      workingDirectory: workspaceProjectDir.path,
      environment: baseEnv,
    );
    expect(configResult.stdout, isNot(contains('Extension Settings:')));
    expect(configResult.exitCode, 0);

    final ProcessResult devicesResult = await processManager.run(
      <String>[flutterBin, 'devices'],
      workingDirectory: workspaceProjectDir.path,
      environment: baseEnv,
    );
    expect(devicesResult.stdout, isNot(contains('Linux Custom Extension Prototype Device')));
    expect(devicesResult.exitCode, 0);

    final ProcessResult noExtFlagResult = await processManager.run(
      <String>[flutterBin, '--no-extensions', 'config', '--list'],
      workingDirectory: workspaceProjectDir.path,
      environment: <String, String>{...baseEnv, 'FLUTTER_TOOL_EXTENSIONS': 'true'},
    );
    expect(noExtFlagResult.stdout, isNot(contains('Extension Settings:')));
    expect(noExtFlagResult.exitCode, 0);

    final ProcessResult noExtEnvResult = await processManager.run(
      <String>[flutterBin, 'config', '--list'],
      workingDirectory: workspaceProjectDir.path,
      environment: <String, String>{
        ...baseEnv,
        'FLUTTER_TOOL_EXTENSIONS': 'true',
        'FLUTTER_NO_EXTENSIONS': '1',
      },
    );
    expect(noExtEnvResult.stdout, isNot(contains('Extension Settings:')));
    expect(noExtEnvResult.exitCode, 0);
  });

  test('flutter create with custom template succeeds when enabled', () async {
    final Directory projectDir = tempHome.childDirectory('custom_app');
    if (projectDir.existsSync()) {
      projectDir.deleteSync(recursive: true);
    }

    final ProcessResult result = await processManager.run(
      <String>[flutterBin, 'create', '--no-pub', '--template=custom-linux-app', projectDir.path],
      workingDirectory: workspaceProjectDir.path,
      environment: <String, String>{...baseEnv, 'FLUTTER_TOOL_EXTENSIONS': 'true'},
    );

    if (isLinux) {
      expect(result.exitCode, 0, reason: 'stdout: ${result.stdout}\nstderr: ${result.stderr}');
      expect(projectDir.existsSync(), isTrue);
      final File verificationFile = projectDir.childFile('.custom_device_extension_info');
      expect(verificationFile.existsSync(), isTrue);
      expect(
        verificationFile.readAsStringSync().trim(),
        'Custom Linux Device Extension App Template Verified',
      );
    } else {
      expect(
        result.exitCode,
        isNot(0),
        reason: 'stdout: ${result.stdout}\nstderr: ${result.stderr}',
      );
      expect(result.stderr, contains('custom-linux-app'));
      expect(projectDir.existsSync(), isFalse);
    }
  });

  test('flutter create with custom template fails when disabled', () async {
    final Directory projectDir = tempHome.childDirectory('custom_app_disabled');
    if (projectDir.existsSync()) {
      projectDir.deleteSync(recursive: true);
    }

    final ProcessResult result = await processManager.run(
      <String>[flutterBin, 'create', '--template=custom-linux-app', projectDir.path],
      workingDirectory: workspaceProjectDir.path,
      environment: baseEnv, // disabled by default
    );

    expect(result.exitCode, isNot(0));
    expect(result.stderr, contains('is not an allowed value for option "--template"'));
    expect(projectDir.existsSync(), isFalse);
  });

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
        workingDirectory: workspaceProjectDir.path,
        environment: <String, String>{...envWithoutAndroid, 'FLUTTER_TOOL_EXTENSIONS': 'false'},
      );
      final ProcessResult enabled = await processManager.run(
        <String>[flutterBin, 'emulators'],
        workingDirectory: workspaceProjectDir.path,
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

  test('flutter devices -v gracefully shuts down active tool extensions on exit', () async {
    final ProcessResult result = await processManager.run(
      <String>[flutterBin, 'devices', '-v'],
      workingDirectory: workspaceProjectDir.path,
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

  // Regression tests moved from general.shard for https://github.com/flutter/flutter/issues/195966.
  test('ExtensionConnection.spawnUri spawns extension script and completes handshake', () async {
    final logger = BufferLogger.test();
    final (Uri entrypointUri, Uri packageConfigUri) = await _resolveLinuxPrototypeExtension();

    final ExtensionConnection connection = await ExtensionConnection.spawnUri(
      entrypointUri,
      extensionName: _linuxPrototypePackageName,
      logger: logger,
      packageConfigUri: packageConfigUri,
    );
    addTearDown(connection.dispose);

    expect(connection.extensionName, _linuxPrototypePackageName);
    expect(
      connection.capabilities.services,
      containsAll(const <String>[
        'diagnostics',
        'config',
        'template',
        'device',
        'build',
        'clean',
        'artifact',
      ]),
    );
  });
}
