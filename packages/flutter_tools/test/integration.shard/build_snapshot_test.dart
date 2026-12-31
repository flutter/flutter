// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';

import 'package:file/file.dart';
import 'package:flutter_tools/src/base/io.dart';

import '../src/common.dart';
import 'test_utils.dart';

void main() {
  final String flutterRoot = getFlutterRoot();
  final String flutterToolsDir = fileSystem.path.join(flutterRoot, 'packages', 'flutter_tools');
  final String flutterToolsPackageConfig = fileSystem.path.join(
    flutterToolsDir,
    '.dart_tool',
    'package_config.json',
  );
  final String buildSnapshotScript = fileSystem.path.join(
    flutterToolsDir,
    'tool',
    'build_snapshot.dart',
  );
  final String dartExe = fileSystem.path.join(
    flutterRoot,
    'bin',
    'cache',
    'dart-sdk',
    'bin',
    platform.isWindows ? 'dart.exe' : 'dart',
  );

  final String flutterToolsPackageGraph = fileSystem.path.join(
    flutterToolsDir,
    '.dart_tool',
    'package_graph.json',
  );

  /// Writes `.dart_tool/package_config.json` and `.dart_tool/package_graph.json`
  /// inside [packageDir] reusing resolved packages from `flutter_tools` plus
  /// [packageName], avoiding network access during tests.
  String writeDerivedPackageConfig(
    Directory packageDir,
    String packageName, {
    List<String> dependencies = const <String>[],
  }) {
    final Uri baseUri = fileSystem.file(flutterToolsPackageConfig).uri;
    final decoded = jsonDecode(
      fileSystem.file(flutterToolsPackageConfig).readAsStringSync(),
    ) as Map<String, Object?>;
    final basePackages = decoded['packages']! as List<Object?>;
    final resolvedPackages = <Map<String, Object?>>[
      for (final Object? entry in basePackages)
        <String, Object?>{
          ...(entry! as Map<String, Object?>),
          'rootUri': baseUri
              .resolve((entry as Map<String, Object?>)['rootUri']! as String)
              .toString(),
        },
      <String, Object?>{
        'name': packageName,
        'rootUri': '../',
        'packageUri': 'lib/',
        'languageVersion': '3.8',
      },
    ];
    final String configPath = fileSystem.path.join(
      packageDir.path,
      '.dart_tool',
      'package_config.json',
    );
    writeFile(
      configPath,
      jsonEncode(<String, Object?>{'configVersion': 2, 'packages': resolvedPackages}),
    );

    final decodedGraph = jsonDecode(
      fileSystem.file(flutterToolsPackageGraph).readAsStringSync(),
    ) as Map<String, Object?>;
    final baseGraphPackages = decodedGraph['packages']! as List<Object?>;
    final String graphPath = fileSystem.path.join(
      packageDir.path,
      '.dart_tool',
      'package_graph.json',
    );
    writeFile(
      graphPath,
      jsonEncode(<String, Object?>{
        'roots': <String>[packageName],
        'packages': <Object?>[
          <String, Object?>{
            'name': packageName,
            'version': '0.0.0',
            'dependencies': dependencies,
            'devDependencies': const <String>[],
          },
          ...baseGraphPackages,
        ],
        'configVersion': 1,
      }),
    );
    return configPath;
  }

  test('build_snapshot.dart builds app-jit snapshot when package has no build hooks', () async {
    final Directory tempDir = createResolvedTempDirectorySync('build_snapshot_no_hooks.');
    try {
      final Directory pkgDir = tempDir.childDirectory('pkg')..createSync();
      writeFile(fileSystem.path.join(pkgDir.path, 'pubspec.yaml'), '''
name: no_hooks_app
environment:
  sdk: ^3.8.0
''');
      final String scriptPath = fileSystem.path.join(pkgDir.path, 'bin', 'main.dart');
      writeFile(scriptPath, r'''
void main(List<String> args) {
  print('no_hooks_ok:${args.join(",")}');
}
''');
      final String packageConfigPath = writeDerivedPackageConfig(pkgDir, 'no_hooks_app');
      final Directory outDir = tempDir.childDirectory('out')..createSync();
      final String snapshotPath = fileSystem.path.join(outDir.path, 'app.snapshot');

      final ProcessResult buildResult = await processManager.run(<String>[
        dartExe,
        '--verbosity=error',
        '--packages=$flutterToolsPackageConfig',
        buildSnapshotScript,
        '--snapshot=$snapshotPath',
        '--script=$scriptPath',
        '--packages=$packageConfigPath',
        '--dart=$dartExe',
        '--root-package=no_hooks_app',
        '--no-enable-mirrors',
      ]);
      expect(buildResult, const ProcessResultMatcher());
      expect(fileSystem.file(snapshotPath).existsSync(), isTrue);
      expect(outDir.childDirectory('flutter_tools_native_assets').existsSync(), isFalse);

      final ProcessResult runResult = await processManager.run(<String>[
        dartExe,
        snapshotPath,
        'hello',
      ], workingDirectory: tempDir.path);
      expect(runResult, const ProcessResultMatcher());
      expect((runResult.stdout as String).trim(), 'no_hooks_ok:hello');
    } finally {
      tryToDelete(tempDir);
    }
  });

  test(
    'build_snapshot.dart embeds native code assets (system/process) into app-jit snapshot',
    () async {
      final Directory tempDir = createResolvedTempDirectorySync('build_snapshot_system_asset.');
      try {
        final Directory pkgDir = tempDir.childDirectory('pkg')..createSync();
        writeFile(fileSystem.path.join(pkgDir.path, 'pubspec.yaml'), '''
name: system_asset_app
environment:
  sdk: ^3.8.0
dependencies:
  code_assets: any
  hooks: any
''');
        writeFile(fileSystem.path.join(pkgDir.path, 'hook', 'build.dart'), '''
import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';

void main(List<String> args) async {
  await build(args, (BuildInput input, BuildOutputBuilder output) async {
    final OS targetOS = input.config.code.targetOS;
    output.assets.code.add(
      CodeAsset(
        package: input.packageName,
        name: 'src/native.dart',
        linkMode: targetOS == OS.windows
            ? DynamicLoadingSystem(Uri.file('kernel32.dll'))
            : LookupInProcess(),
      ),
    );
  });
}
''');
        writeFile(
          fileSystem.path.join(pkgDir.path, 'lib', 'src', 'native.dart'),
          platform.isWindows
              ? '''
import 'dart:ffi';

@Native<Uint32 Function()>(symbol: 'GetCurrentProcessId')
external int currentProcessId();
'''
              : '''
import 'dart:ffi';

@Native<Int32 Function()>(symbol: 'getpid')
external int currentProcessId();
''',
        );
        final String scriptPath = fileSystem.path.join(pkgDir.path, 'bin', 'main.dart');
        writeFile(scriptPath, r'''
import 'package:system_asset_app/src/native.dart';

void main() {
  print('pid=${currentProcessId()}');
}
''');
        final String packageConfigPath = writeDerivedPackageConfig(
          pkgDir,
          'system_asset_app',
          dependencies: const <String>['code_assets', 'hooks'],
        );
        final Directory outDir = tempDir.childDirectory('out')..createSync();
        final String snapshotPath = fileSystem.path.join(outDir.path, 'app.snapshot');

        final ProcessResult buildResult = await processManager.run(<String>[
          dartExe,
          '--verbosity=error',
          '--packages=$flutterToolsPackageConfig',
          buildSnapshotScript,
          '--snapshot=$snapshotPath',
          '--script=$scriptPath',
          '--packages=$packageConfigPath',
          '--dart=$dartExe',
          '--root-package=system_asset_app',
          '--no-enable-mirrors',
        ]);
        expect(buildResult, const ProcessResultMatcher());
        expect(fileSystem.file(snapshotPath).existsSync(), isTrue);

        final ProcessResult runResult = await processManager.run(<String>[
          dartExe,
          snapshotPath,
        ], workingDirectory: tempDir.path);
        expect(runResult, const ProcessResultMatcher());
        final String output = (runResult.stdout as String).trim();
        expect(output, matches(RegExp(r'^pid=[1-9]\d*$')));
      } finally {
        tryToDelete(tempDir);
      }
    },
  );

  test(
    'build_snapshot.dart bundles relocatable dynamic libraries alongside app-jit snapshot',
    () async {
      final Directory tempDir = createResolvedTempDirectorySync('build_snapshot_bundled_asset.');
      try {
        final Directory pkgDir = tempDir.childDirectory('pkg')..createSync();
        writeFile(fileSystem.path.join(pkgDir.path, 'pubspec.yaml'), '''
name: bundled_asset_app
environment:
  sdk: ^3.8.0
dependencies:
  code_assets: any
  hooks: any
''');
        writeFile(fileSystem.path.join(pkgDir.path, 'src', 'answer.c'), '''
int answer(void) {
  return 42;
}
''');
        writeFile(fileSystem.path.join(pkgDir.path, 'hook', 'build.dart'), r'''
import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';

void main(List<String> args) async {
  await build(args, (BuildInput input, BuildOutputBuilder output) async {
    final OS targetOS = input.config.code.targetOS;
    final String dylibName = targetOS.dylibFileName('answer');
    final Uri dylibUri = input.outputDirectory.resolve(dylibName);
    final Uri cSource = input.packageRoot.resolve('src/answer.c');
    final ProcessResult result = await Process.run('cc', <String>[
      '-shared',
      '-fPIC',
      '-o',
      dylibUri.toFilePath(),
      cSource.toFilePath(),
    ]);
    if (result.exitCode != 0) {
      throw StateError('cc failed: ${result.stderr}');
    }
    output.assets.code.add(
      CodeAsset(
        package: input.packageName,
        name: 'src/answer.dart',
        linkMode: DynamicLoadingBundled(),
        file: dylibUri,
      ),
    );
  });
}
''');
        writeFile(fileSystem.path.join(pkgDir.path, 'lib', 'src', 'answer.dart'), '''
import 'dart:ffi';

@Native<Int32 Function()>()
external int answer();
''');
        final String scriptPath = fileSystem.path.join(pkgDir.path, 'bin', 'main.dart');
        writeFile(scriptPath, r'''
import 'package:bundled_asset_app/src/answer.dart';

void main() {
  print('answer=${answer()}');
}
''');
        final String packageConfigPath = writeDerivedPackageConfig(
          pkgDir,
          'bundled_asset_app',
          dependencies: const <String>['code_assets', 'hooks'],
        );
        final Directory outDir = tempDir.childDirectory('out')..createSync();
        final String snapshotPath = fileSystem.path.join(outDir.path, 'app.snapshot');

        final ProcessResult buildResult = await processManager.run(<String>[
          dartExe,
          '--verbosity=error',
          '--packages=$flutterToolsPackageConfig',
          buildSnapshotScript,
          '--snapshot=$snapshotPath',
          '--script=$scriptPath',
          '--packages=$packageConfigPath',
          '--dart=$dartExe',
          '--root-package=bundled_asset_app',
          '--no-enable-mirrors',
        ]);
        expect(buildResult, const ProcessResultMatcher());
        expect(fileSystem.file(snapshotPath).existsSync(), isTrue);

        final Directory bundledDir = outDir.childDirectory('flutter_tools_native_assets');
        expect(bundledDir.existsSync(), isTrue);
        final expectedLibName = platform.isMacOS ? 'libanswer.dylib' : 'libanswer.so';
        expect(bundledDir.childFile(expectedLibName).existsSync(), isTrue);

        // Move the output directory to verify relative native asset resolution.
        final Directory movedDir = outDir.renameSync(
          fileSystem.path.join(tempDir.path, 'out_moved'),
        );
        final String movedSnapshotPath = fileSystem.path.join(movedDir.path, 'app.snapshot');
        final ProcessResult runResult = await processManager.run(<String>[
          dartExe,
          movedSnapshotPath,
        ], workingDirectory: tempDir.path);
        expect(runResult, const ProcessResultMatcher());
        expect((runResult.stdout as String).trim(), 'answer=42');
      } finally {
        tryToDelete(tempDir);
      }
    },
    skip: platform.isWindows, // [intended] invokes POSIX `cc` to compile test dylib.
  );
}
