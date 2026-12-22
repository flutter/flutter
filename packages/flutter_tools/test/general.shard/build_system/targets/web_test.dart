// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:file/memory.dart';
import 'package:file_testing/file_testing.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/error_handling_io.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/depfile.dart';
import 'package:flutter_tools/src/build_system/targets/native_assets.dart';
import 'package:flutter_tools/src/build_system/targets/web.dart';
import 'package:flutter_tools/src/convert.dart';
import 'package:flutter_tools/src/web/compile.dart';
import 'package:flutter_tools/src/web/content_hash.dart';
import 'package:flutter_tools/src/web_template.dart';
import 'package:record_use/record_use.dart' as record_use;
import 'package:standard_message_codec/standard_message_codec.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../../src/common.dart';
import '../../../src/fake_process_manager.dart';
import '../../../src/fakes.dart';
import '../../../src/package_config.dart';

const _kEngineRevision = 'abcdefghijklmnopqrstuvwxyz';

/// Minimal valid WebAssembly binary header (`\0asm` magic bytes + version 1).
const _kMinimalWasmHeader = <int>[0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00];

const _kDart2jsLinuxArgs = <String>[
  'Artifact.engineDartBinary.TargetPlatform.web_javascript',
  'compile',
  'js',
  '--platform-binaries=HostArtifact.webPlatformKernelFolder',
  '--invoker=flutter_tool',
];

const _kStandardFlutterWebDefines = <String>[
  '-DFLUTTER_WEB_USE_SKIA=true',
  '-DFLUTTER_WEB_USE_SKWASM=false',
  '-DFLUTTER_WEB_CANVASKIT_URL=https://www.gstatic.com/flutter-canvaskit/abcdefghijklmnopqrstuvwxyz/',
  '--write-resources',
];

const _kDart2WasmLinuxArgs = <String>[
  'Artifact.engineDartBinary.TargetPlatform.web_javascript',
  'compile',
  'wasm',
  '--packages=/.dart_tool/package_config.json',
  '--extra-compiler-option=--platform=HostArtifact.webPlatformKernelFolder/dart2wasm_platform.dill',
];

void main() {
  late Environment environment;
  late FakeProcessManager processManager;
  late FileSystem fs;

  final Platform linux = FakePlatform(environment: <String, String>{});
  final Platform windows = FakePlatform(
    operatingSystem: 'windows',
    environment: <String, String>{},
  );
  final localFileSystem = LocalFileSystem.test(signals: FakeSignals());
  tearDownAll(localFileSystem.dispose);
  final String serviceWorkerStub = localFileSystem
      .directory(
        Artifacts.test(fileSystem: localFileSystem)
            .getArtifactPath(Artifact.flutterToolsFileGenerators),
      )
      .childDirectory('js')
      .childFile('flutter_service_worker.js')
      .readAsStringSync();

  setUp(() {
    final rawFs = MemoryFileSystem.test();
    fs = ErrorHandlingFileSystem(delegate: rawFs, platform: linux);
    final logger = BufferLogger.test();
    fs.currentDirectory.childFile('pubspec.yaml').writeAsStringSync('''
name: foo
''');

    writePackageConfigFiles(
      directory: fs.currentDirectory,
      mainLibName: 'my_app',
      packages: <String, String>{'foo': 'foo/'},
      languageVersions: <String, String>{'foo': '2.7'},
    );
    fs.currentDirectory.childDirectory('bar').createSync();
    processManager = FakeProcessManager.empty();
    fs.file('bin/cache/flutter_web_sdk/flutter_js/flutter.js').createSync(recursive: true);
    fs.file('bin/cache/flutter_web_sdk/flutter_js/flutter.js.map').createSync(recursive: true);
    fs
        .file('engine/src/flutter/txt/third_party/fonts/Roboto-VariableFont_wdth,wght.ttf')
        .createSync(recursive: true);

    environment = Environment.test(
      fs.currentDirectory,
      projectDir: fs.currentDirectory.childDirectory('foo'),
      outputDir: fs.currentDirectory.childDirectory('bar'),
      defines: <String, String>{
        kTargetFile: fs.path.join('foo', 'lib', 'main.dart'),
        kBuildMode: BuildMode.debug.cliName,
      },
      artifacts: Artifacts.test(fileSystem: fs),
      featureFlags: TestFeatureFlags(isRecordUseEnabled: true),
      processManager: processManager,
      logger: logger,
      fileSystem: fs,
    );
    fs
        .directory(environment.artifacts.getHostArtifact(HostArtifact.flutterJsDirectory))
        .childFile('flutter.js')
        .createSync(recursive: true);
    fs
        .directory(environment.artifacts.getHostArtifact(HostArtifact.flutterJsDirectory))
        .childFile('flutter.js.map')
        .createSync(recursive: true);
    fs
        .directory(environment.artifacts.getArtifactPath(Artifact.flutterToolsFileGenerators))
        .childDirectory('js')
        .childFile('flutter_service_worker.js')
      ..createSync(recursive: true)
      ..writeAsStringSync(serviceWorkerStub);
    environment.buildDir.createSync(recursive: true);
  });

  test('WebEntrypointTarget generates an entrypoint with plugins and init platform', () async {
    final File mainFile = fs.file(fs.path.join('foo', 'lib', 'main.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync('void main() {}');
    environment.defines[kTargetFile] = mainFile.path;
    environment.defines[kHasWebPlugins] = 'true';
    await const WebEntrypointTarget().build(environment);

    final String generated = environment.buildDir.childFile('main.dart').readAsStringSync();

    // Plugins
    expect(generated, contains("import 'web_plugin_registrant.dart' as pluginRegistrant;"));
    expect(generated, contains('pluginRegistrant.registerPlugins();'));

    // Import.
    expect(generated, contains("import 'package:foo/main.dart' as entrypoint;"));

    // Main
    expect(generated, contains('ui_web.bootstrapEngine('));
    expect(generated, contains('entrypoint.main as _'));
  });

  test('WebEntrypointTarget declares package_config.json, pubspec.yaml, and plugin dependencies as inputs', () async {
    const target = WebEntrypointTarget();
    expect(
      target.inputs,
      equals(<Source>[
        const Source.pattern(
          '{FLUTTER_ROOT}/packages/flutter_tools/lib/src/build_system/targets/web.dart',
        ),
        const Source.pattern('{WORKSPACE_DIR}/.dart_tool/package_config.json'),
        const Source.pattern('{PROJECT_DIR}/pubspec.yaml'),
        const Source.pattern('{PROJECT_DIR}/.flutter-plugins-dependencies', optional: true),
      ]),
    );
    expect(
      target.outputs,
      equals(<Source>[
        const Source.pattern('{BUILD_DIR}/main.dart'),
        const Source.pattern('{BUILD_DIR}/web_plugin_registrant.dart'),
      ]),
    );
  });

  test('version.json is created after release build', () async {
    environment.defines[kBuildMode] = 'release';
    final Directory webResources = environment.projectDir.childDirectory('web');
    webResources.childFile('index.html').createSync(recursive: true);
    environment.buildDir.childFile('main.dart.js').createSync();
    await WebReleaseBundle(
      <WebCompilerConfig>[const JsCompilerConfig()],
      const NoOpAnalytics(),
      engineRevision: _kEngineRevision,
    ).build(environment);

    expect(environment.outputDir.childFile('version.json'), exists);
  });

  test('override version values', () async {
    environment.defines[kBuildMode] = 'release';
    environment.defines[kBuildName] = '2.0.0';
    environment.defines[kBuildNumber] = '22';
    final Directory webResources = environment.projectDir.childDirectory('web');
    webResources.childFile('index.html').createSync(recursive: true);
    environment.buildDir.childFile('main.dart.js').createSync();
    await WebReleaseBundle(
      <WebCompilerConfig>[const JsCompilerConfig()],
      const NoOpAnalytics(),
      engineRevision: _kEngineRevision,
    ).build(environment);

    final String versionFile = environment.outputDir.childFile('version.json').readAsStringSync();
    expect(versionFile, contains('"version":"2.0.0"'));
    expect(versionFile, contains('"build_number":"22"'));
  });

  test('Base href is created in index.html with given base-href after release build', () async {
    environment.defines[kBuildMode] = 'release';
    environment.defines[kBaseHref] = '/basehreftest/';
    final Directory webResources = environment.projectDir.childDirectory('web');
    webResources.childFile('index.html').createSync(recursive: true);
    webResources.childFile('index.html').writeAsStringSync('''
<!DOCTYPE html><html><base href="$kBaseHrefPlaceholder"><head></head></html>
    ''');
    environment.buildDir.childFile('main.dart.js').createSync();
    await WebTemplatedFiles(
      <Map<String, Object?>>[],
      engineRevision: _kEngineRevision,
    ).build(environment);

    expect(
      environment.outputDir.childFile('index.html').readAsStringSync(),
      contains('/basehreftest/'),
    );
  });

  test(
    'WebTemplatedFiles emits useLocalCanvasKit in flutter_bootstrap.js when environment specifies',
    () async {
      environment.defines[kUseLocalCanvasKitFlag] = 'true';
      final Directory webResources = environment.projectDir.childDirectory('web');
      webResources.childFile('index.html').createSync(recursive: true);
      webResources.childFile('index.html').writeAsStringSync('''
<!DOCTYPE html><html><base href="$kBaseHrefPlaceholder"><head></head></html>
    ''');
      environment.buildDir.childFile('main.dart.js').createSync();
      await WebTemplatedFiles(
        <Map<String, Object?>>[],
        engineRevision: _kEngineRevision,
      ).build(environment);

      expect(
        environment.outputDir.childFile('flutter_bootstrap.js').readAsStringSync(),
        contains('"useLocalCanvasKit":true'),
      );
    },
  );

  test(
    'WebTemplatedFiles generates default _flutter.loader.load() in flutter_bootstrap.js',
    () async {
      final Directory webResources = environment.projectDir.childDirectory('web');
      webResources.childFile('index.html').createSync(recursive: true);
      environment.buildDir.childFile('main.dart.js').createSync();
      await WebTemplatedFiles(
        <Map<String, Object?>>[],
        engineRevision: _kEngineRevision,
      ).build(environment);

      expect(
        environment.outputDir.childFile('flutter_bootstrap.js').readAsStringSync(),
        contains('_flutter.loader.load();'),
      );
    },
  );

  test('null base href does not override existing base href in index.html', () async {
    environment.defines[kBuildMode] = 'release';
    final Directory webResources = environment.projectDir.childDirectory('web');
    webResources.childFile('index.html').createSync(recursive: true);
    webResources.childFile('index.html').writeAsStringSync('''
<!DOCTYPE html><html><head><base href='/basehreftest/'></head></html>
    ''');
    environment.buildDir.childFile('main.dart.js').createSync();
    await WebTemplatedFiles(
      <Map<String, Object?>>[],
      engineRevision: _kEngineRevision,
    ).build(environment);

    expect(
      environment.outputDir.childFile('index.html').readAsStringSync(),
      contains('/basehreftest/'),
    );
  });

  group('--static-assets-url', () {
    test('WebTemplatedFiles replaces placeholder with given value', () async {
      environment.defines[kStaticAssetsUrl] = 'https://static.example.com/example-app/';
      final Directory webResources = environment.projectDir.childDirectory('web');
      webResources.childFile('index.html').createSync(recursive: true);
      webResources.childFile('index.html').writeAsStringSync('''
<!DOCTYPE html><html><body><script>const staticAssetsUrl = "$kStaticAssetsUrlPlaceholder";</script></body></html>
    ''');
      environment.buildDir.childFile('main.dart.js').createSync();
      await WebTemplatedFiles(
        <Map<String, Object?>>[],
        engineRevision: _kEngineRevision,
      ).build(environment);

      expect(
        environment.outputDir.childFile('index.html').readAsStringSync(),
        contains('https://static.example.com/example-app/'),
      );
    });

    test('WebTemplatedFiles replaces placeholder with / when not set', () async {
      final Directory webResources = environment.projectDir.childDirectory('web');
      webResources.childFile('index.html').createSync(recursive: true);
      webResources.childFile('index.html').writeAsStringSync('''
<!DOCTYPE html><html><body><script>const staticAssetsUrl = "$kStaticAssetsUrlPlaceholder";</script></body></html>
    ''');
      environment.buildDir.childFile('main.dart.js').createSync();
      await WebTemplatedFiles(
        <Map<String, Object?>>[],
        engineRevision: _kEngineRevision,
      ).build(environment);

      expect(
        environment.outputDir.childFile('index.html').readAsStringSync(),
        contains('staticAssetsUrl = "/"'),
      );
    });
  });

  group('--web-define', () {
    test('WebTemplatedFiles substitutes web-define variables in index.html', () async {
      environment.defines['${kWebDefinePrefix}VERSION'] = 'v1.2.3';
      environment.defines['${kWebDefinePrefix}API_URL'] = 'https://api.example.com';
      final Directory webResources = environment.projectDir.childDirectory('web');
      webResources.childFile('index.html').createSync(recursive: true);
      webResources.childFile('index.html').writeAsStringSync('''
<!DOCTYPE html><html><head><base href="/"></head><body>
<script>
  const version = '{{VERSION}}';
  const apiUrl = '{{API_URL}}';
</script>
</body></html>
    ''');
      environment.buildDir.childFile('main.dart.js').createSync();
      await WebTemplatedFiles(
        <Map<String, Object?>>[],
        engineRevision: _kEngineRevision,
      ).build(environment);

      final String outputHtml = environment.outputDir.childFile('index.html').readAsStringSync();
      expect(outputHtml, contains("const version = 'v1.2.3'"));
      expect(outputHtml, contains("const apiUrl = 'https://api.example.com'"));
    });

    test('WebTemplatedFiles substitutes web-define variables in flutter_bootstrap.js', () async {
      environment.defines['${kWebDefinePrefix}APP_VERSION'] = 'test-build-42';
      final Directory webResources = environment.projectDir.childDirectory('web');
      webResources.childFile('index.html').createSync(recursive: true);
      webResources.childFile('flutter_bootstrap.js').createSync(recursive: true);
      webResources.childFile('flutter_bootstrap.js').writeAsStringSync('''
const appVersion = '{{APP_VERSION}}';
_flutter.loader.load();
''');
      environment.buildDir.childFile('main.dart.js').createSync();
      await WebTemplatedFiles(
        <Map<String, Object?>>[],
        engineRevision: _kEngineRevision,
      ).build(environment);

      final String outputBootstrap = environment.outputDir
          .childFile('flutter_bootstrap.js')
          .readAsStringSync();
      expect(outputBootstrap, contains("const appVersion = 'test-build-42'"));
    });

    test('WebTemplatedFiles works with no web-define variables', () async {
      final Directory webResources = environment.projectDir.childDirectory('web');
      webResources.childFile('index.html').createSync(recursive: true);
      webResources.childFile('index.html').writeAsStringSync('''
<!DOCTYPE html><html><head><base href="/"></head><body></body></html>
    ''');
      environment.buildDir.childFile('main.dart.js').createSync();
      await WebTemplatedFiles(
        <Map<String, Object?>>[],
        engineRevision: _kEngineRevision,
      ).build(environment);

      expect(
        environment.outputDir.childFile('index.html').readAsStringSync(),
        contains('<base href="/">'),
      );
    });
  });

  test('WebReleaseBundle bundles a local Roboto fallback when CDN assets are disabled', () async {
    environment.defines[kBuildMode] = 'release';
    environment.defines[kUseLocalCanvasKitFlag] = 'true';
    final Directory webResources = environment.projectDir.childDirectory('web');
    webResources.childFile('index.html').createSync(recursive: true);
    environment.buildDir.childFile('main.dart.js').createSync();

    await WebReleaseBundle(
      <WebCompilerConfig>[const JsCompilerConfig()],
      const NoOpAnalytics(),
      engineRevision: _kEngineRevision,
    ).build(environment);

    final Directory assetsDir = environment.outputDir.childDirectory('assets');
    final fontManifest =
        jsonDecode(assetsDir.childFile('FontManifest.json').readAsStringSync()) as List<Object?>;
    expect(
      fontManifest,
      contains(
        equals(<String, Object>{
          'family': 'Roboto',
          'fonts': <Map<String, String>>[
            <String, String>{
              'asset': 'fonts/fallback/Roboto-VariableFont_wdth,wght.ttf',
              'weight': '100 900',
            },
          ],
        }),
      ),
    );
    expect(assetsDir.childFile('fonts/fallback/Roboto-VariableFont_wdth,wght.ttf'), exists);
  });

  test('WebReleaseBundle copies dart2js output and resource files to output directory', () async {
    environment.defines[kBuildMode] = 'release';
    final Directory webResources = environment.projectDir.childDirectory('web');
    webResources.childFile('foo.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync('A');
    environment.buildDir.childFile('main.dart.js').createSync();
    environment.buildDir.childFile('main.dart.js.info.json').createSync();
    environment.buildDir.childFile('main.dart.js.map').createSync();
    environment.buildDir.childFile('main.dart.js_1.part.js').createSync();
    environment.buildDir.childFile('main.dart.js_1.part.js.map').createSync();

    await WebReleaseBundle(
      <WebCompilerConfig>[const JsCompilerConfig(dumpInfo: true)],
      const NoOpAnalytics(),
      engineRevision: _kEngineRevision,
    ).build(environment);

    expect(environment.outputDir.childFile('foo.txt').readAsStringSync(), 'A');
    expect(environment.outputDir.childFile('main.dart.js').existsSync(), true);
    expect(environment.outputDir.childFile('main.dart.js.info.json').existsSync(), true);
    expect(environment.outputDir.childFile('main.dart.js.map').existsSync(), true);
    expect(environment.outputDir.childFile('main.dart.js_1.part.js').existsSync(), true);
    expect(environment.outputDir.childFile('main.dart.js_1.part.js.map').existsSync(), true);
    expect(
      environment.outputDir
          .childDirectory('assets')
          .childFile('AssetManifest.bin.json')
          .existsSync(),
      true,
    );

    // Update to arbitrary resource file triggers rebuild.
    webResources.childFile('foo.txt').writeAsStringSync('B');

    await WebReleaseBundle(
      <WebCompilerConfig>[const JsCompilerConfig()],
      const NoOpAnalytics(),
      engineRevision: _kEngineRevision,
    ).build(environment);

    expect(environment.outputDir.childFile('foo.txt').readAsStringSync(), 'B');
  });

  test('WebReleaseBundle rejects web resources that overwrite generated manifests', () async {
    environment.defines[kBuildMode] = 'release';
    final Directory webResources = environment.projectDir.childDirectory('web');
    webResources.childFile('assets/AssetManifest.bin.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('from web');
    environment.buildDir.childFile('main.dart.js').createSync();
    environment.buildDir.childFile('main.dart.js.info.json').createSync();
    environment.buildDir.childFile('main.dart.js.map').createSync();

    await expectLater(
      WebReleaseBundle(
        <WebCompilerConfig>[const JsCompilerConfig()],
        const NoOpAnalytics(),
        engineRevision: _kEngineRevision,
      ).build(environment),
      throwsToolExit(message: 'web/assets/AssetManifest.bin.json -> assets/AssetManifest.bin.json'),
    );
  });

  test('WebReleaseBundle case-insensitive collision check is scoped to Windows/macOS', () async {
    // Distinct casing is allowed on case-sensitive Linux.
    environment.defines[kBuildMode] = 'release';
    final Directory webResources = environment.projectDir.childDirectory('web');
    webResources.childFile('assets/assetmanifest.bin.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('from web');
    environment.buildDir.childFile('main.dart.js').createSync();
    environment.buildDir.childFile('main.dart.js.info.json').createSync();
    environment.buildDir.childFile('main.dart.js.map').createSync();

    await WebReleaseBundle(
      <WebCompilerConfig>[const JsCompilerConfig()],
      const NoOpAnalytics(),
      engineRevision: _kEngineRevision,
    ).build(environment);

    expect(
      environment.outputDir.childFile('assets/assetmanifest.bin.json').readAsStringSync(),
      'from web',
    );
    expect(environment.outputDir.childFile('assets/AssetManifest.bin.json'), exists);

    // Case-only collision is rejected on Windows with native path separators.
    final FileSystem winFs = ErrorHandlingFileSystem(
      delegate: MemoryFileSystem.test(style: FileSystemStyle.windows),
      platform: windows,
    );
    winFs.currentDirectory.childFile('pubspec.yaml').writeAsStringSync('name: foo\n');
    writePackageConfigFiles(
      directory: winFs.currentDirectory,
      mainLibName: 'my_app',
      packages: <String, String>{'foo': 'foo/'},
      languageVersions: <String, String>{'foo': '2.7'},
    );
    final winEnvironment = Environment.test(
      winFs.currentDirectory,
      outputDir: winFs.currentDirectory.childDirectory('build'),
      defines: <String, String>{kTargetFile: 'lib/main.dart', kBuildMode: 'release'},
      artifacts: Artifacts.test(fileSystem: winFs),
      featureFlags: environment.featureFlags,
      processManager: FakeProcessManager.empty(),
      logger: BufferLogger.test(),
      fileSystem: winFs,
      platform: windows,
    );
    winEnvironment.projectDir.childDirectory('web').childFile(r'assets\assetmanifest.bin.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('from web');
    winEnvironment.buildDir.createSync(recursive: true);
    winEnvironment.buildDir.childFile('main.dart.js').createSync();
    winEnvironment.buildDir.childFile('main.dart.js.info.json').createSync();
    winEnvironment.buildDir.childFile('main.dart.js.map').createSync();

    await expectLater(
      WebReleaseBundle(
        <WebCompilerConfig>[const JsCompilerConfig()],
        const NoOpAnalytics(),
        engineRevision: _kEngineRevision,
      ).build(winEnvironment),
      throwsToolExit(
        message: r'web\assets\assetmanifest.bin.json -> assets\AssetManifest.bin.json',
      ),
    );
  });

  test(
    'WebReleaseBundle reports all pubspec asset collisions sorted and leaves no partial outputs',
    () async {
      environment.defines[kBuildMode] = 'release';
      environment.projectDir.childFile('pubspec.yaml').writeAsStringSync('''
name: foo
flutter:
  assets:
    - logo.png
    - banner.png
''');
      for (final name in <String>['logo.png', 'banner.png']) {
        environment.projectDir.childFile(name)
          ..createSync(recursive: true)
          ..writeAsStringSync('asset-bytes');
        environment.projectDir.childDirectory('web').childFile('assets/$name')
          ..createSync(recursive: true)
          ..writeAsStringSync('from web');
      }
      // Sorts before colliding files; must not be copied before throwing.
      environment.projectDir.childDirectory('web').childFile('assets/a_unrelated.png')
        ..createSync(recursive: true)
        ..writeAsStringSync('from web');
      environment.buildDir.childFile('main.dart.js').createSync();
      environment.buildDir.childFile('main.dart.js.info.json').createSync();
      environment.buildDir.childFile('main.dart.js.map').createSync();

      await expectToolExitLater(
        WebReleaseBundle(
          <WebCompilerConfig>[const JsCompilerConfig()],
          const NoOpAnalytics(),
          engineRevision: _kEngineRevision,
        ).build(environment),
        contains(
          '  web/assets/banner.png -> assets/banner.png\n'
          '  web/assets/logo.png -> assets/logo.png',
        ),
      );
      expect(environment.outputDir.childFile('assets/a_unrelated.png'), isNot(exists));
      expect(environment.buildDir.childFile('web_resources.d'), isNot(exists));
    },
  );

  test('WebReleaseBundle copies non-colliding files under web/assets/', () async {
    environment.defines[kBuildMode] = 'release';
    environment.projectDir.childFile('pubspec.yaml').writeAsStringSync('''
name: foo
flutter:
  assets:
    - assets/logo.png
''');
    environment.projectDir.childFile('assets/logo.png')
      ..createSync(recursive: true)
      ..writeAsStringSync('flutter-asset');
    final Directory webResources = environment.projectDir.childDirectory('web');
    webResources.childFile('assets/logo.png')
      ..createSync(recursive: true)
      ..writeAsStringSync('web-logo');
    webResources.childFile('assets/splash.png')
      ..createSync(recursive: true)
      ..writeAsStringSync('web-splash');
    environment.buildDir.childFile('main.dart.js').createSync();
    environment.buildDir.childFile('main.dart.js.info.json').createSync();
    environment.buildDir.childFile('main.dart.js.map').createSync();

    await WebReleaseBundle(
      <WebCompilerConfig>[const JsCompilerConfig()],
      const NoOpAnalytics(),
      engineRevision: _kEngineRevision,
    ).build(environment);

    expect(
      environment.outputDir.childFile('assets/assets/logo.png').readAsStringSync(),
      'flutter-asset',
    );
    expect(environment.outputDir.childFile('assets/logo.png').readAsStringSync(), 'web-logo');
    expect(environment.outputDir.childFile('assets/splash.png').readAsStringSync(), 'web-splash');
  });

  test(
    'WebReleaseBundle checks collisions against post-hash paths with --web-content-hash',
    () async {
      environment.defines[kBuildMode] = 'release';
      environment.outputDir.childFile('flutter_bootstrap.js')
        ..createSync(recursive: true)
        ..writeAsStringSync('_flutter.buildConfig = {"assetManifest":"placeholder"};\n');
      environment.projectDir.childFile('pubspec.yaml').writeAsStringSync('''
name: foo
flutter:
  assets:
    - logo.png
''');
      environment.projectDir.childFile('logo.png')
        ..createSync(recursive: true)
        ..writeAsStringSync('logo-bytes');
      final Directory webResources = environment.projectDir.childDirectory('web');
      // Pre-hash name does not collide on disk once hashWebAssets renames logo.png.
      webResources.childFile('assets/logo.png')
        ..createSync(recursive: true)
        ..writeAsStringSync('from web');
      environment.buildDir.childFile('main.dart.js').createSync();
      environment.buildDir.childFile('main.dart.js.map').createSync();

      await WebReleaseBundle(
        <WebCompilerConfig>[const JsCompilerConfig(webContentHash: true)],
        const NoOpAnalytics(),
        engineRevision: _kEngineRevision,
      ).build(environment);

      expect(environment.outputDir.childFile('assets/logo.png').readAsStringSync(), 'from web');

      // A web/ file matching the actual hashed filename is rejected before copying.
      final String hashedBasename = computeHashedBasename(
        'logo.png',
        computeShortContentHash(utf8.encode('logo-bytes')),
        fs,
      );
      webResources.childFile('assets/a_unrelated.png')
        ..createSync(recursive: true)
        ..writeAsStringSync('from web');
      webResources.childFile('assets/$hashedBasename')
        ..createSync(recursive: true)
        ..writeAsStringSync('from web');
      environment.outputDir.childFile('flutter_bootstrap.js')
        ..createSync(recursive: true)
        ..writeAsStringSync('_flutter.buildConfig = {"assetManifest":"placeholder"};\n');

      await expectLater(
        WebReleaseBundle(
          <WebCompilerConfig>[const JsCompilerConfig(webContentHash: true)],
          const NoOpAnalytics(),
          engineRevision: _kEngineRevision,
        ).build(environment),
        throwsToolExit(message: 'web/assets/$hashedBasename -> assets/$hashedBasename'),
      );
      expect(environment.outputDir.childFile('assets/a_unrelated.png'), isNot(exists));
    },
  );

  test('WebReleaseBundle rejects web/flutter_build/ under --web-content-hash and allows it in plain builds', () async {
    environment.defines[kBuildMode] = 'release';
    environment.projectDir.childDirectory('web').childFile('flutter_build/custom.js')
      ..createSync(recursive: true)
      ..writeAsStringSync('console.log("custom");');
    environment.projectDir.childDirectory('web').childFile('a_unrelated.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync('unrelated');
    environment.buildDir.childFile('main.dart.js')
      ..createSync(recursive: true)
      ..writeAsStringSync('console.log("app");');
    environment.outputDir.childFile('flutter_bootstrap.js')
      ..createSync(recursive: true)
      ..writeAsStringSync('_flutter.buildConfig = {"builds":[]};\n');

    // Plain builds allow web/flutter_build/ files.
    await WebReleaseBundle(
      <WebCompilerConfig>[const JsCompilerConfig(sourceMaps: false)],
      const NoOpAnalytics(),
      engineRevision: _kEngineRevision,
    ).build(environment);
    expect(
      environment.outputDir.childFile('flutter_build/custom.js').readAsStringSync(),
      'console.log("custom");',
    );
    expect(environment.outputDir.childFile('a_unrelated.txt'), exists);

    // Clear web_resources.d and unrelated output so we can verify atomic rejection.
    environment.outputDir.childFile('a_unrelated.txt').deleteSync();
    environment.buildDir.childFile('web_resources.d').deleteSync();
    environment.outputDir.childFile('flutter_bootstrap.js')
      ..createSync(recursive: true)
      ..writeAsStringSync('_flutter.buildConfig = {"builds":[]};\n');

    // Under --web-content-hash, web/flutter_build/ is rejected before copying any web/ files.
    await expectToolExitLater(
      WebReleaseBundle(
        <WebCompilerConfig>[const JsCompilerConfig(webContentHash: true, sourceMaps: false)],
        const NoOpAnalytics(),
        engineRevision: _kEngineRevision,
      ).build(environment),
      allOf(contains('web/flutter_build/'), contains('  web/flutter_build/custom.js')),
    );
    expect(environment.outputDir.childFile('a_unrelated.txt'), isNot(exists));
    expect(environment.buildDir.childFile('web_resources.d'), isNot(exists));

    // Case-insensitive match rejects web/Flutter_Build/ on Windows.
    final FileSystem winFs = ErrorHandlingFileSystem(
      delegate: MemoryFileSystem.test(style: FileSystemStyle.windows),
      platform: windows,
    );
    winFs.currentDirectory.childFile('pubspec.yaml').writeAsStringSync('name: foo\n');
    writePackageConfigFiles(
      directory: winFs.currentDirectory,
      mainLibName: 'my_app',
      packages: <String, String>{'foo': 'foo/'},
      languageVersions: <String, String>{'foo': '2.7'},
    );
    final winEnvironment = Environment.test(
      winFs.currentDirectory,
      outputDir: winFs.currentDirectory.childDirectory('build'),
      defines: <String, String>{kTargetFile: 'lib/main.dart', kBuildMode: 'release'},
      artifacts: Artifacts.test(fileSystem: winFs),
      featureFlags: environment.featureFlags,
      processManager: FakeProcessManager.empty(),
      logger: BufferLogger.test(),
      fileSystem: winFs,
      platform: windows,
    );
    winEnvironment.projectDir.childDirectory('web').childFile(r'Flutter_Build\custom.js')
      ..createSync(recursive: true)
      ..writeAsStringSync('custom');
    winEnvironment.buildDir.createSync(recursive: true);
    winEnvironment.buildDir.childFile('main.dart.js')
      ..createSync()
      ..writeAsStringSync('app');
    winEnvironment.outputDir.childFile('flutter_bootstrap.js')
      ..createSync(recursive: true)
      ..writeAsStringSync('_flutter.buildConfig = {"builds":[]};\n');

    await expectToolExitLater(
      WebReleaseBundle(
        <WebCompilerConfig>[const JsCompilerConfig(webContentHash: true, sourceMaps: false)],
        const NoOpAnalytics(),
        engineRevision: _kEngineRevision,
      ).build(winEnvironment),
      contains(r'web\Flutter_Build\custom.js'),
    );
  });

  test('WebReleaseBundle copies over output files when they change', () async {
    final Directory webResources = environment.projectDir.childDirectory('web');
    webResources.childFile('foo.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync('A');

    environment.buildDir.childFile('main.dart.wasm')
      ..createSync()
      ..writeAsStringSync('old wasm');
    environment.buildDir.childFile('main.dart.mjs')
      ..createSync()
      ..writeAsStringSync('old mjs');
    await WebReleaseBundle(
      <WebCompilerConfig>[const WasmCompilerConfig()],
      const NoOpAnalytics(),
      engineRevision: _kEngineRevision,
    ).build(environment);
    expect(environment.outputDir.childFile('main.dart.wasm').readAsStringSync(), 'old wasm');
    expect(environment.outputDir.childFile('main.dart.mjs').readAsStringSync(), 'old mjs');

    environment.buildDir.childFile('main.dart.wasm')
      ..createSync()
      ..writeAsStringSync('new wasm');
    environment.buildDir.childFile('main.dart.mjs')
      ..createSync()
      ..writeAsStringSync('new mjs');

    await WebReleaseBundle(
      <WebCompilerConfig>[const WasmCompilerConfig()],
      const NoOpAnalytics(),
      engineRevision: _kEngineRevision,
    ).build(environment);

    expect(environment.outputDir.childFile('main.dart.wasm').readAsStringSync(), 'new wasm');
    expect(environment.outputDir.childFile('main.dart.mjs').readAsStringSync(), 'new mjs');
  });

  test('WebEntrypointTarget generates an entrypoint for a file outside of main', () async {
    final File mainFile = fs.file(fs.path.join('other', 'lib', 'main.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync('void main() {}');
    environment.defines[kTargetFile] = mainFile.path;
    await const WebEntrypointTarget().build(environment);

    final String generated = environment.buildDir.childFile('main.dart').readAsStringSync();

    // Import.
    expect(generated, contains("import 'file:///other/lib/main.dart' as entrypoint;"));
  });

  test('WebEntrypointTarget generates a plugin registrant for a file outside of main', () async {
    final File mainFile = fs.file(fs.path.join('other', 'lib', 'main.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync('void main() {}');
    environment.defines[kTargetFile] = mainFile.path;
    environment.defines[kHasWebPlugins] = 'true';
    await const WebEntrypointTarget().build(environment);

    final String generated = environment.buildDir.childFile('main.dart').readAsStringSync();

    // Import.
    expect(generated, contains("import 'file:///other/lib/main.dart' as entrypoint;"));
    expect(generated, contains("import 'web_plugin_registrant.dart' as pluginRegistrant;"));
  });

  test(
    'WebEntrypointTarget generates an entrypoint with plugins and init platform on windows',
    () async {
      final rawWindowsFs = MemoryFileSystem.test(style: FileSystemStyle.windows);
      fs = ErrorHandlingFileSystem(delegate: rawWindowsFs, platform: windows);
      fs.currentDirectory.childFile('pubspec.yaml').writeAsStringSync('name: foo\n');
      writePackageConfigFiles(
        directory: fs.currentDirectory,
        mainLibName: 'my_app',
        packages: <String, String>{'foo': 'foo/'},
        languageVersions: <String, String>{'foo': '2.7'},
      );
      final File mainFile = fs.file(fs.path.join('foo', 'lib', 'main.dart'))
        ..createSync(recursive: true)
        ..writeAsStringSync('void main() {}');
      final windowsEnvironment = Environment.test(
        fs.currentDirectory,
        projectDir: fs.currentDirectory.childDirectory('foo'),
        outputDir: fs.currentDirectory.childDirectory('bar'),
        defines: <String, String>{
          kTargetFile: mainFile.path,
          kBuildMode: BuildMode.debug.cliName,
          kHasWebPlugins: 'true',
        },
        artifacts: Artifacts.test(fileSystem: fs),
        featureFlags: TestFeatureFlags(isRecordUseEnabled: true),
        processManager: processManager,
        logger: BufferLogger.test(),
        fileSystem: fs,
      );
      windowsEnvironment.buildDir.createSync(recursive: true);

      await const WebEntrypointTarget().build(windowsEnvironment);

      final String generated = windowsEnvironment.buildDir
          .childFile('main.dart')
          .readAsStringSync();

      // Plugins
      expect(generated, contains("import 'web_plugin_registrant.dart' as pluginRegistrant;"));
      expect(generated, contains('pluginRegistrant.registerPlugins();'));

      // Import.
      expect(generated, contains("import 'package:foo/main.dart' as entrypoint;"));

      // Main
      expect(generated, contains('ui_web.bootstrapEngine('));
      expect(generated, contains('entrypoint.main as _'));
    },
  );

  test('WebEntrypointTarget generates an entrypoint without plugins and init platform', () async {
    final File mainFile = fs.file(fs.path.join('foo', 'lib', 'main.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync('void main() {}');
    environment.defines[kTargetFile] = mainFile.path;
    environment.defines[kHasWebPlugins] = 'false';
    await const WebEntrypointTarget().build(environment);

    final String generated = environment.buildDir.childFile('main.dart').readAsStringSync();

    // Plugins (the generated file is a noop)
    expect(generated, contains("import 'web_plugin_registrant.dart' as pluginRegistrant;"));
    expect(generated, contains('pluginRegistrant.registerPlugins();'));

    // Import.
    expect(generated, contains("import 'package:foo/main.dart' as entrypoint;"));

    // Main
    expect(generated, contains('ui_web.bootstrapEngine('));
    expect(generated, contains('entrypoint.main as _'));
  });

  test('WebEntrypointTarget generates an entrypoint with a language version', () async {
    final File mainFile = fs.file(fs.path.join('foo', 'lib', 'main.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync('// @dart=2.8\nvoid main() {}');
    environment.defines[kTargetFile] = mainFile.path;
    await const WebEntrypointTarget().build(environment);

    final String generated = environment.buildDir.childFile('main.dart').readAsStringSync();

    // Language version
    expect(generated, contains('// @dart=2.8'));
  });

  test(
    'WebEntrypointTarget generates an entrypoint with a language version from a package config',

    () async {
      final File mainFile = fs.file(fs.path.join('foo', 'lib', 'main.dart'))
        ..createSync(recursive: true)
        ..writeAsStringSync('void main() {}');
      fs.file(fs.path.join('pubspec.yaml')).writeAsStringSync('name: foo\n');
      environment.defines[kTargetFile] = mainFile.path;
      await const WebEntrypointTarget().build(environment);

      final String generated = environment.buildDir.childFile('main.dart').readAsStringSync();

      // Language version
      expect(generated, contains('// @dart=2.7'));
    },
  );

  test(
    'WebEntrypointTarget generates an entrypoint without plugins and without init platform',

    () async {
      final File mainFile = fs.file(fs.path.join('foo', 'lib', 'main.dart'))
        ..createSync(recursive: true)
        ..writeAsStringSync('void main() {}');
      environment.defines[kTargetFile] = mainFile.path;
      environment.defines[kHasWebPlugins] = 'false';
      await const WebEntrypointTarget().build(environment);

      final String generated = environment.buildDir.childFile('main.dart').readAsStringSync();

      // Plugins
      expect(generated, contains("import 'web_plugin_registrant.dart' as pluginRegistrant;"));
      expect(generated, contains('pluginRegistrant.registerPlugins();'));

      // Import.
      expect(generated, contains("import 'package:foo/main.dart' as entrypoint;"));

      // Main
      expect(generated, contains('ui_web.bootstrapEngine('));
      expect(generated, contains('entrypoint.main as _'));
    },
  );

  test('Dart2JSTarget calls dart2js with expected args with csp', () async {
    environment.defines[kBuildMode] = 'profile';
    final common = <String>[
      ..._kDart2jsLinuxArgs,
      '-Ddart.vm.profile=true',
      ..._kStandardFlutterWebDefines,
      '--no-source-maps',
      '-O4',
      '--no-minify',
      '--csp',
      '-o',
    ];
    processManager.addCommand(
      FakeCommand(
        command: <String>[
          ...common,
          environment.buildDir.childFile('app.dill').absolute.path,
          '--packages=/.dart_tool/package_config.json',
          '--cfe-only',
          environment.buildDir.childFile('main.dart').absolute.path,
        ],
      ),
    );
    processManager.addCommand(
      FakeCommand(
        command: <String>[
          ...common,
          environment.buildDir.childFile('main.dart.js').absolute.path,
          environment.buildDir.childFile('app.dill').absolute.path,
        ],
      ),
    );

    await Dart2JSTarget(
      const JsCompilerConfig(csp: true, sourceMaps: false),
      engineRevision: _kEngineRevision,
    ).build(environment);
  });

  test('Dart2JSTarget calls dart2js with expected args with minify false', () async {
    environment.defines[kBuildMode] = 'release';
    final common = <String>[
      ..._kDart2jsLinuxArgs,
      '-Ddart.vm.product=true',
      ..._kStandardFlutterWebDefines,
      '-O4',
      '--no-minify',
      '-o',
    ];
    processManager.addCommand(
      FakeCommand(
        command: <String>[
          ...common,
          environment.buildDir.childFile('app.dill').absolute.path,
          '--packages=/.dart_tool/package_config.json',
          '--cfe-only',
          environment.buildDir.childFile('main.dart').absolute.path,
        ],
      ),
    );
    processManager.addCommand(
      FakeCommand(
        command: <String>[
          ...common,
          environment.buildDir.childFile('main.dart.js').absolute.path,
          environment.buildDir.childFile('app.dill').absolute.path,
        ],
      ),
    );

    await Dart2JSTarget(
      const JsCompilerConfig(minify: false),
      engineRevision: _kEngineRevision,
    ).build(environment);
  });

  List<String> dart2jsCfeCommand(List<String> common) => <String>[
    ...common,
    environment.buildDir.childFile('app.dill').absolute.path,
    '--packages=/.dart_tool/package_config.json',
    '--cfe-only',
    environment.buildDir.childFile('main.dart').absolute.path,
  ];

  List<String> dart2jsCompileCommand(List<String> common) => <String>[
    ...common,
    environment.buildDir.childFile('main.dart.js').absolute.path,
    environment.buildDir.childFile('app.dill').absolute.path,
  ];

  const releaseDeprecatedJsInteropDisabledArgs = <String>[
    ..._kDart2jsLinuxArgs,
    '-Ddart.vm.product=true',
    ..._kStandardFlutterWebDefines,
    '-O4',
    '--minify',
    '--no-deprecated-js-interop',
    '-o',
  ];

  test('Dart2JSTarget passes --no-deprecated-js-interop to both dart2js phases', () async {
    environment.defines[kBuildMode] = 'release';
    processManager.addCommands(<FakeCommand>[
      FakeCommand(command: dart2jsCfeCommand(releaseDeprecatedJsInteropDisabledArgs)),
      FakeCommand(command: dart2jsCompileCommand(releaseDeprecatedJsInteropDisabledArgs)),
    ]);

    await Dart2JSTarget(
      const JsCompilerConfig(deprecatedJsInterop: false),
      engineRevision: _kEngineRevision,
    ).build(environment);

    expect(processManager, hasNoRemainingExpectations);
  });

  test('Dart2JSTarget prints dart2js output to stderr when compilation fails', () async {
    environment.defines[kBuildMode] = 'release';
    const diagnostics =
        'web/main.dart:1:8:\n'
        "Error: Import of deprecated JS interop library 'dart:html' is not "
        'allowed.\n'
        "import 'dart:html';\n"
        '       ^\n'
        'Deprecated JS interop libraries are imported through:\n'
        '  main library\n'
        '  └── package:foo/main.dart\n'
        '      └── dart:html\n'
        'Error: Compilation failed.\n';
    processManager.addCommand(
      FakeCommand(
        command: dart2jsCfeCommand(releaseDeprecatedJsInteropDisabledArgs),
        // The import tree uses non-ASCII characters, so the output must be
        // decoded as UTF-8 rather than the system encoding.
        encoding: utf8,
        exitCode: 1,
        stdout: diagnostics,
        stderr: 'Unhandled dart2js issue\n',
      ),
    );

    await expectLater(
      Dart2JSTarget(
        const JsCompilerConfig(deprecatedJsInterop: false),
        engineRevision: _kEngineRevision,
      ).build(environment),
      throwsToolExit(message: 'Failed to compile application for the Web.'),
    );

    final logger = environment.logger as BufferLogger;
    expect(logger.statusText, isEmpty);
    expect(logger.errorText, '${diagnostics}Unhandled dart2js issue\n');
    // The second dart2js phase must not run after the first one fails.
    expect(processManager, hasNoRemainingExpectations);
  });

  test('Dart2JSTarget ignores frontend server starter path option when calling dart2js', () async {
    environment.defines[kBuildMode] = 'profile';
    environment.defines[kFrontendServerStarterPath] = 'path/to/frontend_server_starter.dart';
    final common = <String>[
      ..._kDart2jsLinuxArgs,
      '-Ddart.vm.profile=true',
      ..._kStandardFlutterWebDefines,
      '--no-source-maps',
      '-O4',
      '--no-minify',
      '-o',
    ];
    processManager.addCommand(
      FakeCommand(
        command: <String>[
          ...common,
          environment.buildDir.childFile('app.dill').absolute.path,
          '--packages=/.dart_tool/package_config.json',
          '--cfe-only',
          environment.buildDir.childFile('main.dart').absolute.path,
        ],
      ),
    );
    processManager.addCommand(
      FakeCommand(
        command: <String>[
          ...common,
          environment.buildDir.childFile('main.dart.js').absolute.path,
          environment.buildDir.childFile('app.dill').absolute.path,
        ],
      ),
    );

    await Dart2JSTarget(
      const JsCompilerConfig(sourceMaps: false),
      engineRevision: _kEngineRevision,
    ).build(environment);
  });

  test('Dart2JSTarget calls dart2js with expected args with enabled experiment', () async {
    environment.defines[kBuildMode] = 'profile';
    environment.defines[kExtraFrontEndOptions] = '--enable-experiment=non-nullable';
    final common = <String>[
      ..._kDart2jsLinuxArgs,
      '--enable-experiment=non-nullable',
      '-Ddart.vm.profile=true',
      ..._kStandardFlutterWebDefines,
      '--no-source-maps',
      '-O4',
      '--no-minify',
      '-o',
    ];
    processManager.addCommand(
      FakeCommand(
        command: <String>[
          ...common,
          environment.buildDir.childFile('app.dill').absolute.path,
          '--packages=/.dart_tool/package_config.json',
          '--cfe-only',
          environment.buildDir.childFile('main.dart').absolute.path,
        ],
      ),
    );
    processManager.addCommand(
      FakeCommand(
        command: <String>[
          ...common,
          environment.buildDir.childFile('main.dart.js').absolute.path,
          environment.buildDir.childFile('app.dill').absolute.path,
        ],
      ),
    );

    await Dart2JSTarget(
      const JsCompilerConfig(sourceMaps: false),
      engineRevision: _kEngineRevision,
    ).build(environment);
  });

  test('Dart2JSTarget calls dart2js with expected args in profile mode', () async {
    environment.defines[kBuildMode] = 'profile';
    final common = <String>[
      ..._kDart2jsLinuxArgs,
      '-Ddart.vm.profile=true',
      ..._kStandardFlutterWebDefines,
      '--no-source-maps',
      '-O4',
      '--no-minify',
      '-o',
    ];
    processManager.addCommand(
      FakeCommand(
        command: <String>[
          ...common,
          environment.buildDir.childFile('app.dill').absolute.path,
          '--packages=/.dart_tool/package_config.json',
          '--cfe-only',
          environment.buildDir.childFile('main.dart').absolute.path,
        ],
      ),
    );
    processManager.addCommand(
      FakeCommand(
        command: <String>[
          ...common,
          environment.buildDir.childFile('main.dart.js').absolute.path,
          environment.buildDir.childFile('app.dill').absolute.path,
        ],
      ),
    );

    await Dart2JSTarget(
      const JsCompilerConfig(sourceMaps: false),
      engineRevision: _kEngineRevision,
    ).build(environment);
  });

  test('Dart2JSTarget calls dart2js with expected args in release mode', () async {
    environment.defines[kBuildMode] = 'release';
    final common = <String>[
      ..._kDart2jsLinuxArgs,
      '-Ddart.vm.product=true',
      ..._kStandardFlutterWebDefines,
      '--no-source-maps',
      '-O4',
      '--minify',
      '-o',
    ];
    processManager.addCommand(
      FakeCommand(
        command: <String>[
          ...common,
          environment.buildDir.childFile('app.dill').absolute.path,
          '--packages=/.dart_tool/package_config.json',
          '--cfe-only',
          environment.buildDir.childFile('main.dart').absolute.path,
        ],
      ),
    );
    processManager.addCommand(
      FakeCommand(
        command: <String>[
          ...common,
          environment.buildDir.childFile('main.dart.js').absolute.path,
          environment.buildDir.childFile('app.dill').absolute.path,
        ],
      ),
    );

    await Dart2JSTarget(
      const JsCompilerConfig(sourceMaps: false),
      engineRevision: _kEngineRevision,
    ).build(environment);
  });

  test(
    'Dart2JSTarget calls dart2js with expected args in release mode with native null assertions',
    () async {
      environment.defines[kBuildMode] = 'release';
      final common = <String>[
        ..._kDart2jsLinuxArgs,
        '-Ddart.vm.product=true',
        ..._kStandardFlutterWebDefines,
        '--native-null-assertions',
        '--no-source-maps',
        '-O4',
        '--minify',
        '-o',
      ];
      processManager.addCommand(
        FakeCommand(
          command: <String>[
            ...common,
            environment.buildDir.childFile('app.dill').absolute.path,
            '--packages=/.dart_tool/package_config.json',
            '--cfe-only',
            environment.buildDir.childFile('main.dart').absolute.path,
          ],
        ),
      );
      processManager.addCommand(
        FakeCommand(
          command: <String>[
            ...common,
            environment.buildDir.childFile('main.dart.js').absolute.path,
            environment.buildDir.childFile('app.dill').absolute.path,
          ],
        ),
      );

      await Dart2JSTarget(
        const JsCompilerConfig(nativeNullAssertions: true, sourceMaps: false),
        engineRevision: _kEngineRevision,
      ).build(environment);
    },
  );

  test(
    'Dart2JSTarget calls dart2js with expected args in release with dart2js optimization override',
    () async {
      environment.defines[kBuildMode] = 'release';
      final common = <String>[
        ..._kDart2jsLinuxArgs,
        '-Ddart.vm.product=true',
        ..._kStandardFlutterWebDefines,
        '--no-source-maps',
        '-O3',
        '--minify',
        '-o',
      ];
      processManager.addCommand(
        FakeCommand(
          command: <String>[
            ...common,
            environment.buildDir.childFile('app.dill').absolute.path,
            '--packages=/.dart_tool/package_config.json',
            '--cfe-only',
            environment.buildDir.childFile('main.dart').absolute.path,
          ],
        ),
      );
      processManager.addCommand(
        FakeCommand(
          command: <String>[
            ...common,
            environment.buildDir.childFile('main.dart.js').absolute.path,
            environment.buildDir.childFile('app.dill').absolute.path,
          ],
        ),
      );

      await Dart2JSTarget(
        const JsCompilerConfig(optimizationLevel: 3, sourceMaps: false),
        engineRevision: _kEngineRevision,
      ).build(environment);
    },
  );

  test('Dart2JSTarget produces expected depfile', () async {
    environment.defines[kBuildMode] = 'release';
    final common = <String>[
      ..._kDart2jsLinuxArgs,
      '-Ddart.vm.product=true',
      ..._kStandardFlutterWebDefines,
      '--no-source-maps',
      '-O4',
      '--minify',
      '-o',
    ];
    processManager.addCommand(
      FakeCommand(
        command: <String>[
          ...common,
          environment.buildDir.childFile('app.dill').absolute.path,
          '--packages=/.dart_tool/package_config.json',
          '--cfe-only',
          environment.buildDir.childFile('main.dart').absolute.path,
        ],
        onRun: (_) {
          environment.buildDir.childFile('app.dill.deps').writeAsStringSync('file:///a.dart');
        },
      ),
    );
    processManager.addCommand(
      FakeCommand(
        command: <String>[
          ...common,
          environment.buildDir.childFile('main.dart.js').absolute.path,
          environment.buildDir.childFile('app.dill').absolute.path,
        ],
      ),
    );

    await Dart2JSTarget(
      const JsCompilerConfig(sourceMaps: false),
      engineRevision: _kEngineRevision,
    ).build(environment);

    expect(environment.buildDir.childFile('dart2js.d'), exists);
    final Depfile depfile = environment.depFileService.parse(
      environment.buildDir.childFile('dart2js.d'),
    );

    expect(depfile.inputs.single.path, fs.path.absolute('a.dart'));
    expect(
      depfile.outputs.single.path,
      environment.buildDir.childFile('main.dart.js').absolute.path,
    );
  });

  test('Dart2JSTarget calls dart2js with Dart defines in release mode', () async {
    environment.defines[kBuildMode] = 'release';
    environment.defines[kDartDefines] = encodeDartDefines(<String>['FOO=bar', 'BAZ=qux']);
    final common = <String>[
      ..._kDart2jsLinuxArgs,
      '-Ddart.vm.product=true',
      '-DFOO=bar',
      '-DBAZ=qux',
      ..._kStandardFlutterWebDefines,
      '--no-source-maps',
      '-O4',
      '--minify',
      '-o',
    ];
    processManager.addCommand(
      FakeCommand(
        command: <String>[
          ...common,
          environment.buildDir.childFile('app.dill').absolute.path,
          '--packages=/.dart_tool/package_config.json',
          '--cfe-only',
          environment.buildDir.childFile('main.dart').absolute.path,
        ],
      ),
    );
    processManager.addCommand(
      FakeCommand(
        command: <String>[
          ...common,
          environment.buildDir.childFile('main.dart.js').absolute.path,
          environment.buildDir.childFile('app.dill').absolute.path,
        ],
      ),
    );

    await Dart2JSTarget(
      const JsCompilerConfig(sourceMaps: false),
      engineRevision: _kEngineRevision,
    ).build(environment);
  });

  test('Dart2JSTarget can enable source maps', () async {
    environment.defines[kBuildMode] = 'release';
    environment.defines[WebCompilerConfig.kSourceMapsEnabled] = 'true';
    final common = <String>[
      ..._kDart2jsLinuxArgs,
      '-Ddart.vm.product=true',
      ..._kStandardFlutterWebDefines,
      '-O4',
      '--minify',
      '-o',
    ];
    processManager.addCommand(
      FakeCommand(
        command: <String>[
          ...common,
          environment.buildDir.childFile('app.dill').absolute.path,
          '--packages=/.dart_tool/package_config.json',
          '--cfe-only',
          environment.buildDir.childFile('main.dart').absolute.path,
        ],
      ),
    );
    processManager.addCommand(
      FakeCommand(
        command: <String>[
          ...common,
          environment.buildDir.childFile('main.dart.js').absolute.path,
          environment.buildDir.childFile('app.dill').absolute.path,
        ],
      ),
    );

    await Dart2JSTarget(
      const JsCompilerConfig(),
      engineRevision: _kEngineRevision,
    ).build(environment);
  });

  test('Dart2JSTarget calls dart2js with Dart defines in profile mode', () async {
    environment.defines[kBuildMode] = 'profile';
    environment.defines[kDartDefines] = encodeDartDefines(<String>['FOO=bar', 'BAZ=qux']);
    final common = <String>[
      ..._kDart2jsLinuxArgs,
      '-Ddart.vm.profile=true',
      '-DFOO=bar',
      '-DBAZ=qux',
      ..._kStandardFlutterWebDefines,
      '--no-source-maps',
      '-O4',
      '--no-minify',
      '-o',
    ];
    processManager.addCommand(
      FakeCommand(
        command: <String>[
          ...common,
          environment.buildDir.childFile('app.dill').absolute.path,
          '--packages=/.dart_tool/package_config.json',
          '--cfe-only',
          environment.buildDir.childFile('main.dart').absolute.path,
        ],
      ),
    );
    processManager.addCommand(
      FakeCommand(
        command: <String>[
          ...common,
          environment.buildDir.childFile('main.dart.js').absolute.path,
          environment.buildDir.childFile('app.dill').absolute.path,
        ],
      ),
    );

    await Dart2JSTarget(
      const JsCompilerConfig(sourceMaps: false),
      engineRevision: _kEngineRevision,
    ).build(environment);
  });

  test('Dart2JSTarget calls dart2js with Dart defines in debug mode', () async {
    environment.defines[kBuildMode] = 'debug';
    environment.defines[kDartDefines] = encodeDartDefines(<String>['FOO=bar', 'BAZ=qux']);
    final common = <String>[
      ..._kDart2jsLinuxArgs,
      '-DFOO=bar',
      '-DBAZ=qux',
      ..._kStandardFlutterWebDefines,
      '--no-source-maps',
      '--enable-asserts',
      '-O1',
      '--no-minify',
      '-o',
    ];
    processManager.addCommand(
      FakeCommand(
        command: <String>[
          ...common,
          environment.buildDir.childFile('app.dill').absolute.path,
          '--packages=/.dart_tool/package_config.json',
          '--cfe-only',
          environment.buildDir.childFile('main.dart').absolute.path,
        ],
      ),
    );
    processManager.addCommand(
      FakeCommand(
        command: <String>[
          ...common,
          environment.buildDir.childFile('main.dart.js').absolute.path,
          environment.buildDir.childFile('app.dill').absolute.path,
        ],
      ),
    );

    await Dart2JSTarget(
      const JsCompilerConfig(sourceMaps: false),
      engineRevision: _kEngineRevision,
    ).build(environment);
  });

  test('Dart2JSTarget calls dart2js with expected args with dump-info', () async {
    environment.defines[kBuildMode] = 'profile';
    final common = <String>[
      ..._kDart2jsLinuxArgs,
      '-Ddart.vm.profile=true',
      ..._kStandardFlutterWebDefines,
      '--no-source-maps',
      '-O4',
      '--no-minify',
    ];
    processManager.addCommand(
      FakeCommand(
        command: <String>[
          ...common,
          '-o',
          environment.buildDir.childFile('app.dill').absolute.path,
          '--packages=/.dart_tool/package_config.json',
          '--cfe-only',
          environment.buildDir.childFile('main.dart').absolute.path,
        ],
      ),
    );
    processManager.addCommand(
      FakeCommand(
        command: <String>[
          ...common,
          '--stage=dump-info-all',
          '-o',
          environment.buildDir.childFile('main.dart.js').absolute.path,
          environment.buildDir.childFile('app.dill').absolute.path,
        ],
      ),
    );

    await Dart2JSTarget(
      const JsCompilerConfig(dumpInfo: true, sourceMaps: false),
      engineRevision: _kEngineRevision,
    ).build(environment);
  });

  test(
    'Dart2JSTarget calls dart2js with expected args with no-frequency-based-minification',
    () async {
      environment.defines[kBuildMode] = 'profile';

      final common = <String>[
        ..._kDart2jsLinuxArgs,
        '-Ddart.vm.profile=true',
        ..._kStandardFlutterWebDefines,
        '--no-source-maps',
        '-O4',
        '--no-minify',
        '--no-frequency-based-minification',
        '-o',
      ];

      processManager.addCommand(
        FakeCommand(
          command: <String>[
            ...common,
            environment.buildDir.childFile('app.dill').absolute.path,
            '--packages=/.dart_tool/package_config.json',
            '--cfe-only',
            environment.buildDir.childFile('main.dart').absolute.path,
          ],
        ),
      );
      processManager.addCommand(
        FakeCommand(
          command: <String>[
            ...common,
            environment.buildDir.childFile('main.dart.js').absolute.path,
            environment.buildDir.childFile('app.dill').absolute.path,
          ],
        ),
      );

      await Dart2JSTarget(
        const JsCompilerConfig(useFrequencyBasedMinification: false, sourceMaps: false),
        engineRevision: _kEngineRevision,
      ).build(environment);
    },
  );

  for (final renderer in <WebRendererMode>[WebRendererMode.canvaskit, WebRendererMode.skwasm]) {
    for (final level in <int?>[null, 0, 1, 2, 3, 4]) {
      for (final strip in <bool>[true, false]) {
        for (final defines in const <List<String>>[
          <String>[],
          <String>['FOO=bar', 'BAZ=qux'],
        ]) {
          for (final buildMode in const <String>['profile', 'release', 'debug']) {
            for (final sourceMaps in const <bool>[true, false]) {
              for (final minify in const <bool>[true, false]) {
                test(
                  'Dart2WasmTarget invokes dart2wasm with renderer=$renderer, -O$level, stripping=$strip, defines=$defines, modeMode=$buildMode sourceMaps=$sourceMaps minify=$minify',
                  () async {
                    final int expectedLevel =
                        level ??
                        switch (buildMode) {
                          'debug' => 0,
                          'profile' || 'release' => 2,
                          _ => throw UnimplementedError(),
                        };
                    environment.defines[kBuildMode] = buildMode;
                    environment.defines[kDartDefines] = encodeDartDefines(defines);

                    final File depFile = environment.buildDir.childFile('dart2wasm.d');

                    final File outputJsFile = environment.buildDir.childFile('main.dart.mjs');
                    processManager.addCommand(
                      FakeCommand(
                        command: <String>[
                          ..._kDart2WasmLinuxArgs,
                          '-Ddart.vm.profile=${buildMode == 'profile'}',
                          '-Ddart.vm.product=${buildMode == 'release'}',
                          if (buildMode != 'debug') ...<String>[
                            '--extra-compiler-option=--delete-tostring-package-uri=dart:ui',
                            '--extra-compiler-option=--delete-tostring-package-uri=package:flutter',
                          ],
                          if (renderer == WebRendererMode.skwasm) ...<String>[
                            '--extra-compiler-option=--import-shared-memory',
                            '--extra-compiler-option=--shared-memory-max-pages=32768',
                          ],
                          ...defines.map((String define) => '-D$define'),
                          if (renderer == WebRendererMode.skwasm) ...<String>[
                            '-DFLUTTER_WEB_USE_SKIA=false',
                            '-DFLUTTER_WEB_USE_SKWASM=true',
                          ],
                          if (renderer == WebRendererMode.canvaskit) ...<String>[
                            '-DFLUTTER_WEB_USE_SKIA=true',
                            '-DFLUTTER_WEB_USE_SKWASM=false',
                          ],
                          '-DFLUTTER_WEB_CANVASKIT_URL=https://www.gstatic.com/flutter-canvaskit/abcdefghijklmnopqrstuvwxyz/',
                          '--extra-compiler-option=--depfile=${depFile.absolute.path}',
                          '--recorded-uses=${environment.buildDir.childFile('recorded_uses_wasm.json').absolute.path}',
                          '-O$expectedLevel',
                          if (strip && buildMode == 'release')
                            '--strip-wasm'
                          else
                            '--no-strip-wasm',
                          if (!sourceMaps) '--no-source-maps',
                          if (minify) '--minify' else '--no-minify',
                          if (buildMode == 'debug') '--extra-compiler-option=--enable-asserts',
                          '-o',
                          environment.buildDir.childFile('main.dart.wasm').absolute.path,
                          environment.buildDir.childFile('main.dart').absolute.path,
                        ],
                        onRun: (_) => outputJsFile
                          ..createSync()
                          ..writeAsStringSync('foo'),
                      ),
                    );

                    await Dart2WasmTarget(
                      WasmCompilerConfig(
                        optimizationLevel: level,
                        stripWasm: strip,
                        renderer: renderer,
                        sourceMaps: sourceMaps,
                        minify: minify,
                      ),
                      const NoOpAnalytics(),
                      engineRevision: _kEngineRevision,
                    ).build(environment);

                    expect(outputJsFile.existsSync(), isTrue);
                  },
                );
              }
            }
          }
        }
      }
    }
  }

  void addWasmCompilerErrorCommand(
    FakeProcessManager processManager,
    Environment environment,
    String stderr,
  ) {
    processManager.addCommand(
      FakeCommand(
        command: <String>[
          ..._kDart2WasmLinuxArgs,
          '-Ddart.vm.profile=true',
          '-Ddart.vm.product=false',
          '--extra-compiler-option=--delete-tostring-package-uri=dart:ui',
          '--extra-compiler-option=--delete-tostring-package-uri=package:flutter',
          '--extra-compiler-option=--import-shared-memory',
          '--extra-compiler-option=--shared-memory-max-pages=32768',
          '-DFLUTTER_WEB_USE_SKIA=false',
          '-DFLUTTER_WEB_USE_SKWASM=true',
          '-DFLUTTER_WEB_CANVASKIT_URL=https://www.gstatic.com/flutter-canvaskit/abcdefghijklmnopqrstuvwxyz/',
          '--extra-compiler-option=--depfile=${environment.buildDir.childFile('dart2wasm.d').absolute.path}',
          '--recorded-uses=${environment.buildDir.childFile('recorded_uses_wasm.json').absolute.path}',
          '-O2',
          '--no-strip-wasm',
          '--no-source-maps',
          '--no-minify',
          '-o',
          environment.buildDir.childFile('main.dart.wasm').absolute.path,
          environment.buildDir.childFile('main.dart').absolute.path,
        ],
        exitCode: 254,
        stderr: stderr,
      ),
    );
  }

  test(
    'Dart2WasmTarget prints JS interop migration footer on dart:html library import failure',
    () async {
      environment.defines[kBuildMode] = 'profile';
      addWasmCompilerErrorCommand(
        processManager,
        environment,
        "Error: Dart library 'dart:html' is not available on this platform.",
      );

      try {
        await Dart2WasmTarget(
          const WasmCompilerConfig(
            optimizationLevel: 2,
            stripWasm: false,
            sourceMaps: false,
            minify: false,
          ),
          const NoOpAnalytics(),
          engineRevision: _kEngineRevision,
        ).build(environment);
        fail('Expected exception');
      } on Exception catch (e) {
        expect(e.toString(), contains('Failed to compile application for the Web.'));
      }

      final logger = environment.logger as BufferLogger;
      expect(
        logger.statusText,
        contains('Note: WebAssembly compilation failed due to legacy web imports.'),
      );
      expect(
        logger.statusText,
        contains(
          'dart:html, dart:js, and legacy JS interop libraries are deprecated and planned for removal',
        ),
      );
      expect(
        logger.statusText,
        contains(
          'from the Dart SDK in a future release. Migrate your project to package:web and dart:js_interop.',
        ),
      );
    },
  );

  test(
    'Dart2WasmTarget prints JS interop migration footer on dart:svg and dart:js_util failures',
    () async {
      environment.defines[kBuildMode] = 'profile';
      addWasmCompilerErrorCommand(
        processManager,
        environment,
        "Context: The unavailable library 'dart:svg' is imported through these paths:\n"
        "Error: Dart library 'dart:js_util' is not available on this platform.",
      );

      try {
        await Dart2WasmTarget(
          const WasmCompilerConfig(
            optimizationLevel: 2,
            stripWasm: false,
            sourceMaps: false,
            minify: false,
          ),
          const NoOpAnalytics(),
          engineRevision: _kEngineRevision,
        ).build(environment);
        fail('Expected exception');
      } on Exception catch (e) {
        expect(e.toString(), contains('Failed to compile application for the Web.'));
      }

      final logger = environment.logger as BufferLogger;
      expect(
        logger.statusText,
        contains('Note: WebAssembly compilation failed due to legacy web imports.'),
      );
    },
  );

  test('Dart2WasmTarget does not print JS interop migration footer on incidental mentions of dart:html in unrelated errors', () async {
    environment.defines[kBuildMode] = 'profile';
    addWasmCompilerErrorCommand(
      processManager,
      environment,
      "Error: Syntax error in file:///my_dart_html_test.dart at line 4: print('dart:html');",
    );

    try {
      await Dart2WasmTarget(
        const WasmCompilerConfig(
          optimizationLevel: 2,
          stripWasm: false,
          sourceMaps: false,
          minify: false,
        ),
        const NoOpAnalytics(),
        engineRevision: _kEngineRevision,
      ).build(environment);
      fail('Expected exception');
    } on Exception catch (e) {
      expect(e.toString(), contains('Failed to compile application for the Web.'));
    }

    final logger = environment.logger as BufferLogger;
    expect(
      logger.statusText,
      isNot(contains('Note: WebAssembly compilation failed due to legacy web imports.')),
    );
  });

  test('Dart2WasmTarget.buildFiles respects compilerConfig.sourceMaps and matches modules', () {
    final File wasmFile = environment.buildDir.childFile('main.dart.wasm')..createSync();
    final File mjsFile = environment.buildDir.childFile('main.dart.mjs')..createSync();
    final File mapFile = environment.buildDir.childFile('main.dart.wasm.map')..createSync();

    final File partWasmFile = environment.buildDir.childFile('main.dart_module1.wasm')
      ..createSync();
    final File partMapFile = environment.buildDir.childFile('main.dart_module1.wasm.map')
      ..createSync();

    final targetWithMaps = Dart2WasmTarget(
      const WasmCompilerConfig(),
      const NoOpAnalytics(),
      engineRevision: _kEngineRevision,
    );
    expect(
      targetWithMaps.buildFiles(environment).map((f) => f.path),
      containsAll(<File>[wasmFile, mjsFile, mapFile, partWasmFile, partMapFile].map((f) => f.path)),
    );

    final targetWithoutMaps = Dart2WasmTarget(
      const WasmCompilerConfig(sourceMaps: false),
      const NoOpAnalytics(),
      engineRevision: _kEngineRevision,
    );
    expect(
      targetWithoutMaps.buildFiles(environment).map((f) => f.path),
      containsAll(<File>[wasmFile, mjsFile, partWasmFile].map((f) => f.path)),
    );
    expect(targetWithoutMaps.buildFiles(environment), isNot(contains(mapFile)));
    expect(targetWithoutMaps.buildFiles(environment), isNot(contains(partMapFile)));
  });

  test('Dart2JSTarget has unique build keys for compiler configurations', () {
    const testConfigs = <JsCompilerConfig>[
      // Default values
      JsCompilerConfig(),

      // Each individual property being made non-default
      JsCompilerConfig(csp: true),
      JsCompilerConfig(dumpInfo: true),
      JsCompilerConfig(nativeNullAssertions: true),
      JsCompilerConfig(optimizationLevel: 0),
      JsCompilerConfig(useFrequencyBasedMinification: false),
      JsCompilerConfig(sourceMaps: false),
      JsCompilerConfig(minify: false),
      JsCompilerConfig(webContentHash: true),
      JsCompilerConfig(deprecatedJsInterop: true),
      JsCompilerConfig(deprecatedJsInterop: false),

      // All properties non-default
      JsCompilerConfig(
        csp: true,
        dumpInfo: true,
        nativeNullAssertions: true,
        optimizationLevel: 0,
        useFrequencyBasedMinification: false,
        sourceMaps: false,
      ),
    ];

    final Iterable<String> buildKeys = testConfigs.map((JsCompilerConfig config) {
      final target = Dart2JSTarget(config, engineRevision: _kEngineRevision);
      return target.buildKey;
    });

    // Make sure all the build keys are unique.
    expect(buildKeys.toSet().length, buildKeys.length);
  });

  test('Dart2Wasm has unique build keys for compiler configurations', () {
    const testConfigs = <WasmCompilerConfig>[
      // Default values
      WasmCompilerConfig(),

      // Each individual property being made non-default
      WasmCompilerConfig(optimizationLevel: 0),
      WasmCompilerConfig(renderer: WebRendererMode.canvaskit),
      WasmCompilerConfig(stripWasm: false),
      WasmCompilerConfig(minify: false),
      WasmCompilerConfig(dryRun: true),
      WasmCompilerConfig(webContentHash: true),

      // All properties non-default
      WasmCompilerConfig(
        optimizationLevel: 0,
        stripWasm: false,
        renderer: WebRendererMode.canvaskit,
        dryRun: true,
      ),
    ];

    final Iterable<String> buildKeys = testConfigs.map((WasmCompilerConfig config) {
      final target = Dart2WasmTarget(
        config,
        const NoOpAnalytics(),
        engineRevision: _kEngineRevision,
      );
      return target.buildKey;
    });

    // Make sure all the build keys are unique.
    expect(buildKeys.toSet().length, buildKeys.length);
  });

  test('JsCompilerConfig minification based on release mode', () {
    // Explicit `minify: true` should always result in `--minify` in all modes.
    expect(
      const JsCompilerConfig(minify: true).toCommandOptions(BuildMode.debug),
      contains('--minify'),
    );
    expect(
      const JsCompilerConfig(minify: true).toCommandOptions(BuildMode.profile),
      contains('--minify'),
    );
    expect(
      const JsCompilerConfig(minify: true).toCommandOptions(BuildMode.release),
      contains('--minify'),
    );

    // Explicit `minify: false` should always result in `--no-minify` in all modes.
    expect(
      const JsCompilerConfig(minify: false).toCommandOptions(BuildMode.debug),
      contains('--no-minify'),
    );
    expect(
      const JsCompilerConfig(minify: false).toCommandOptions(BuildMode.profile),
      contains('--no-minify'),
    );
    expect(
      const JsCompilerConfig(minify: false).toCommandOptions(BuildMode.release),
      contains('--no-minify'),
    );

    // Default `minify` should result in `--minify` only in release mode.
    expect(const JsCompilerConfig().toCommandOptions(BuildMode.debug), contains('--no-minify'));
    expect(const JsCompilerConfig().toCommandOptions(BuildMode.profile), contains('--no-minify'));
    expect(const JsCompilerConfig().toCommandOptions(BuildMode.release), contains('--minify'));
  });

  test('WasmCompilerConfig minification based on release mode', () {
    // Explicit `minify: true` should always result in `--minify` in all modes.
    expect(
      const WasmCompilerConfig(minify: true).toCommandOptions(BuildMode.debug),
      contains('--minify'),
    );
    expect(
      const WasmCompilerConfig(minify: true).toCommandOptions(BuildMode.profile),
      contains('--minify'),
    );
    expect(
      const WasmCompilerConfig(minify: true).toCommandOptions(BuildMode.release),
      contains('--minify'),
    );

    // Explicit `minify: false` should always result in `--no-minify` in all modes.
    expect(
      const WasmCompilerConfig(minify: false).toCommandOptions(BuildMode.debug),
      contains('--no-minify'),
    );
    expect(
      const WasmCompilerConfig(minify: false).toCommandOptions(BuildMode.profile),
      contains('--no-minify'),
    );
    expect(
      const WasmCompilerConfig(minify: false).toCommandOptions(BuildMode.release),
      contains('--no-minify'),
    );

    // Default `minify` should result in `--minify` only in release mode.
    expect(const WasmCompilerConfig().toCommandOptions(BuildMode.debug), contains('--no-minify'));
    expect(const WasmCompilerConfig().toCommandOptions(BuildMode.profile), contains('--no-minify'));
    expect(const WasmCompilerConfig().toCommandOptions(BuildMode.release), contains('--minify'));
  });

  test('WebBuiltInAssets declares and copies the Flutter loader source map', () async {
    final File flutterJsMapInput =
        fs
            .directory(environment.artifacts.getHostArtifact(HostArtifact.flutterJsDirectory))
            .childFile('flutter.js.map')
          ..createSync(recursive: true);
    flutterJsMapInput.writeAsStringSync('source map', flush: true);
    fs
        .directory(environment.artifacts.getHostArtifact(HostArtifact.flutterWebSdk))
        .childDirectory('canvaskit')
        .createSync(recursive: true);

    final target = WebBuiltInAssets(fs, environment.artifacts);
    expect(target.outputs, contains(const Source.pattern('{BUILD_DIR}/flutter.js.map')));
    await target.build(environment);

    final File flutterJsMapOutput = environment.outputDir.childFile('flutter.js.map');
    expect(flutterJsMapOutput, exists);
    expect(flutterJsMapOutput.readAsStringSync(), 'source map');
  });

  test('WebBuiltInAssets copies over canvaskit again if the web sdk changes', () async {
    final File canvasKitInput =
        fs
            .directory(environment.artifacts.getHostArtifact(HostArtifact.flutterWebSdk))
            .childDirectory('canvaskit')
            .childFile('canvaskit.wasm')
          ..createSync(recursive: true);
    canvasKitInput.writeAsStringSync('foo', flush: true);

    await WebBuiltInAssets(fs, environment.artifacts).build(environment);

    final File canvasKitOutputBefore = environment.outputDir
        .childDirectory('canvaskit')
        .childFile('canvaskit.wasm');
    expect(canvasKitOutputBefore.existsSync(), true);
    expect(canvasKitOutputBefore.readAsStringSync(), 'foo');

    canvasKitInput.writeAsStringSync('bar', flush: true);

    await WebBuiltInAssets(fs, environment.artifacts).build(environment);

    final File canvasKitOutputAfter = environment.outputDir
        .childDirectory('canvaskit')
        .childFile('canvaskit.wasm');
    expect(canvasKitOutputAfter.existsSync(), true);
    expect(canvasKitOutputAfter.readAsStringSync(), 'bar');
  });

  test('Dart2JSTarget getBuildConfig computes flutter_build/<hash>/main.dart.js including deferred parts and source maps', () {
    final File mainJs = environment.buildDir.childFile('main.dart.js')
      ..writeAsStringSync('console.log("main");\n//# sourceMappingURL=main.dart.js.map\n');
    final File partJs = environment.buildDir.childFile('main.dart.js_1.part.js')
      ..writeAsStringSync(
        'console.log("part1");\n//# sourceMappingURL=main.dart.js_1.part.js.map\n',
      );
    final File mainMap = environment.buildDir.childFile('main.dart.js.map')
      ..writeAsStringSync('{"version":3,"file":"main.dart.js"}');
    final File partMap = environment.buildDir.childFile('main.dart.js_1.part.js.map')
      ..writeAsStringSync('{"version":3,"file":"main.dart.js_1.part.js"}');
    // Non-shipped intermediates and dump-info must not affect the JS target hash.
    environment.buildDir.childFile('app.dill').writeAsStringSync('dill');
    environment.buildDir.childFile('dart2js.d').writeAsStringSync('deps');
    environment.buildDir.childFile('recorded_uses_js.json').writeAsStringSync('{}');
    final File dumpInfo = environment.buildDir.childFile('main.dart.js.info.json')
      ..writeAsStringSync('{"dump":1}');

    final targetWithMaps = Dart2JSTarget(
      const JsCompilerConfig(webContentHash: true, dumpInfo: true),
      engineRevision: _kEngineRevision,
    );
    final String expectedHashWithMaps = computeTargetContentHash(<File>[
      mainJs,
      partJs,
      mainMap,
      partMap,
    ])!;
    expect(expectedHashWithMaps, matches(r'^[a-f0-9]{8}$'));
    expect(
      targetWithMaps.getBuildConfig(environment)['mainJsPath'],
      'flutter_build/$expectedHashWithMaps/main.dart.js',
    );
    expect(
      targetWithMaps.buildFiles(environment).map((File f) => f.basename),
      unorderedEquals(<String>[
        'main.dart.js',
        'main.dart.js_1.part.js',
        'main.dart.js.map',
        'main.dart.js_1.part.js.map',
        'main.dart.js.info.json',
      ]),
    );
    expect(
      targetWithMaps.contentHashedBuildFiles(environment).map((File f) => f.basename),
      isNot(contains('main.dart.js.info.json')),
    );

    // Mutating dump-info does not change the content hash.
    dumpInfo.writeAsStringSync('{"dump":2}');
    expect(targetWithMaps.contentHash(environment), expectedHashWithMaps);

    // Mutating only a source map shifts the target hash.
    partMap.writeAsStringSync('{"version":3,"file":"main.dart.js_1.part.js","names":["a"]}');
    final String shiftedHash = targetWithMaps.contentHash(environment)!;
    expect(shiftedHash, isNot(expectedHashWithMaps));

    // With sourceMaps: false, .map files are excluded from buildFiles and the hash.
    final targetWithoutMaps = Dart2JSTarget(
      const JsCompilerConfig(webContentHash: true, sourceMaps: false),
      engineRevision: _kEngineRevision,
    );
    final String hashWithoutMaps = targetWithoutMaps.contentHash(environment)!;
    expect(hashWithoutMaps, computeTargetContentHash(<File>[mainJs, partJs]));
    expect(hashWithoutMaps, isNot(shiftedHash));
  });

  test('Dart2WasmTarget getBuildConfig computes flutter_build/<hash>/ paths including deferred modules and source maps', () {
    final File mainWasm = environment.buildDir.childFile('main.dart.wasm')
      ..writeAsBytesSync(_kMinimalWasmHeader);
    final File module1Wasm = environment.buildDir.childFile('main.dart_module1.wasm')
      ..writeAsBytesSync(<int>[..._kMinimalWasmHeader, 1]);
    final File mainMjs = environment.buildDir.childFile('main.dart.mjs')
      ..writeAsStringSync('export function instantiate() {}\n');
    final File mainWasmMap = environment.buildDir.childFile('main.dart.wasm.map')
      ..writeAsStringSync('{"version":3,"file":"main.dart.wasm"}');
    final File module1Map = environment.buildDir.childFile('main.dart_module1.wasm.map')
      ..writeAsStringSync('{"version":3,"file":"main.dart_module1.wasm"}');
    // Non-shipped intermediates must not affect the Wasm target hash.
    final File supportJs = environment.buildDir.childFile('main.dart.support.js')
      ..writeAsStringSync('true\n');
    environment.buildDir.childFile('dart2wasm.d').writeAsStringSync('deps');
    environment.buildDir.childFile('recorded_uses_wasm.json').writeAsStringSync('{}');
    environment.buildDir.childFile('main.dart.mjs.map').writeAsStringSync('{}');

    final target = Dart2WasmTarget(
      const WasmCompilerConfig(webContentHash: true),
      const NoOpAnalytics(),
      engineRevision: _kEngineRevision,
    );
    final String expectedHash = computeTargetContentHash(<File>[
      mainWasm,
      module1Wasm,
      mainMjs,
      mainWasmMap,
      module1Map,
    ])!;
    final Map<String, Object?> buildConfig = target.getBuildConfig(environment);
    expect(buildConfig['mainWasmPath'], 'flutter_build/$expectedHash/main.dart.wasm');
    expect(buildConfig['jsSupportRuntimePath'], 'flutter_build/$expectedHash/main.dart.mjs');
    expect(
      target.buildFiles(environment).map((File f) => f.basename),
      unorderedEquals(<String>[
        'main.dart.wasm',
        'main.dart_module1.wasm',
        'main.dart.mjs',
        'main.dart.wasm.map',
        'main.dart_module1.wasm.map',
      ]),
    );

    // Mutating main.dart.support.js does not affect the Wasm directory hash.
    supportJs.writeAsStringSync('false\n');
    expect(target.contentHash(environment), expectedHash);

    // Mutating a deferred module's .wasm.map shifts the Wasm directory hash.
    module1Map.writeAsStringSync('{"version":3,"file":"main.dart_module1.wasm","names":["b"]}');
    expect(target.contentHash(environment), isNot(expectedHash));
  });

  test(
    'WebTemplatedFiles evaluates target getBuildConfig dynamically when compileTargets provided',
    () async {
      environment.projectDir.childDirectory('web').createSync(recursive: true);
      final File mainJs = environment.buildDir.childFile('main.dart.js')
        ..writeAsStringSync('console.log("app");\n');
      final jsTarget = Dart2JSTarget(
        const JsCompilerConfig(webContentHash: true, sourceMaps: false),
        engineRevision: _kEngineRevision,
      );
      final target = WebTemplatedFiles(
        <Map<String, Object?>>[],
        compileTargets: <Dart2WebTarget>[jsTarget],
        engineRevision: _kEngineRevision,
      );
      await target.build(environment);
      final String expectedHash = computeTargetContentHash(<File>[mainJs])!;
      final File bootstrapJs = environment.outputDir.childFile('flutter_bootstrap.js');
      expect(bootstrapJs.existsSync(), isTrue);
      expect(bootstrapJs.readAsStringSync(), contains('flutter_build/$expectedHash/main.dart.js'));
    },
  );

  test(
    'computeTargetContentHash is deterministic regardless of input order and handles empty sets',
    () {
      expect(computeTargetContentHash(const <File>[]), isNull);
      expect(
        computeTargetContentHash(<File>[environment.buildDir.childFile('missing.js')]),
        isNull,
      );

      final File fileA = environment.buildDir.childFile('a.js')..writeAsStringSync('alpha');
      final File fileB = environment.buildDir.childFile('b.js')..writeAsStringSync('beta');
      final String hashAB = computeTargetContentHash(<File>[fileA, fileB])!;
      final String hashBA = computeTargetContentHash(<File>[fileB, fileA])!;
      expect(hashAB, matches(r'^[a-f0-9]{8}$'));
      expect(hashAB, hashBA);

      // Same contents under a different basename produce a different digest.
      final File fileC = environment.buildDir.childFile('c.js')..writeAsStringSync('beta');
      expect(computeTargetContentHash(<File>[fileA, fileC]), isNot(hashAB));
    },
  );

  test('getBuildConfig falls back to unhashed names when no compiled output exists', () {
    final jsTarget = Dart2JSTarget(
      const JsCompilerConfig(webContentHash: true),
      engineRevision: _kEngineRevision,
    );
    expect(jsTarget.getBuildConfig(environment)['mainJsPath'], 'main.dart.js');

    final wasmTarget = Dart2WasmTarget(
      const WasmCompilerConfig(webContentHash: true),
      const NoOpAnalytics(),
      engineRevision: _kEngineRevision,
    );
    final Map<String, Object?> wasmConfig = wasmTarget.getBuildConfig(environment);
    expect(wasmConfig['mainWasmPath'], 'main.dart.wasm');
    expect(wasmConfig['jsSupportRuntimePath'], 'main.dart.mjs');
  });

  test('Dart2WasmTarget getBuildConfig returns an empty config in dry run mode', () {
    final target = Dart2WasmTarget(
      const WasmCompilerConfig(webContentHash: true, dryRun: true),
      const NoOpAnalytics(),
      engineRevision: _kEngineRevision,
    );
    expect(target.getBuildConfig(environment), isEmpty);
  });

  test('Dart2WasmTarget buildPatternStems keeps unrenamed outputs under webContentHash', () {
    final target = Dart2WasmTarget(
      const WasmCompilerConfig(webContentHash: true),
      const NoOpAnalytics(),
      engineRevision: _kEngineRevision,
    );
    expect(
      target.buildPatternStems,
      unorderedEquals(<String>[
        'main.dart.wasm',
        'main.dart_module*.wasm',
        'main.dart.mjs',
        'main.dart.wasm.map',
        'main.dart_module*.wasm.map',
      ]),
    );
  });

  test('Dart2JSTarget build with webContentHash keeps outputs unrenamed, supports deferred parts, updates dart2js.d, and removes stale files', () async {
    environment.defines[kBuildMode] = 'release';
    final File staleJs = environment.buildDir.childFile('main.dart.00000000.js')
      ..createSync(recursive: true);
    final File staleMap = environment.buildDir.childFile('main.dart.00000000.js.map')
      ..createSync(recursive: true);
    final File stalePartJs = environment.buildDir.childFile('main.dart.js_2.part.js')
      ..createSync(recursive: true);
    final File stalePartMap = environment.buildDir.childFile('main.dart.js_2.part.js.map')
      ..createSync(recursive: true);
    const jsContent = 'console.log("hello");\n//# sourceMappingURL=main.dart.js.map\n';
    const mapContent = '{"version":3,"sources":["main.dart"]}';
    const partContent = 'console.log("part1");\n//# sourceMappingURL=main.dart.js_1.part.js.map\n';
    const partMapContent = '{"version":3,"sources":["deferred.dart"]}';
    final common = <String>[
      ..._kDart2jsLinuxArgs,
      '-Ddart.vm.product=true',
      ..._kStandardFlutterWebDefines,
      '-O4',
      '--minify',
      '-o',
    ];
    processManager.addCommand(
      FakeCommand(
        command: <String>[
          ...common,
          environment.buildDir.childFile('app.dill').absolute.path,
          '--packages=/.dart_tool/package_config.json',
          '--cfe-only',
          environment.buildDir.childFile('main.dart').absolute.path,
        ],
        onRun: (_) {
          environment.buildDir.childFile('app.dill.deps').writeAsStringSync('file:///a.dart');
        },
      ),
    );
    processManager.addCommand(
      FakeCommand(
        command: <String>[
          ...common,
          environment.buildDir.childFile('main.dart.js').absolute.path,
          environment.buildDir.childFile('app.dill').absolute.path,
        ],
        onRun: (_) {
          environment.buildDir.childFile('main.dart.js').writeAsStringSync(jsContent);
          environment.buildDir.childFile('main.dart.js.map').writeAsStringSync(mapContent);
          environment.buildDir.childFile('main.dart.js_1.part.js').writeAsStringSync(partContent);
          environment.buildDir
              .childFile('main.dart.js_1.part.js.map')
              .writeAsStringSync(partMapContent);
        },
      ),
    );

    final target = Dart2JSTarget(
      const JsCompilerConfig(webContentHash: true),
      engineRevision: _kEngineRevision,
    );
    await target.build(environment);

    expect(staleJs, isNot(exists));
    expect(staleMap, isNot(exists));
    expect(stalePartJs, isNot(exists));
    expect(stalePartMap, isNot(exists));
    expect(environment.buildDir.childFile('main.dart.js'), exists);
    expect(environment.buildDir.childFile('main.dart.js.map'), exists);
    expect(environment.buildDir.childFile('main.dart.js_1.part.js'), exists);
    expect(environment.buildDir.childFile('main.dart.js_1.part.js.map'), exists);
    expect(environment.buildDir.childFile('main.dart.js').readAsStringSync(), jsContent);

    final String expectedHash = computeTargetContentHash(<File>[
      environment.buildDir.childFile('main.dart.js'),
      environment.buildDir.childFile('main.dart.js.map'),
      environment.buildDir.childFile('main.dart.js_1.part.js'),
      environment.buildDir.childFile('main.dart.js_1.part.js.map'),
    ])!;
    expect(
      target.getBuildConfig(environment)['mainJsPath'],
      'flutter_build/$expectedHash/main.dart.js',
    );

    final Depfile depfile = environment.depFileService.parse(
      environment.buildDir.childFile('dart2js.d'),
    );
    expect(depfile.outputs.single.basename, 'main.dart.js');
  });

  test('Dart2WasmTarget build with webContentHash keeps outputs unrenamed and supports deferred modules', () async {
    environment.defines[kBuildMode] = 'release';
    final File depFile = environment.buildDir.childFile('dart2wasm.d');
    final File wasmFile = environment.buildDir.childFile('main.dart.wasm');
    final File mjsFile = environment.buildDir.childFile('main.dart.mjs');
    final File module1File = environment.buildDir.childFile('main.dart_module1.wasm');
    final File wasmMapFile = environment.buildDir.childFile('main.dart.wasm.map');
    final File module1MapFile = environment.buildDir.childFile('main.dart_module1.wasm.map');
    final wasmBytes = <int>[0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00];
    final module1Bytes = <int>[0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x01];
    const mjsContent = 'export function main() {}\n';
    processManager.addCommand(
      FakeCommand(
        command: <String>[
          ..._kDart2WasmLinuxArgs,
          '-Ddart.vm.profile=false',
          '-Ddart.vm.product=true',
          '--extra-compiler-option=--delete-tostring-package-uri=dart:ui',
          '--extra-compiler-option=--delete-tostring-package-uri=package:flutter',
          '--extra-compiler-option=--import-shared-memory',
          '--extra-compiler-option=--shared-memory-max-pages=32768',
          '-DFLUTTER_WEB_USE_SKIA=false',
          '-DFLUTTER_WEB_USE_SKWASM=true',
          '-DFLUTTER_WEB_CANVASKIT_URL=https://www.gstatic.com/flutter-canvaskit/abcdefghijklmnopqrstuvwxyz/',
          '--extra-compiler-option=--depfile=${depFile.absolute.path}',
          '--recorded-uses=${environment.buildDir.childFile('recorded_uses_wasm.json').absolute.path}',
          '-O2',
          '--strip-wasm',
          '--minify',
          '--enable-deferred-loading',
          '-o',
          wasmFile.absolute.path,
          environment.buildDir.childFile('main.dart').absolute.path,
        ],
        onRun: (_) {
          wasmFile.writeAsBytesSync(wasmBytes);
          mjsFile.writeAsStringSync(mjsContent);
          module1File.writeAsBytesSync(module1Bytes);
          wasmMapFile.writeAsStringSync('{"version":3,"file":"main.dart.wasm"}');
          module1MapFile.writeAsStringSync('{"version":3,"file":"main.dart_module1.wasm"}');
          depFile.writeAsStringSync('${wasmFile.absolute.path} ${mjsFile.absolute.path}: /a.dart');
        },
      ),
    );

    final target = Dart2WasmTarget(
      const WasmCompilerConfig(webContentHash: true, enableWasmDeferredLoading: true),
      const NoOpAnalytics(),
      engineRevision: _kEngineRevision,
    );
    await target.build(environment);

    expect(wasmFile, exists);
    expect(mjsFile, exists);
    expect(module1File, exists);
    expect(wasmMapFile, exists);
    expect(module1MapFile, exists);

    final String expectedHash = computeTargetContentHash(<File>[
      wasmFile,
      mjsFile,
      module1File,
      wasmMapFile,
      module1MapFile,
    ])!;
    final Map<String, Object?> config = target.getBuildConfig(environment);
    expect(config['mainWasmPath'], 'flutter_build/$expectedHash/main.dart.wasm');
    expect(config['jsSupportRuntimePath'], 'flutter_build/$expectedHash/main.dart.mjs');

    final Depfile depfile = environment.depFileService.parse(depFile);
    expect(
      depfile.outputs.map((File f) => f.basename),
      containsAll(<String>['main.dart.wasm', 'main.dart.mjs']),
    );
  });

  test('WebReleaseBundle copies targets into flutter_build/<hash>/, keeps dump-info at root, wipes stale dirs and root files, and writes web_entrypoints.d', () async {
    environment.defines[kBuildMode] = 'release';
    environment.projectDir
        .childDirectory('web')
        .childFile('index.html')
        .createSync(recursive: true);
    final File mainJs = environment.buildDir.childFile('main.dart.js')
      ..writeAsStringSync('console.log("js");\n');
    final File partJs = environment.buildDir.childFile('main.dart.js_1.part.js')
      ..writeAsStringSync('console.log("part1");\n');
    final File mainJsMap = environment.buildDir.childFile('main.dart.js.map')
      ..writeAsStringSync('{"version":3}');
    final File partJsMap = environment.buildDir.childFile('main.dart.js_1.part.js.map')
      ..writeAsStringSync('{"version":3,"part":1}');
    environment.buildDir.childFile('main.dart.js.info.json').writeAsStringSync('{"dump":true}');
    final File mainWasm = environment.buildDir.childFile('main.dart.wasm')
      ..writeAsBytesSync(_kMinimalWasmHeader);
    final File module1Wasm = environment.buildDir.childFile('main.dart_module1.wasm')
      ..writeAsBytesSync(<int>[..._kMinimalWasmHeader, 1]);
    final File mainMjs = environment.buildDir.childFile('main.dart.mjs')
      ..writeAsStringSync('export {};\n');
    final File mainWasmMap = environment.buildDir.childFile('main.dart.wasm.map')
      ..writeAsStringSync('{"version":3,"wasm":0}');
    final File module1WasmMap = environment.buildDir.childFile('main.dart_module1.wasm.map')
      ..writeAsStringSync('{"version":3,"wasm":1}');

    // Pre-populate stale root files and stale flutter_build/<old-hash>/ dir.
    final Directory staleHashDir = environment.outputDir.childDirectory('flutter_build/00000000')
      ..createSync(recursive: true);
    staleHashDir.childFile('main.dart.js').createSync();
    final File staleJs = environment.outputDir.childFile('main.dart.00000000.js')
      ..createSync(recursive: true);
    final File staleMap = environment.outputDir.childFile('main.dart.00000000.js.map')
      ..createSync(recursive: true);
    final File staleUnhashed = environment.outputDir.childFile('main.dart.js')
      ..createSync(recursive: true);
    final File staleWasmMap = environment.outputDir.childFile('main.dart.wasm.map')
      ..createSync(recursive: true);
    final File staleWasmModule = environment.outputDir.childFile('main.dart_module1.wasm')
      ..createSync(recursive: true);
    final File unrelated = environment.outputDir.childFile('flutter.js')
      ..createSync(recursive: true);
    environment.outputDir.childFile('flutter_bootstrap.js')
      ..createSync(recursive: true)
      ..writeAsStringSync('_flutter.buildConfig = {"engineRevision":"abc","builds":[]};\n');

    await WebReleaseBundle(
      <WebCompilerConfig>[
        const WasmCompilerConfig(webContentHash: true, enableWasmDeferredLoading: true),
        const JsCompilerConfig(webContentHash: true, dumpInfo: true),
      ],
      const NoOpAnalytics(),
      engineRevision: _kEngineRevision,
    ).build(environment);

    final String jsHash = computeTargetContentHash(<File>[mainJs, partJs, mainJsMap, partJsMap])!;
    final String wasmHash = computeTargetContentHash(<File>[
      mainWasm,
      module1Wasm,
      mainMjs,
      mainWasmMap,
      module1WasmMap,
    ])!;
    expect(jsHash, isNot(wasmHash));

    expect(staleHashDir, isNot(exists));
    expect(staleJs, isNot(exists));
    expect(staleMap, isNot(exists));
    expect(staleUnhashed, isNot(exists));
    expect(staleWasmMap, isNot(exists));
    expect(staleWasmModule, isNot(exists));
    expect(unrelated, exists);

    final Directory jsOutDir = environment.outputDir.childDirectory('flutter_build/$jsHash');
    expect(jsOutDir.childFile('main.dart.js'), exists);
    expect(jsOutDir.childFile('main.dart.js_1.part.js'), exists);
    expect(jsOutDir.childFile('main.dart.js.map'), exists);
    expect(jsOutDir.childFile('main.dart.js_1.part.js.map'), exists);
    expect(jsOutDir.childFile('main.dart.js.info.json'), isNot(exists));
    expect(environment.outputDir.childFile('main.dart.js.info.json'), exists);

    final Directory wasmOutDir = environment.outputDir.childDirectory('flutter_build/$wasmHash');
    expect(wasmOutDir.childFile('main.dart.wasm'), exists);
    expect(wasmOutDir.childFile('main.dart_module1.wasm'), exists);
    expect(wasmOutDir.childFile('main.dart.mjs'), exists);
    expect(wasmOutDir.childFile('main.dart.wasm.map'), exists);
    expect(wasmOutDir.childFile('main.dart_module1.wasm.map'), exists);

    final Depfile entrypointsDepfile = environment.depFileService.parse(
      environment.buildDir.childFile('web_entrypoints.d'),
    );
    expect(
      entrypointsDepfile.outputs.map((File f) => f.path),
      containsAll(<String>[
        jsOutDir.childFile('main.dart.js').path,
        jsOutDir.childFile('main.dart.js_1.part.js').path,
        wasmOutDir.childFile('main.dart.wasm').path,
        wasmOutDir.childFile('main.dart_module1.wasm').path,
        wasmOutDir.childFile('main.dart.mjs').path,
        environment.outputDir.childFile('main.dart.js.info.json').path,
      ]),
    );
  });

  test('WebTemplatedFiles buildKey, dependencies, and inputs derive from compile targets when provided', () {
    final jsTarget = Dart2JSTarget(
      const JsCompilerConfig(webContentHash: true),
      engineRevision: _kEngineRevision,
    );
    final target = WebTemplatedFiles(
      <Map<String, Object?>>[],
      compileTargets: <Dart2WebTarget>[jsTarget],
      engineRevision: _kEngineRevision,
    );
    expect(target.buildKey, jsonEncode(<String>[jsTarget.buildKey]));
    expect(target.dependencies, <Object>[jsTarget]);
    // Three static inputs plus one {BUILD_DIR} pattern per build stem.
    expect(target.inputs.length, 3 + jsTarget.buildPatternStems.length);
    expect(jsTarget.buildPatternStems, contains('main.dart.js'));

    final noHashTarget = WebTemplatedFiles(
      <Map<String, Object?>>[],
      compileTargets: <Dart2WebTarget>[
        Dart2JSTarget(const JsCompilerConfig(), engineRevision: _kEngineRevision),
      ],
      engineRevision: _kEngineRevision,
    );
    expect(noHashTarget.buildKey, isNot(target.buildKey));
  });

  test('Dart2JSTarget, Dart2WasmTarget, and LinkHooks include recorded uses files only when recordUse is enabled', () {
    final fileSystem = MemoryFileSystem.test();
    Environment createEnv({required bool isRecordUseEnabled}) {
      final env = Environment.test(
        fileSystem.currentDirectory,
        projectDir: fileSystem.currentDirectory.childDirectory('foo'),
        outputDir: fileSystem.currentDirectory.childDirectory('bar'),
        artifacts: Artifacts.test(fileSystem: fileSystem),
        featureFlags: TestFeatureFlags(isRecordUseEnabled: isRecordUseEnabled),
        fileSystem: fileSystem,
        logger: BufferLogger.test(),
        processManager: FakeProcessManager.empty(),
      );
      env.buildDir.createSync(recursive: true);
      env.outputDir.createSync(recursive: true);
      return env;
    }

    final jsTarget = Dart2JSTarget(const JsCompilerConfig(), engineRevision: _kEngineRevision);
    final wasmTarget = Dart2WasmTarget(
      const WasmCompilerConfig(),
      const NoOpAnalytics(),
      engineRevision: _kEngineRevision,
    );
    final templatedFiles = WebTemplatedFiles(
      <Map<String, Object?>>[],
      compileTargets: <Dart2WebTarget>[jsTarget, wasmTarget],
      engineRevision: _kEngineRevision,
    );
    final releaseBundle = WebReleaseBundle(
      <WebCompilerConfig>[const JsCompilerConfig(), const WasmCompilerConfig()],
      const NoOpAnalytics(),
      engineRevision: _kEngineRevision,
    );
    final LinkHooks linkHooks = releaseBundle.dependencies.whereType<LinkHooks>().single;

    final Environment enabledEnv = createEnv(isRecordUseEnabled: true);
    expect(
      jsTarget.resolveOutputs(enabledEnv).sources.map((File f) => f.basename),
      contains(LinkHooks.recordedUsesJsFileName),
    );
    expect(
      wasmTarget.resolveOutputs(enabledEnv).sources.map((File f) => f.basename),
      contains(LinkHooks.recordedUsesWasmFileName),
    );
    expect(
      linkHooks.resolveInputs(enabledEnv).sources.map((File f) => f.basename),
      containsAll(<String>[LinkHooks.recordedUsesJsFileName, LinkHooks.recordedUsesWasmFileName]),
    );
    expect(
      templatedFiles.resolveInputs(enabledEnv).sources.map((File f) => f.basename),
      isNot(contains(LinkHooks.recordedUsesJsFileName)),
    );
    expect(
      releaseBundle.resolveOutputs(enabledEnv).sources.map((File f) => f.basename),
      isNot(contains(LinkHooks.recordedUsesJsFileName)),
    );

    final Environment disabledEnv = createEnv(isRecordUseEnabled: false);
    expect(
      jsTarget.resolveOutputs(disabledEnv).sources.map((File f) => f.basename),
      isNot(contains(LinkHooks.recordedUsesJsFileName)),
    );
    expect(
      wasmTarget.resolveOutputs(disabledEnv).sources.map((File f) => f.basename),
      isNot(contains(LinkHooks.recordedUsesWasmFileName)),
    );
    expect(
      linkHooks.resolveInputs(disabledEnv).sources.map((File f) => f.basename),
      isNot(contains(LinkHooks.recordedUsesJsFileName)),
    );
    expect(
      linkHooks.resolveInputs(disabledEnv).sources.map((File f) => f.basename),
      isNot(contains(LinkHooks.recordedUsesWasmFileName)),
    );
  });

  test('Dart2JSTarget and Dart2WasmTarget ignore stale legacy hashed files in buildDir', () {
    final File mainJs = environment.buildDir.childFile('main.dart.js')
      ..createSync(recursive: true)
      ..writeAsStringSync('console.log(1);\n');
    environment.buildDir.childFile('main.dart.11111111.js').createSync(recursive: true);
    final File mainWasm = environment.buildDir.childFile('main.dart.wasm')
      ..createSync(recursive: true)
      ..writeAsBytesSync(_kMinimalWasmHeader);
    environment.buildDir.childFile('main.dart.22222222.wasm').createSync(recursive: true);
    final File mainMjs = environment.buildDir.childFile('main.dart.mjs')
      ..createSync(recursive: true)
      ..writeAsStringSync('export {};\n');
    environment.buildDir.childFile('main.dart.33333333.mjs').createSync(recursive: true);

    final jsTarget = Dart2JSTarget(
      const JsCompilerConfig(webContentHash: true, sourceMaps: false),
      engineRevision: _kEngineRevision,
    );
    final String jsHash = computeTargetContentHash(<File>[mainJs])!;
    expect(
      jsTarget.getBuildConfig(environment)['mainJsPath'],
      'flutter_build/$jsHash/main.dart.js',
    );
    expect(jsTarget.buildFiles(environment).map((File f) => f.basename), <String>['main.dart.js']);

    final wasmTarget = Dart2WasmTarget(
      const WasmCompilerConfig(webContentHash: true, sourceMaps: false),
      const NoOpAnalytics(),
      engineRevision: _kEngineRevision,
    );
    final String wasmHash = computeTargetContentHash(<File>[mainWasm, mainMjs])!;
    final Map<String, Object?> wasmConfig = wasmTarget.getBuildConfig(environment);
    expect(wasmConfig['mainWasmPath'], 'flutter_build/$wasmHash/main.dart.wasm');
    expect(wasmConfig['jsSupportRuntimePath'], 'flutter_build/$wasmHash/main.dart.mjs');
    expect(
      wasmTarget.buildFiles(environment).map((File f) => f.basename),
      unorderedEquals(<String>['main.dart.wasm', 'main.dart.mjs']),
    );
  });

  test('updatePrecacheManifest marks flutter_build/<hash>/* as urlHashed with per-file hashes and excludes source maps', () {
    final File mainJs = environment.outputDir.childFile('flutter_build/a1b2c3d4/main.dart.js')
      ..createSync(recursive: true)
      ..writeAsStringSync('console.log("hello");\n//# sourceMappingURL=main.dart.js.map\n');
    final File partJs =
        environment.outputDir.childFile('flutter_build/a1b2c3d4/main.dart.js_1.part.js')
          ..createSync(recursive: true)
          ..writeAsStringSync('console.log("part1");\n');
    environment.outputDir.childFile('flutter_build/a1b2c3d4/main.dart.js.map')
      ..createSync(recursive: true)
      ..writeAsStringSync('{"version":3}');
    final File mainWasm = environment.outputDir.childFile('flutter_build/deadbeef/main.dart.wasm')
      ..createSync(recursive: true)
      ..writeAsBytesSync(_kMinimalWasmHeader);
    final File module1Wasm =
        environment.outputDir.childFile('flutter_build/deadbeef/main.dart_module1.wasm')
          ..createSync(recursive: true)
          ..writeAsBytesSync(<int>[..._kMinimalWasmHeader, 1]);
    final File mainMjs = environment.outputDir.childFile('flutter_build/deadbeef/main.dart.mjs')
      ..createSync(recursive: true)
      ..writeAsStringSync('export function main() {}\n');
    environment.outputDir.childFile('flutter_build/deadbeef/main.dart.wasm.map')
      ..createSync(recursive: true)
      ..writeAsStringSync('{"version":3}');
    final File unhashedInFlutterBuild = environment.outputDir.childFile('flutter_build/unhashed.js')
      ..createSync(recursive: true)
      ..writeAsStringSync('console.log("unhashed");\n');

    final File manifestFile = updatePrecacheManifest(
      environment.outputDir,
      enabled: true,
      useLocalCanvasKit: false,
    )!;
    final decoded = jsonDecode(manifestFile.readAsStringSync()) as Map<String, Object?>;
    final List<Map<String, Object?>> entries = (decoded['entries']! as List<Object?>)
        .cast<Map<String, Object?>>();

    final entriesByUrl = <String, Map<String, Object?>>{
      for (final Map<String, Object?> entry in entries) entry['url']! as String: entry,
    };
    expect(entriesByUrl.keys, <String>{
      'flutter_build/a1b2c3d4/main.dart.js',
      'flutter_build/a1b2c3d4/main.dart.js_1.part.js',
      'flutter_build/deadbeef/main.dart.mjs',
      'flutter_build/deadbeef/main.dart.wasm',
      'flutter_build/deadbeef/main.dart_module1.wasm',
      'flutter_build/unhashed.js',
    });

    for (final (String url, File file) in <(String, File)>[
      ('flutter_build/a1b2c3d4/main.dart.js', mainJs),
      ('flutter_build/a1b2c3d4/main.dart.js_1.part.js', partJs),
      ('flutter_build/deadbeef/main.dart.mjs', mainMjs),
      ('flutter_build/deadbeef/main.dart.wasm', mainWasm),
      ('flutter_build/deadbeef/main.dart_module1.wasm', module1Wasm),
    ]) {
      final Map<String, Object?> entry = entriesByUrl[url]!;
      expect(entry['urlHashed'], isTrue, reason: url);
      expect(entry['hash'], computeShortContentHash(file.readAsBytesSync()), reason: url);
      expect(entry['size'], file.lengthSync(), reason: url);
    }
    expect(entriesByUrl['flutter_build/unhashed.js']!['urlHashed'], isFalse);
    expect(
      entriesByUrl['flutter_build/unhashed.js']!['hash'],
      computeShortContentHash(unhashedInFlutterBuild.readAsBytesSync()),
    );
  });

  test('WebReleaseBundle build cleans up stale hashed files and flutter_build/ even when webContentHash is false', () async {
    environment.defines[kBuildMode] = 'release';
    environment.projectDir
        .childDirectory('web')
        .childFile('index.html')
        .createSync(recursive: true);
    environment.buildDir.childFile('main.dart.js').createSync(recursive: true);

    final File staleHashedJs = environment.outputDir.childFile('main.dart.11111111.js')
      ..createSync(recursive: true);
    final Directory staleFlutterBuildDir = environment.outputDir.childDirectory('flutter_build')
      ..createSync(recursive: true);
    staleFlutterBuildDir.childFile('deadbeef/main.dart.js').createSync(recursive: true);

    await WebReleaseBundle(
      <WebCompilerConfig>[const JsCompilerConfig()],
      const NoOpAnalytics(),
      engineRevision: _kEngineRevision,
    ).build(environment);

    expect(staleHashedJs, isNot(exists));
    expect(staleFlutterBuildDir, isNot(exists));
    expect(environment.outputDir.childFile('main.dart.js'), exists);
  });

  test('WebReleaseBundle hashes all physical assets, shaders, NOTICES, and manifests and injects manifest filenames into buildConfig when webContentHash is true', () async {
    environment.defines[kBuildMode] = 'release';
    environment.projectDir.childDirectory('web').createSync(recursive: true);
    environment.buildDir.childFile('main.dart.js').createSync(recursive: true);
    environment.outputDir.childFile('flutter_bootstrap.js')
      ..createSync(recursive: true)
      ..writeAsStringSync('_flutter.buildConfig = {"engineRevision":"abc","builds":[]};\n');
    environment.outputDir.childFile('index.html')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        '<script>_flutter.buildConfig = {"engineRevision":"abc","builds":[]};</script>\n',
      );

    // Create a pubspec.yaml with assets, variants, shaders, fonts, and notices.
    environment.projectDir.childFile('pubspec.yaml').writeAsStringSync('''
name: my_app
flutter:
  assets:
    - images/logo.png
    - images/2.0x/logo.png
    - NOTICES
    - nested/NOTICES
    - shaders/ink_sparkle.frag
    - custom/blur.FRAG
    - fonts/my_font.ttf
    - images/100%_deal.png
  fonts:
    - family: MyFont
      fonts:
        - asset: fonts/my_font.ttf
''');

    final File logo = environment.projectDir.childDirectory('images').childFile('logo.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(<int>[1, 2, 3, 4]);
    environment.projectDir.childDirectory('images').childDirectory('2.0x').childFile('logo.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(<int>[1, 2, 3, 4, 5]);
    environment.projectDir.childFile('NOTICES')
      ..createSync(recursive: true)
      ..writeAsStringSync('Root license notices');
    environment.projectDir.childDirectory('nested').childFile('NOTICES')
      ..createSync(recursive: true)
      ..writeAsStringSync('Nested notices');
    environment.projectDir.childDirectory('shaders').childFile('ink_sparkle.frag')
      ..createSync(recursive: true)
      ..writeAsStringSync('void main() {}');
    environment.projectDir.childDirectory('custom').childFile('blur.FRAG')
      ..createSync(recursive: true)
      ..writeAsStringSync('void main() {}');
    environment.projectDir.childDirectory('fonts').childFile('my_font.ttf')
      ..createSync(recursive: true)
      ..writeAsBytesSync(<int>[10, 20, 30]);
    environment.projectDir.childDirectory('images').childFile('100%_deal.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(<int>[99, 100]);

    const logoHash = '9f64a747'; // sha256 of [1,2,3,4]
    const logo2xHash = '74f81fe1'; // sha256 of [1,2,3,4,5]
    const fontHash = '6951bbd9'; // sha256 of [10,20,30]
    const dealHash = '21e721c3'; // sha256 of [99,100]
    const nestedNoticesHash = '642c7c36'; // sha256 of 'Nested notices'
    final String shaderHash = crypto.sha256
        .convert('void main() {}'.codeUnits)
        .toString()
        .substring(0, 8);

    await WebReleaseBundle(
      <WebCompilerConfig>[const JsCompilerConfig(webContentHash: true)],
      const NoOpAnalytics(),
      engineRevision: _kEngineRevision,
    ).build(environment);

    final Directory assetsDir = environment.outputDir.childDirectory('assets');

    // Hashed assets (including shaders and NOTICES)
    expect(assetsDir.childDirectory('images').childFile('logo.$logoHash.png').existsSync(), true);
    expect(assetsDir.childDirectory('images').childFile('logo.png').existsSync(), false);
    expect(
      assetsDir
          .childDirectory('images')
          .childDirectory('2.0x')
          .childFile('logo.$logo2xHash.png')
          .existsSync(),
      true,
    );
    expect(assetsDir.childDirectory('fonts').childFile('my_font.$fontHash.ttf').existsSync(), true);
    expect(
      assetsDir.childDirectory('images').childFile('100%25_deal.$dealHash.png').existsSync(),
      true,
    );
    expect(
      assetsDir.childDirectory('nested').childFile('NOTICES.$nestedNoticesHash').existsSync(),
      true,
    );
    expect(
      assetsDir.childDirectory('shaders').childFile('ink_sparkle.$shaderHash.frag').existsSync(),
      true,
    );
    expect(assetsDir.childDirectory('shaders').childFile('ink_sparkle.frag').existsSync(), false);
    expect(
      assetsDir.childDirectory('custom').childFile('blur.$shaderHash.FRAG').existsSync(),
      true,
    );
    expect(assetsDir.childDirectory('custom').childFile('blur.FRAG').existsSync(), false);
    expect(assetsDir.childFile('NOTICES').existsSync(), false);
    expect(assetsDir.childFile('NOTICES.Z').existsSync(), false);

    // Un-hashed manifest files must be removed and replaced by content-hashed manifest files
    expect(assetsDir.childFile('AssetManifest.bin').existsSync(), false);
    expect(assetsDir.childFile('AssetManifest.bin.json').existsSync(), false);
    expect(assetsDir.childFile('FontManifest.json').existsSync(), false);

    final List<File> rootAssetFiles = assetsDir.listSync().whereType<File>().toList();
    final File assetManifestBin = rootAssetFiles.singleWhere(
      (File f) => RegExp(r'^AssetManifest\.[0-9a-f]{8}\.bin$').hasMatch(f.basename),
    );
    final File assetManifestBinJson = rootAssetFiles.singleWhere(
      (File f) => RegExp(r'^AssetManifest\.bin\.[0-9a-f]{8}\.json$').hasMatch(f.basename),
    );
    final File fontManifest = rootAssetFiles.singleWhere(
      (File f) => RegExp(r'^FontManifest\.[0-9a-f]{8}\.json$').hasMatch(f.basename),
    );

    // Verify _flutter.buildConfig in flutter_bootstrap.js and index.html received the hashed manifest filenames and extraAssets
    final String bootstrapContent = environment.outputDir
        .childFile('flutter_bootstrap.js')
        .readAsStringSync();
    expect(bootstrapContent, contains('"assetManifest":"${assetManifestBinJson.basename}"'));
    expect(bootstrapContent, contains('"fontManifest":"${fontManifest.basename}"'));
    expect(bootstrapContent, contains('"extraAssets":{'));
    expect(bootstrapContent, contains('"AssetManifest.bin":"${assetManifestBin.basename}"'));
    expect(bootstrapContent, contains('"FontManifest.json":"${fontManifest.basename}"'));
    final String indexHtmlContent = environment.outputDir
        .childFile('index.html')
        .readAsStringSync();
    expect(indexHtmlContent, contains('"assetManifest":"${assetManifestBinJson.basename}"'));
    expect(indexHtmlContent, contains('"fontManifest":"${fontManifest.basename}"'));

    // Decode AssetManifest.bin and verify variant mappings (stored as Uri.decodeFull paths,
    // without non-manifest SDK files like FontManifest.json or AssetManifest.bin)
    final Uint8List rawBytes = assetManifestBin.readAsBytesSync();
    final decodedManifest =
        const StandardMessageCodec().decodeMessage(ByteData.sublistView(rawBytes))!
            as Map<Object?, Object?>;
    expect(decodedManifest.containsKey('FontManifest.json'), isFalse);
    expect(decodedManifest.containsKey('AssetManifest.bin'), isFalse);
    expect(decodedManifest.containsKey('NOTICES.Z'), isFalse);
    final List<Map<Object?, Object?>> logoVariants =
        (decodedManifest['images/logo.png']! as List<Object?>).cast<Map<Object?, Object?>>();
    expect(logoVariants, hasLength(2));
    expect(logoVariants[0]['asset'], 'images/logo.$logoHash.png');
    expect(logoVariants[1]['asset'], 'images/2.0x/logo.$logo2xHash.png');
    expect(logoVariants[1]['dpr'], 2.0);
    final List<Map<Object?, Object?>> dealVariants =
        (decodedManifest['images/100%_deal.png']! as List<Object?>).cast<Map<Object?, Object?>>();
    expect(dealVariants[0]['asset'], 'images/100%_deal.$dealHash.png');

    // Verify AssetManifest.bin.json decodes to the exact same clean manifest
    final Object? binJsonDecoded = json.decode(assetManifestBinJson.readAsStringSync());
    final binJsonBytes = ByteData.sublistView(base64.decode(binJsonDecoded! as String));
    final manifestFromBinJson =
        const StandardMessageCodec().decodeMessage(binJsonBytes)! as Map<Object?, Object?>;
    expect(manifestFromBinJson.containsKey('FontManifest.json'), isFalse);
    expect(manifestFromBinJson.containsKey('AssetManifest.bin'), isFalse);
    expect(manifestFromBinJson.containsKey('NOTICES.Z'), isFalse);
    final List<Map<Object?, Object?>> logoVariantsFromBinJson =
        (manifestFromBinJson['images/logo.png']! as List<Object?>).cast<Map<Object?, Object?>>();
    expect(logoVariantsFromBinJson[0]['asset'], 'images/logo.$logoHash.png');

    // Verify FontManifest.json rewriting
    final decodedFonts = json.decode(fontManifest.readAsStringSync()) as List<dynamic>;
    expect(decodedFonts, hasLength(1));
    final fontMap = decodedFonts.first as Map<String, dynamic>;
    expect(fontMap['family'], 'MyFont');
    final List<Map<String, dynamic>> fontEntries = (fontMap['fonts'] as List<dynamic>)
        .cast<Map<String, dynamic>>();
    expect(fontEntries[0]['asset'], 'fonts/my_font.$fontHash.ttf');

    // Verify flutter_assets.d references the hashed paths
    final File depfile = environment.buildDir.childFile('flutter_assets.d');
    expect(depfile.existsSync(), true);
    expect(depfile.readAsStringSync(), contains('logo.$logoHash.png'));
    expect(depfile.readAsStringSync(), contains('logo.$logo2xHash.png'));
    expect(depfile.readAsStringSync(), contains('my_font.$fontHash.ttf'));
    expect(depfile.readAsStringSync(), contains(assetManifestBinJson.basename));
    expect(depfile.readAsStringSync(), contains(fontManifest.basename));

    // Test stale asset cleanup on rebuild: modify logo content
    logo.writeAsBytesSync(<int>[5, 6, 7, 8]);
    const newLogoHash = '55e5509f'; // sha256 of [5,6,7,8]

    await WebReleaseBundle(
      <WebCompilerConfig>[const JsCompilerConfig(webContentHash: true)],
      const NoOpAnalytics(),
      engineRevision: _kEngineRevision,
    ).build(environment);

    expect(
      assetsDir.childDirectory('images').childFile('logo.$newLogoHash.png').existsSync(),
      true,
    );
    expect(assetsDir.childDirectory('images').childFile('logo.$logoHash.png').existsSync(), false);
  });

  test(
    'WebReleaseBundle leaves assets and manifests unhashed when webContentHash is false',
    () async {
      environment.defines[kBuildMode] = 'release';
      environment.projectDir.childDirectory('web').createSync(recursive: true);
      environment.buildDir.childFile('main.dart.js').createSync(recursive: true);

      environment.projectDir.childFile('pubspec.yaml').writeAsStringSync('''
name: my_app
flutter:
  assets:
    - images/logo.png
''');

      environment.projectDir.childDirectory('images').childFile('logo.png')
        ..createSync(recursive: true)
        ..writeAsBytesSync(<int>[1, 2, 3, 4]);

      await WebReleaseBundle(
        <WebCompilerConfig>[const JsCompilerConfig()],
        const NoOpAnalytics(),
        engineRevision: _kEngineRevision,
      ).build(environment);

      final Directory assetsDir = environment.outputDir.childDirectory('assets');
      expect(assetsDir.childDirectory('images').childFile('logo.png').existsSync(), true);
      expect(assetsDir.childDirectory('images').childFile('logo.9f64a747.png').existsSync(), false);
    },
  );
  test('WebTemplatedFiles populates wasmHashes with CanvasKit/Skwasm SDK wasm files only and excludes app wasm modules', () async {
    environment.projectDir.childDirectory('web').createSync(recursive: true);
    final canvasKitBytes = <int>[0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x01];
    final skwasmBytes = <int>[0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x02];
    final Directory sdkCanvasKitDir = environment.fileSystem
        .directory(environment.artifacts.getHostArtifact(HostArtifact.flutterWebSdk).path)
        .childDirectory('canvaskit');
    sdkCanvasKitDir.childFile('canvaskit.wasm')
      ..createSync(recursive: true)
      ..writeAsBytesSync(canvasKitBytes);
    sdkCanvasKitDir.childFile('skwasm.wasm')
      ..createSync(recursive: true)
      ..writeAsBytesSync(skwasmBytes);

    // App `.wasm` files in buildDir and outputDir must NOT be added to wasmHashes.
    environment.buildDir.childFile('main.dart.wasm')
      ..createSync(recursive: true)
      ..writeAsBytesSync(_kMinimalWasmHeader);
    environment.buildDir.childFile('main.dart_module1.wasm')
      ..createSync(recursive: true)
      ..writeAsBytesSync(_kMinimalWasmHeader);
    environment.buildDir.childFile('main.dart.mjs').createSync(recursive: true);
    environment.outputDir.childFile('main.dart.wasm')
      ..createSync(recursive: true)
      ..writeAsBytesSync(_kMinimalWasmHeader);

    final wasmTarget = Dart2WasmTarget(
      const WasmCompilerConfig(webContentHash: true),
      const NoOpAnalytics(),
      engineRevision: _kEngineRevision,
    );
    final targetWithCompileTargets = WebTemplatedFiles(
      <Map<String, Object?>>[],
      compileTargets: <Dart2WebTarget>[wasmTarget],
      engineRevision: _kEngineRevision,
    );
    final targetWithoutCompileTargets = WebTemplatedFiles(
      <Map<String, Object?>>[],
      engineRevision: _kEngineRevision,
    );

    final expectedCanvasKitHash = crypto.sha256.convert(canvasKitBytes).toString();
    final expectedSkwasmHash = crypto.sha256.convert(skwasmBytes).toString();
    for (final target in <WebTemplatedFiles>[
      targetWithCompileTargets,
      targetWithoutCompileTargets,
    ]) {
      final String configString = target.buildConfigString(environment);
      expect(configString, contains('"canvaskit.wasm":"$expectedCanvasKitHash"'));
      expect(configString, contains('"skwasm.wasm":"$expectedSkwasmHash"'));
      expect(configString, isNot(contains('"main.dart.wasm":')));
      expect(configString, isNot(contains('"main.dart_module1.wasm":')));
    }
  });

  test(
    'Dart2JSTarget getBuildConfig safely returns defaultName when buildDir does not exist',
    () async {
      final jsTarget = Dart2JSTarget(
        const JsCompilerConfig(webContentHash: true),
        engineRevision: _kEngineRevision,
      );
      // environment.buildDir does not exist yet.
      final Map<String, Object?> config = jsTarget.getBuildConfig(environment);
      expect(config['mainJsPath'], 'main.dart.js');
    },
  );

  test('Dart2JSTarget buildFiles does not match .part.js.map when sourceMaps is false', () async {
    final jsTarget = Dart2JSTarget(
      const JsCompilerConfig(sourceMaps: false),
      engineRevision: _kEngineRevision,
    );
    environment.buildDir.childFile('main.dart.js').createSync(recursive: true);
    environment.buildDir.childFile('main.dart.js_1.part.js').createSync(recursive: true);
    environment.buildDir.childFile('main.dart.js_1.part.js.map').createSync(recursive: true);

    final List<String> fileNames = jsTarget
        .buildFiles(environment)
        .map((File f) => f.basename)
        .toList();
    expect(fileNames, contains('main.dart.js'));
    expect(fileNames, contains('main.dart.js_1.part.js'));
    expect(fileNames, isNot(contains('main.dart.js_1.part.js.map')));
  });

  test('WebReleaseBundle build cleans up stale deferred part files', () async {
    environment.defines[kBuildMode] = 'release';
    environment.projectDir
        .childDirectory('web')
        .childFile('index.html')
        .createSync(recursive: true);
    environment.buildDir.childFile('main.dart.js').createSync(recursive: true);

    final File stalePartJs = environment.outputDir.childFile('main.dart.js_1.part.js')
      ..createSync(recursive: true);
    final File stalePartMap = environment.outputDir.childFile('main.dart.js_1.part.js.map')
      ..createSync(recursive: true);

    await WebReleaseBundle(
      <WebCompilerConfig>[const JsCompilerConfig()],
      const NoOpAnalytics(),
      engineRevision: _kEngineRevision,
    ).build(environment);

    expect(stalePartJs, isNot(exists));
    expect(stalePartMap, isNot(exists));
    expect(environment.outputDir.childFile('main.dart.js'), exists);
  });

  test('WebServiceWorker emits precache_manifest.json and excludes non-runtime bloat when webContentHash is true', () async {
    const indexBytes = <int>[1, 2, 3, 4];
    const bootstrapBytes = <int>[5, 6, 7, 8, 9];
    const mainJsBytes = <int>[10, 20, 30, 40, 50, 60];
    const partJsBytes = <int>[15, 25, 35];
    const logoBytes = <int>[70, 80, 90];
    const manifestBinBytes = <int>[11, 22, 33];
    const extensionlessAssetBytes = <int>[44, 55, 66];
    const targetDirHash = 'a1b2c3d4';

    final String indexHash = crypto.sha256.convert(indexBytes).toString().substring(0, 8);
    final String bootstrapHash = crypto.sha256.convert(bootstrapBytes).toString().substring(0, 8);
    final String mainJsHash = crypto.sha256.convert(mainJsBytes).toString().substring(0, 8);
    final String partJsHash = crypto.sha256.convert(partJsBytes).toString().substring(0, 8);
    final String logoHash = crypto.sha256.convert(logoBytes).toString().substring(0, 8);
    final String manifestBinHash = crypto.sha256
        .convert(manifestBinBytes)
        .toString()
        .substring(0, 8);
    final String extensionlessHash = crypto.sha256
        .convert(extensionlessAssetBytes)
        .toString()
        .substring(0, 8);

    environment.outputDir.childFile('index.html')
      ..createSync(recursive: true)
      ..writeAsBytesSync(indexBytes);
    environment.outputDir.childFile('flutter_bootstrap.js')
      ..createSync(recursive: true)
      ..writeAsBytesSync(bootstrapBytes);
    environment.outputDir.childFile('flutter_build/$targetDirHash/main.dart.js')
      ..createSync(recursive: true)
      ..writeAsBytesSync(mainJsBytes);
    environment.outputDir.childFile('flutter_build/$targetDirHash/main.dart.js_1.part.js')
      ..createSync(recursive: true)
      ..writeAsBytesSync(partJsBytes);
    environment.outputDir.childFile('assets/images/logo.$logoHash.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(logoBytes);
    environment.outputDir.childFile('assets/AssetManifest.bin')
      ..createSync(recursive: true)
      ..writeAsBytesSync(manifestBinBytes);
    environment.outputDir.childFile('assets/RAW_DATA.$extensionlessHash')
      ..createSync(recursive: true)
      ..writeAsBytesSync(extensionlessAssetBytes);

    // Non-runtime files that must be excluded from precache_manifest.json:
    environment.outputDir.childFile('flutter_build/$targetDirHash/main.dart.js.map')
      ..createSync(recursive: true)
      ..writeAsStringSync('{}');
    environment.outputDir.childFile('flutter_build/$targetDirHash/main.dart.js_1.part.js.map')
      ..createSync(recursive: true)
      ..writeAsStringSync('{}');
    environment.outputDir.childFile('main.dart.wasm.symbols')
      ..createSync(recursive: true)
      ..writeAsStringSync('symbols');
    environment.outputDir.childFile('main.dart.js.info.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{}');
    environment.outputDir.childFile('.last_build_id')
      ..createSync(recursive: true)
      ..writeAsStringSync('build-id');
    environment.outputDir.childFile('canvaskit/canvaskit.wasm')
      ..createSync(recursive: true)
      ..writeAsBytesSync(<int>[0, 97, 115, 109]);

    final target = WebServiceWorker(
      environment.fileSystem,
      const <WebCompilerConfig>[JsCompilerConfig(webContentHash: true)],
      const NoOpAnalytics(),
      environment.artifacts,
      engineRevision: _kEngineRevision,
    );
    await target.build(environment);

    final File manifestFile = environment.outputDir.childFile('precache_manifest.json');
    expect(manifestFile, exists);

    final decoded = jsonDecode(manifestFile.readAsStringSync()) as Map<String, Object?>;
    expect(decoded['version'], 1);

    final entries = decoded['entries']! as List<Object?>;
    expect(entries, <Map<String, Object>>[
      <String, Object>{
        'url': 'assets/AssetManifest.bin',
        'hash': manifestBinHash,
        'size': manifestBinBytes.length,
        'urlHashed': false,
      },
      <String, Object>{
        'url': 'assets/RAW_DATA.$extensionlessHash',
        'hash': extensionlessHash,
        'size': extensionlessAssetBytes.length,
        'urlHashed': true,
      },
      <String, Object>{
        'url': 'assets/images/logo.$logoHash.png',
        'hash': logoHash,
        'size': logoBytes.length,
        'urlHashed': true,
      },
      <String, Object>{
        'url': 'flutter_bootstrap.js',
        'hash': bootstrapHash,
        'size': bootstrapBytes.length,
        'urlHashed': false,
      },
      <String, Object>{
        'url': 'flutter_build/$targetDirHash/main.dart.js',
        'hash': mainJsHash,
        'size': mainJsBytes.length,
        'urlHashed': true,
      },
      <String, Object>{
        'url': 'flutter_build/$targetDirHash/main.dart.js_1.part.js',
        'hash': partJsHash,
        'size': partJsBytes.length,
        'urlHashed': true,
      },
      <String, Object>{
        'url': 'index.html',
        'hash': indexHash,
        'size': indexBytes.length,
        'urlHashed': false,
      },
    ]);

    final File serviceWorkerFile = environment.outputDir.childFile('flutter_service_worker.js');
    expect(serviceWorkerFile, exists);
    expect(serviceWorkerFile.readAsStringSync(), contains('self.registration.unregister()'));
    expect(serviceWorkerFile.readAsStringSync(), contains("'flutter-app-cache'"));

    final File serviceWorkerDepfile = environment.buildDir.childFile('service_worker.d');
    expect(serviceWorkerDepfile, exists);
    expect(serviceWorkerDepfile.readAsStringSync(), contains('flutter_service_worker.js'));
    expect(serviceWorkerDepfile.readAsStringSync(), contains('precache_manifest.json:'));
  });

  test(
    'WebServiceWorker preserves custom web/flutter_service_worker.js when present in project',
    () async {
      environment.projectDir.childDirectory('web').childFile('flutter_service_worker.js')
        ..createSync(recursive: true)
        ..writeAsStringSync('// custom user service worker');
      final File outputServiceWorker = environment.outputDir.childFile('flutter_service_worker.js')
        ..createSync(recursive: true)
        ..writeAsStringSync('// custom user service worker');

      final target = WebServiceWorker(
        environment.fileSystem,
        const <WebCompilerConfig>[JsCompilerConfig()],
        const NoOpAnalytics(),
        environment.artifacts,
        engineRevision: _kEngineRevision,
      );
      await target.build(environment);

      expect(outputServiceWorker.readAsStringSync(), '// custom user service worker');
      final File serviceWorkerDepfile = environment.buildDir.childFile('service_worker.d');
      expect(serviceWorkerDepfile, exists);
      expect(serviceWorkerDepfile.readAsStringSync(), isNot(contains('flutter_service_worker.js')));
    },
  );

  test('WebServiceWorker includes canvaskit in precache_manifest.json when kUseLocalCanvasKitFlag is true', () async {
    environment.defines[kUseLocalCanvasKitFlag] = 'true';

    const wasmBytes = <int>[0, 97, 115, 109];
    final String wasmHash = crypto.sha256.convert(wasmBytes).toString().substring(0, 8);
    environment.outputDir.childFile('canvaskit/canvaskit.wasm')
      ..createSync(recursive: true)
      ..writeAsBytesSync(wasmBytes);

    final target = WebServiceWorker(
      environment.fileSystem,
      const <WebCompilerConfig>[JsCompilerConfig(webContentHash: true)],
      const NoOpAnalytics(),
      environment.artifacts,
      engineRevision: _kEngineRevision,
    );
    await target.build(environment);

    final File manifestFile = environment.outputDir.childFile('precache_manifest.json');
    final decoded = jsonDecode(manifestFile.readAsStringSync()) as Map<String, Object?>;
    expect(decoded['entries'], <Map<String, Object>>[
      <String, Object>{
        'url': 'canvaskit/canvaskit.wasm',
        'hash': wasmHash,
        'size': wasmBytes.length,
        'urlHashed': false,
      },
    ]);
  });

  test(
    'WebServiceWorker deletes stale precache_manifest.json when webContentHash is false',
    () async {
      final File staleManifest = environment.outputDir.childFile('precache_manifest.json')
        ..createSync(recursive: true)
        ..writeAsStringSync('{"version":1,"entries":[]}');

      final target = WebServiceWorker(
        environment.fileSystem,
        const <WebCompilerConfig>[JsCompilerConfig()],
        const NoOpAnalytics(),
        environment.artifacts,
        engineRevision: _kEngineRevision,
      );
      await target.build(environment);

      expect(staleManifest, isNot(exists));
      expect(environment.buildDir.childFile('service_worker.d'), exists);
    },
  );

  test('injectManifestBuildConfig handles custom _flutter.buildConfig without trailing semicolon or with }; inside string literals', () async {
    final File bootstrapFile = environment.outputDir.childFile('flutter_bootstrap.js')
      ..createSync(recursive: true)
      ..writeAsStringSync('''
_flutter.buildConfig = {
  "engineRevision": "abc",
  "customLiteral": "value with }; inside string",
  "builds": [
    {
      "compileTarget": "dart2js",
      "mainJsPath": "main.dart.12345678.js"
    }
  ]
}
_flutter.loader.load({
  onEntrypointLoaded: async function(engineInitializer) {
    const appRunner = await engineInitializer.initializeEngine();
    await appRunner.runApp();
  }
});
''');

    injectManifestBuildConfig(
      environment.outputDir,
      const WebAssetHashResult(
        renamedFiles: <String, File>{},
        assetManifestBinJson: 'AssetManifest.bin.deadbeef.json',
        fontManifestJson: 'FontManifest.cafebabe.json',
      ),
    );

    final String updated = bootstrapFile.readAsStringSync();
    expect(updated, contains('"assetManifest":"AssetManifest.bin.deadbeef.json"'));
    expect(updated, contains('"fontManifest":"FontManifest.cafebabe.json"'));
    expect(updated, contains('"customLiteral":"value with }; inside string"'));
    expect(updated, contains('_flutter.loader.load({'));
  });

  test('WebReleaseBundle includes templated index.html and flutter_bootstrap.js in inputs and outputs only when webContentHash is true', () async {
    final hashedBundle = WebReleaseBundle(
      const <WebCompilerConfig>[JsCompilerConfig(webContentHash: true)],
      const NoOpAnalytics(),
      engineRevision: _kEngineRevision,
    );
    final unhashedBundle = WebReleaseBundle(
      const <WebCompilerConfig>[JsCompilerConfig()],
      const NoOpAnalytics(),
      engineRevision: _kEngineRevision,
    );

    final File indexHtml = environment.outputDir.childFile('index.html')
      ..createSync(recursive: true);
    final File bootstrapJs = environment.outputDir.childFile('flutter_bootstrap.js')
      ..createSync(recursive: true);

    final Set<String> hashedInputPaths = hashedBundle
        .resolveInputs(environment)
        .sources
        .map((File f) => f.path)
        .toSet();
    final Set<String> hashedOutputPaths = hashedBundle
        .resolveOutputs(environment)
        .sources
        .map((File f) => f.path)
        .toSet();
    expect(hashedInputPaths, containsAll(<String>[indexHtml.path, bootstrapJs.path]));
    expect(hashedOutputPaths, containsAll(<String>[indexHtml.path, bootstrapJs.path]));

    final Set<String> unhashedInputBasenames = unhashedBundle
        .resolveInputs(environment)
        .sources
        .map((File f) => f.basename)
        .toSet();
    final Set<String> unhashedOutputBasenames = unhashedBundle
        .resolveOutputs(environment)
        .sources
        .map((File f) => f.basename)
        .toSet();
    expect(unhashedInputBasenames, isNot(contains('index.html')));
    expect(unhashedInputBasenames, isNot(contains('flutter_bootstrap.js')));
    expect(unhashedOutputBasenames, isNot(contains('index.html')));
    expect(unhashedOutputBasenames, isNot(contains('flutter_bootstrap.js')));
  });

  test('hashWebAssets produces identical manifest hashes regardless of file creation order', () {
    final ByteData? initialBin = const StandardMessageCodec().encodeMessage(<Object?, Object?>{
      'assets/logo.png': <Object?>[
        <Object?, Object?>{'asset': 'assets/logo.png'},
      ],
    });
    final Uint8List initialBinBytes = initialBin!.buffer.asUint8List(
      initialBin.offsetInBytes,
      initialBin.lengthInBytes,
    );

    final Directory dirA = environment.outputDir.childDirectory('dirA/assets')
      ..createSync(recursive: true);
    dirA.childFile('logo.png')
      ..createSync(recursive: true)
      ..writeAsStringSync('logo');
    dirA.childFile('shaders/stretch_effect.frag')
      ..createSync(recursive: true)
      ..writeAsStringSync('stretch');
    dirA.childFile('shaders/ink_sparkle.frag')
      ..createSync(recursive: true)
      ..writeAsStringSync('sparkle');
    dirA.childFile('AssetManifest.bin').writeAsBytesSync(initialBinBytes);
    dirA.childFile('AssetManifest.bin.json').writeAsStringSync('""');

    final Directory dirB = environment.outputDir.childDirectory('dirB/assets')
      ..createSync(recursive: true);
    dirB.childFile('logo.png')
      ..createSync(recursive: true)
      ..writeAsStringSync('logo');
    dirB.childFile('shaders/ink_sparkle.frag')
      ..createSync(recursive: true)
      ..writeAsStringSync('sparkle');
    dirB.childFile('shaders/stretch_effect.frag')
      ..createSync(recursive: true)
      ..writeAsStringSync('stretch');
    dirB.childFile('AssetManifest.bin').writeAsBytesSync(initialBinBytes);
    dirB.childFile('AssetManifest.bin.json').writeAsStringSync('""');

    final WebAssetHashResult resultA = hashWebAssets(dirA);
    final WebAssetHashResult resultB = hashWebAssets(dirB);

    expect(resultA.assetManifestBinJson, equals(resultB.assetManifestBinJson));
    expect(
      dirA.childFile(resultA.assetManifestBinJson!).readAsStringSync(),
      equals(dirB.childFile(resultB.assetManifestBinJson!).readAsStringSync()),
    );
    expect(resultA.extraAssets, equals(resultB.extraAssets));
  });

  test('injectManifestBuildConfig throws ToolExit when _flutter.buildConfig is malformed JSON or missing from flutter_bootstrap.js', () {
    const hashResult = WebAssetHashResult(
      renamedFiles: <String, File>{},
      assetManifestBinJson: 'AssetManifest.bin.deadbeef.json',
    );

    // 1. Missing _flutter.buildConfig in flutter_bootstrap.js
    final File bootstrapFile = environment.outputDir.childFile('flutter_bootstrap.js')
      ..createSync(recursive: true)
      ..writeAsStringSync('_flutter.loader.load();\n');
    expect(
      () => injectManifestBuildConfig(environment.outputDir, hashResult),
      throwsToolExit(message: 'Failed to inject content-hashed "assetManifest"'),
    );

    // 2. Malformed _flutter.buildConfig (non-JSON JS expression)
    bootstrapFile.writeAsStringSync('_flutter.buildConfig = { engineRevision: "unquotedKey" };\n');
    expect(
      () => injectManifestBuildConfig(environment.outputDir, hashResult),
      throwsToolExit(message: '"_flutter.buildConfig" is not valid JSON'),
    );

    // 2b. Single-quoted and backtick string literals containing '{' inside
    // _flutter.buildConfig should be skipped by brace matching so the outer
    // closing '}' is matched and JSON decoding throws "is not valid JSON"
    // rather than "could not find matching closing brace".
    bootstrapFile.writeAsStringSync(
      '_flutter.buildConfig = { \'note\': \'unmatched { in single quotes\', "builds": [] };\n',
    );
    expect(
      () => injectManifestBuildConfig(environment.outputDir, hashResult),
      throwsToolExit(message: '"_flutter.buildConfig" is not valid JSON'),
    );
    bootstrapFile.writeAsStringSync(
      '_flutter.buildConfig = { `note`: `unmatched { in backticks`, "builds": [] };\n',
    );
    expect(
      () => injectManifestBuildConfig(environment.outputDir, hashResult),
      throwsToolExit(message: '"_flutter.buildConfig" is not valid JSON'),
    );

    // 3. HTML/JS comments mentioning _flutter.buildConfig in index.html and
    // flutter_bootstrap.js do not cause false-positive ToolExit
    environment.outputDir.childFile('index.html')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        '<!-- Note: _flutter.buildConfig is configured in flutter_bootstrap.js -->\n'
        '<script src="flutter_bootstrap.js" async></script>\n',
      );
    bootstrapFile.writeAsStringSync(
      '// Example: _flutter.buildConfig = { invalid: json };\n'
      '_flutter.buildConfig = {"engineRevision":"abc","builds":[]};\n',
    );
    injectManifestBuildConfig(environment.outputDir, hashResult);
    expect(
      bootstrapFile.readAsStringSync(),
      contains('"assetManifest":"AssetManifest.bin.deadbeef.json"'),
    );
  });

  test('WebTemplatedFiles emits _flutter.supportsDart2Wasm from main.dart.support.js for dart2wasm builds and remains compatible with injectManifestBuildConfig', () {
    const supportExpression =
        '(WebAssembly.validate(new Uint8Array([0,97,115,109,1,0,0,0,1,5,1,95,1,120,0])))';
    environment.buildDir.childFile('main.dart.support.js')
      ..createSync(recursive: true)
      ..writeAsStringSync('$supportExpression\n');

    final wasmTarget = Dart2WasmTarget(
      const WasmCompilerConfig(),
      const NoOpAnalytics(),
      engineRevision: _kEngineRevision,
    );
    final templatedWithWasm = WebTemplatedFiles(
      <Map<String, Object?>>[],
      compileTargets: <Dart2WebTarget>[wasmTarget],
      engineRevision: _kEngineRevision,
    );
    expect(
      templatedWithWasm.inputs,
      contains(const Source.pattern('{BUILD_DIR}/main.dart.support.js', optional: true)),
    );

    final String wasmConfigString = templatedWithWasm.buildConfigString(environment);
    expect(wasmConfigString, contains('_flutter.supportsDart2Wasm = $supportExpression;\n'));

    // Verify --web-content-hash manifest injection succeeds alongside _flutter.supportsDart2Wasm.
    final File bootstrapFile = environment.outputDir.childFile('flutter_bootstrap.js')
      ..createSync(recursive: true)
      ..writeAsStringSync(wasmConfigString);
    const hashResult = WebAssetHashResult(
      renamedFiles: <String, File>{},
      assetManifestBinJson: 'AssetManifest.bin.deadbeef.json',
    );
    injectManifestBuildConfig(environment.outputDir, hashResult);
    final String rewrittenBootstrap = bootstrapFile.readAsStringSync();
    expect(rewrittenBootstrap, contains('"assetManifest":"AssetManifest.bin.deadbeef.json"'));
    expect(rewrittenBootstrap, contains('_flutter.supportsDart2Wasm = $supportExpression;'));

    // A dart2js-only build (including one with a dry-run Dart2WasmTarget) must not emit
    // _flutter.supportsDart2Wasm or track main.dart.support.js in inputs even if a stale
    // main.dart.support.js exists in buildDir.
    final jsTarget = Dart2JSTarget(const JsCompilerConfig(), engineRevision: _kEngineRevision);
    final dryRunWasmTarget = Dart2WasmTarget(
      const WasmCompilerConfig(dryRun: true),
      const NoOpAnalytics(),
      engineRevision: _kEngineRevision,
    );
    final templatedWithJsOnly = WebTemplatedFiles(
      <Map<String, Object?>>[],
      compileTargets: <Dart2WebTarget>[jsTarget, dryRunWasmTarget],
      engineRevision: _kEngineRevision,
    );
    expect(
      templatedWithJsOnly.inputs,
      isNot(contains(const Source.pattern('{BUILD_DIR}/main.dart.support.js', optional: true))),
    );
    expect(
      templatedWithJsOnly.buildConfigString(environment),
      isNot(contains('_flutter.supportsDart2Wasm')),
    );
  });

  test('WebReleaseBundle propagates engineRevision to Dart2JSTarget and WebTemplatedFiles', () {
    final fileSystem = MemoryFileSystem.test();
    final testEnvironment = Environment.test(
      fileSystem.currentDirectory,
      projectDir: fileSystem.currentDirectory.childDirectory('foo'),
      outputDir: fileSystem.currentDirectory.childDirectory('bar'),
      fileSystem: fileSystem,
      logger: BufferLogger.test(),
      artifacts: Artifacts.test(),
      featureFlags: TestFeatureFlags(isRecordUseEnabled: true),
      processManager: FakeProcessManager.any(),
    );
    testEnvironment.buildDir.createSync(recursive: true);

    final releaseBundle = WebReleaseBundle(
      <WebCompilerConfig>[const JsCompilerConfig()],
      const NoOpAnalytics(),
      engineRevision: 'local-engine-git-rev',
    );
    final jsTarget = releaseBundle.compileTargets.single as Dart2JSTarget;
    expect(
      jsTarget.computeDartDefines(testEnvironment),
      contains(
        'FLUTTER_WEB_CANVASKIT_URL=https://www.gstatic.com/flutter-canvaskit/local-engine-git-rev/',
      ),
    );

    final WebTemplatedFiles templatedFiles = releaseBundle.dependencies
        .whereType<WebTemplatedFiles>()
        .single;
    expect(
      templatedFiles.buildConfigString(testEnvironment),
      contains('"engineRevision":"local-engine-git-rev"'),
    );
  });

  group('FlutterBuildSystem webContentHash transitions', () {
    late FlutterBuildSystem buildSystem;

    void setUpWebProject({Directory? projectDir, Directory? outputDir}) {
      final Directory resolvedProjectDir = projectDir ?? fs.currentDirectory.childDirectory('foo');
      final Directory resolvedOutputDir = outputDir ?? fs.currentDirectory.childDirectory('bar');
      fs.file('bin/cache/engine.stamp').createSync(recursive: true);
      fs
          .file('packages/flutter_tools/lib/src/build_system/targets/web.dart')
          .createSync(recursive: true);
      fs
          .file('packages/flutter_tools/lib/src/build_system/targets/native_assets.dart')
          .createSync(recursive: true);
      fs
          .directory(environment.artifacts.getHostArtifact(HostArtifact.flutterWebSdk))
          .childDirectory('canvaskit')
          .childFile('canvaskit.wasm')
        ..createSync(recursive: true)
        ..writeAsBytesSync(_kMinimalWasmHeader);
      final File mainDart = resolvedProjectDir.childFile('lib/main.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('void main() {}');
      environment = Environment.test(
        fs.currentDirectory,
        projectDir: resolvedProjectDir,
        outputDir: resolvedOutputDir,
        defines: <String, String>{
          kTargetFile: mainDart.path,
          kBuildMode: BuildMode.release.cliName,
        },
        engineVersion: _kEngineRevision,
        artifacts: environment.artifacts,
        featureFlags: TestFeatureFlags(),
        processManager: processManager,
        logger: environment.logger,
        fileSystem: fs,
      );
      environment.buildDir.createSync(recursive: true);
      environment.projectDir.childFile('pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
name: foo
flutter:
  assets:
    - assets/logo.png
''');
      environment.projectDir.childFile('assets/logo.png')
        ..createSync(recursive: true)
        ..writeAsStringSync('logo-bytes');
      environment.projectDir.childFile('web/index.html')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
<!DOCTYPE html>
<html>
<head>
  <base href="$kBaseHrefPlaceholder">
  <title>Initial Title</title>
</head>
<body>
  <script src="flutter_bootstrap.js" async></script>
</body>
</html>
''');
      environment.projectDir.childFile('web/favicon.png')
        ..createSync(recursive: true)
        ..writeAsStringSync('favicon');
      buildSystem = FlutterBuildSystem(fileSystem: fs, platform: linux, logger: environment.logger);
    }

    void queueDart2JsCompile({required bool sourceMaps, String jsCode = 'console.log("app");'}) {
      final File mainDart = environment.projectDir.childFile('lib/main.dart');
      final common = <String>[
        ..._kDart2jsLinuxArgs,
        '-Ddart.vm.product=true',
        '-DFLUTTER_WEB_USE_SKIA=true',
        '-DFLUTTER_WEB_USE_SKWASM=false',
        '-DFLUTTER_WEB_CANVASKIT_URL=https://www.gstatic.com/flutter-canvaskit/abcdefghijklmnopqrstuvwxyz/',
        if (!sourceMaps) '--no-source-maps',
        '-O4',
        '--minify',
        '-o',
      ];
      processManager.addCommands(<FakeCommand>[
        FakeCommand(
          command: <String>[
            ...common,
            environment.buildDir.childFile('app.dill').absolute.path,
            '--packages=/.dart_tool/package_config.json',
            '--cfe-only',
            environment.buildDir.childFile('main.dart').absolute.path,
          ],
          onRun: (_) {
            environment.buildDir.childFile('app.dill').writeAsStringSync('dill');
            environment.buildDir
                .childFile('app.dill.deps')
                .writeAsStringSync('${mainDart.absolute.uri}\n');
          },
        ),
        FakeCommand(
          command: <String>[
            ...common,
            environment.buildDir.childFile('main.dart.js').absolute.path,
            environment.buildDir.childFile('app.dill').absolute.path,
          ],
          onRun: (_) {
            final mapComment = sourceMaps ? '\n//# sourceMappingURL=main.dart.js.map\n' : '\n';
            environment.buildDir.childFile('main.dart.js').writeAsStringSync('$jsCode$mapComment');
            if (sourceMaps) {
              environment.buildDir.childFile('main.dart.js.map').writeAsStringSync('{"version":3}');
            }
          },
        ),
      ]);
    }

    Future<BuildResult> runWebBuild(List<WebCompilerConfig> configs) async {
      final BuildResult result = await buildSystem.build(
        WebServiceWorker(
          fs,
          configs,
          const NoOpAnalytics(),
          environment.artifacts,
          engineRevision: _kEngineRevision,
        ),
        environment,
      );
      expect(result.exceptions, isEmpty, reason: (environment.logger as BufferLogger).traceText);
      return result;
    }

    test('preserves index.html and flutter_bootstrap.js and cleans hashed outputs when switching from webContentHash to plain build', () async {
      setUpWebProject();

      // 1. Build with --web-content-hash.
      queueDart2JsCompile(sourceMaps: false);
      final BuildResult hashedResult = await runWebBuild(const <WebCompilerConfig>[
        JsCompilerConfig(webContentHash: true, sourceMaps: false),
      ]);
      expect(hashedResult.success, isTrue);
      expect(environment.outputDir.childFile('index.html'), exists);
      expect(environment.outputDir.childFile('flutter_bootstrap.js'), exists);
      expect(environment.outputDir.childFile('precache_manifest.json'), exists);
      expect(
        environment.outputDir.childFile('flutter_bootstrap.js').readAsStringSync(),
        contains('"assetManifest":'),
      );

      // 2. Build plain without --web-content-hash.
      queueDart2JsCompile(sourceMaps: false);
      final BuildResult plainResult = await runWebBuild(const <WebCompilerConfig>[
        JsCompilerConfig(sourceMaps: false),
      ]);
      expect(plainResult.success, isTrue);
      expect(environment.outputDir.childFile('index.html'), exists);
      expect(
        environment.outputDir.childFile('index.html').readAsStringSync(),
        contains('<title>Initial Title</title>'),
      );
      expect(environment.outputDir.childFile('flutter_bootstrap.js'), exists);
      expect(environment.outputDir.childFile('main.dart.js'), exists);
      expect(environment.outputDir.childDirectory('flutter_build'), isNot(exists));
      expect(environment.outputDir.childFile('precache_manifest.json'), isNot(exists));

      final String plainBootstrap = environment.outputDir
          .childFile('flutter_bootstrap.js')
          .readAsStringSync();
      expect(plainBootstrap, contains('"mainJsPath":"main.dart.js"'));
      expect(plainBootstrap, isNot(contains('"assetManifest"')));
      expect(plainBootstrap, isNot(contains('"fontManifest"')));
      expect(plainBootstrap, isNot(contains('"extraAssets"')));

      final List<String> rootBasenames = environment.outputDir
          .listSync()
          .whereType<File>()
          .map((File f) => f.basename)
          .toList();
      expect(
        rootBasenames.where((String name) => RegExp(r'^main\.dart\.[a-f0-9]{8}\.').hasMatch(name)),
        isEmpty,
      );
      final List<String> assetBasenames = environment.outputDir
          .childDirectory('assets')
          .listSync(recursive: true)
          .whereType<File>()
          .map((File f) => f.basename)
          .toList();
      expect(assetBasenames, contains('logo.png'));
      expect(
        assetBasenames.where((String name) => RegExp(r'\.[a-f0-9]{8}(\.|$)').hasMatch(name)),
        isEmpty,
      );

      // 3. Consecutive plain build skips web_templated_files, web_release_bundle, and web_service_worker.
      final BuildResult secondPlainResult = await runWebBuild(const <WebCompilerConfig>[
        JsCompilerConfig(sourceMaps: false),
      ]);
      expect(secondPlainResult.success, isTrue);
      expect(secondPlainResult.performance['dart2js']!.skipped, isTrue);
      expect(secondPlainResult.performance['web_templated_files']!.skipped, isTrue);
      expect(secondPlainResult.performance['web_release_bundle']!.skipped, isTrue);
      expect(secondPlainResult.performance['web_service_worker']!.skipped, isTrue);
      expect(processManager, hasNoRemainingExpectations);
    });

    test('switches cleanly from plain build to webContentHash and skips targets on consecutive webContentHash build', () async {
      setUpWebProject();

      // 1. Plain build.
      queueDart2JsCompile(sourceMaps: false);
      final BuildResult plainResult = await runWebBuild(const <WebCompilerConfig>[
        JsCompilerConfig(sourceMaps: false),
      ]);
      expect(plainResult.success, isTrue);
      expect(environment.outputDir.childFile('main.dart.js'), exists);
      expect(environment.outputDir.childFile('precache_manifest.json'), isNot(exists));

      // 2. Switch to --web-content-hash.
      queueDart2JsCompile(sourceMaps: false);
      final BuildResult hashedResult = await runWebBuild(const <WebCompilerConfig>[
        JsCompilerConfig(webContentHash: true, sourceMaps: false),
      ]);
      expect(hashedResult.success, isTrue);
      expect(environment.outputDir.childFile('index.html'), exists);
      expect(environment.outputDir.childFile('flutter_bootstrap.js'), exists);
      expect(environment.outputDir.childFile('precache_manifest.json'), exists);
      expect(environment.outputDir.childFile('main.dart.js'), isNot(exists));
      final Directory flutterBuildDir = environment.outputDir.childDirectory('flutter_build');
      expect(flutterBuildDir, exists);
      final List<Directory> hashDirs = flutterBuildDir.listSync().whereType<Directory>().toList();
      expect(hashDirs, hasLength(1));
      expect(hashDirs.single.basename, matches(r'^[a-f0-9]{8}$'));
      expect(hashDirs.single.childFile('main.dart.js'), exists);
      expect(
        environment.outputDir.childFile('flutter_bootstrap.js').readAsStringSync(),
        allOf(
          contains('"assetManifest":'),
          contains('"extraAssets":'),
          contains('"mainJsPath":"flutter_build/${hashDirs.single.basename}/main.dart.js"'),
        ),
      );

      // 3. Consecutive --web-content-hash build skips targets without perpetual rebuilds.
      final BuildResult secondHashedResult = await runWebBuild(const <WebCompilerConfig>[
        JsCompilerConfig(webContentHash: true, sourceMaps: false),
      ]);
      expect(secondHashedResult.success, isTrue);
      expect(secondHashedResult.performance['dart2js']!.skipped, isTrue);
      expect(secondHashedResult.performance['web_templated_files']!.skipped, isTrue);
      expect(secondHashedResult.performance['web_release_bundle']!.skipped, isTrue);
      expect(secondHashedResult.performance['web_service_worker']!.skipped, isTrue);
      expect(processManager, hasNoRemainingExpectations);
    });

    test('re-injects hashed manifest config on incremental web/index.html and web/flutter_bootstrap.js edits under webContentHash', () async {
      setUpWebProject();
      const configs = <WebCompilerConfig>[
        JsCompilerConfig(webContentHash: true, sourceMaps: false),
      ];

      queueDart2JsCompile(sourceMaps: false);
      expect((await runWebBuild(configs)).success, isTrue);

      // Edit web/index.html (which uses {{flutter_bootstrap_js}}) and rebuild incrementally.
      environment.projectDir.childFile('web/index.html').writeAsStringSync('''
<!DOCTYPE html>
<html>
<head>
  <base href="$kBaseHrefPlaceholder">
  <title>Edited Title</title>
</head>
<body>
  <script>{{flutter_bootstrap_js}}</script>
</body>
</html>
''');
      final BuildResult afterHtmlEdit = await runWebBuild(configs);
      expect(afterHtmlEdit.success, isTrue);
      expect(afterHtmlEdit.performance['dart2js']!.skipped, isTrue);
      expect(afterHtmlEdit.performance['web_templated_files']!.skipped, isFalse);
      expect(afterHtmlEdit.performance['web_release_bundle']!.skipped, isFalse);

      final String updatedHtml = environment.outputDir.childFile('index.html').readAsStringSync();
      final String updatedBootstrap = environment.outputDir
          .childFile('flutter_bootstrap.js')
          .readAsStringSync();
      expect(updatedHtml, contains('<title>Edited Title</title>'));
      expect(updatedHtml, contains('"assetManifest":'));
      expect(updatedHtml, contains('"extraAssets":'));
      expect(updatedBootstrap, contains('"assetManifest":'));
      expect(updatedBootstrap, contains('"extraAssets":'));

      // Add custom web/flutter_bootstrap.js, verify re-injection, then edit it and verify re-injection.
      final File customBootstrap = environment.projectDir.childFile('web/flutter_bootstrap.js')
        ..writeAsStringSync('''
{{flutter_js}}
{{flutter_build_config}}
// custom-marker-v1
_flutter.loader.load();
''');
      final BuildResult afterCustomBootstrap = await runWebBuild(configs);
      expect(afterCustomBootstrap.success, isTrue);
      expect(afterCustomBootstrap.performance['web_templated_files']!.skipped, isFalse);
      expect(afterCustomBootstrap.performance['web_release_bundle']!.skipped, isFalse);
      expect(
        environment.outputDir.childFile('flutter_bootstrap.js').readAsStringSync(),
        allOf(contains('// custom-marker-v1'), contains('"assetManifest":')),
      );

      // Consecutive build after custom bootstrap creation skips.
      final BuildResult noOpAfterCustomBootstrap = await runWebBuild(configs);
      expect(noOpAfterCustomBootstrap.performance['web_templated_files']!.skipped, isTrue);
      expect(noOpAfterCustomBootstrap.performance['web_release_bundle']!.skipped, isTrue);

      // Editing custom web/flutter_bootstrap.js re-runs both targets and preserves hashed manifest config.
      customBootstrap.writeAsStringSync('''
{{flutter_js}}
{{flutter_build_config}}
// custom-marker-v2
_flutter.loader.load();
''');
      final BuildResult afterEditBootstrap = await runWebBuild(configs);
      expect(afterEditBootstrap.success, isTrue);
      expect(afterEditBootstrap.performance['dart2js']!.skipped, isTrue);
      expect(afterEditBootstrap.performance['web_templated_files']!.skipped, isFalse);
      expect(afterEditBootstrap.performance['web_release_bundle']!.skipped, isFalse);
      expect(
        environment.outputDir.childFile('flutter_bootstrap.js').readAsStringSync(),
        allOf(
          isNot(contains('// custom-marker-v1')),
          contains('// custom-marker-v2'),
          contains('"assetManifest":'),
        ),
      );
      expect(processManager, hasNoRemainingExpectations);
    });

    test('preserves root index.html and copies nested sub/index.html verbatim with relative outputDir across webContentHash and plain builds', () async {
      // Simulate `-o rel_out` from a non-root working directory so the raw
      // directory is relative (`'rel_out'`) while `resolvedOutputDir` is `/rel_out`.
      final Directory relativeOutputDir = fs.directory('rel_out');
      expect(relativeOutputDir.isAbsolute, isFalse);
      setUpWebProject(outputDir: relativeOutputDir);
      expect(environment.outputDir.isAbsolute, isFalse);
      expect(environment.resolvedOutputDir.path, '/rel_out');
      const subIndexHtmlContent =
          '''
<!DOCTYPE html>
<html>
<head><base href="$kBaseHrefPlaceholder"><title>Sub Title</title></head>
<body><script>{{flutter_build_config}}</script></body>
</html>
''';
      environment.projectDir.childFile('web/sub/index.html')
        ..createSync(recursive: true)
        ..writeAsStringSync(subIndexHtmlContent);

      // 1. Build with --web-content-hash.
      queueDart2JsCompile(sourceMaps: false);
      final BuildResult hashed1 = await runWebBuild(const <WebCompilerConfig>[
        JsCompilerConfig(webContentHash: true, sourceMaps: false),
      ]);
      expect(hashed1.success, isTrue);
      expect(environment.outputDir.childFile('index.html'), exists);
      expect(
        environment.outputDir.childFile('index.html').readAsStringSync(),
        isNot(contains(kBaseHrefPlaceholder)),
      );
      expect(
        environment.outputDir.childFile('sub/index.html').readAsStringSync(),
        equals(subIndexHtmlContent),
      );
      expect((environment.logger as BufferLogger).warningText, isEmpty);

      // 2. Consecutive --web-content-hash build skips.
      final BuildResult hashed2 = await runWebBuild(const <WebCompilerConfig>[
        JsCompilerConfig(webContentHash: true, sourceMaps: false),
      ]);
      expect(hashed2.performance['web_templated_files']!.skipped, isTrue);
      expect(hashed2.performance['web_release_bundle']!.skipped, isTrue);
      expect(hashed2.performance['web_service_worker']!.skipped, isTrue);

      // 3. Plain build with `-o rel_out` preserves root index.html and copies sub/index.html verbatim.
      queueDart2JsCompile(sourceMaps: false);
      final BuildResult plain1 = await runWebBuild(const <WebCompilerConfig>[
        JsCompilerConfig(sourceMaps: false),
      ]);
      expect(plain1.success, isTrue);
      expect(environment.outputDir.childFile('index.html'), exists);
      expect(
        environment.outputDir.childFile('sub/index.html').readAsStringSync(),
        equals(subIndexHtmlContent),
      );
      expect(environment.outputDir.childFile('flutter_bootstrap.js'), exists);
      expect(environment.outputDir.childFile('precache_manifest.json'), isNot(exists));
      expect((environment.logger as BufferLogger).warningText, isEmpty);

      // 4. Consecutive plain build skips.
      final BuildResult plain2 = await runWebBuild(const <WebCompilerConfig>[
        JsCompilerConfig(sourceMaps: false),
      ]);
      expect(plain2.performance['web_templated_files']!.skipped, isTrue);
      expect(plain2.performance['web_release_bundle']!.skipped, isTrue);
      expect(plain2.performance['web_service_worker']!.skipped, isTrue);
      expect(processManager, hasNoRemainingExpectations);
    });

    test('preserves root index.html and copies nested sub/index.html verbatim with symlinked projectDir and outputDir across webContentHash and plain builds', () async {
      // Simulate macOS `/tmp -> /private/tmp` or symlinked deploy target.
      fs.directory('/private/tmp/real_proj').createSync(recursive: true);
      fs.directory('/private/tmp/real_out').createSync(recursive: true);
      fs.link('/tmp_proj').createSync('/private/tmp/real_proj');
      fs.link('/tmp_out').createSync('/private/tmp/real_out');
      writePackageConfigFiles(
        directory: fs.currentDirectory,
        mainLibName: 'my_app',
        packages: <String, String>{'foo': 'tmp_proj/'},
        languageVersions: <String, String>{'foo': '2.7'},
      );

      setUpWebProject(projectDir: fs.directory('/tmp_proj'), outputDir: fs.directory('/tmp_out'));
      const subIndexHtmlContent =
          '''
<!DOCTYPE html>
<html>
<head><base href="$kBaseHrefPlaceholder"><title>Symlink Sub</title></head>
<body><script>{{flutter_build_config}}</script></body>
</html>
''';
      environment.projectDir.childFile('web/sub/index.html')
        ..createSync(recursive: true)
        ..writeAsStringSync(subIndexHtmlContent);

      // 1. Build with --web-content-hash.
      queueDart2JsCompile(sourceMaps: false);
      final BuildResult hashed1 = await runWebBuild(const <WebCompilerConfig>[
        JsCompilerConfig(webContentHash: true, sourceMaps: false),
      ]);
      expect(hashed1.success, isTrue);
      expect(fs.file('/tmp_out/index.html'), exists);
      expect(
        fs.file('/tmp_out/index.html').readAsStringSync(),
        isNot(contains(kBaseHrefPlaceholder)),
      );
      expect(fs.file('/tmp_out/sub/index.html').readAsStringSync(), equals(subIndexHtmlContent));
      expect(fs.file('/tmp_out/precache_manifest.json'), exists);
      expect((environment.logger as BufferLogger).warningText, isEmpty);

      // 2. Consecutive --web-content-hash build skips.
      final BuildResult hashed2 = await runWebBuild(const <WebCompilerConfig>[
        JsCompilerConfig(webContentHash: true, sourceMaps: false),
      ]);
      expect(hashed2.performance['web_templated_files']!.skipped, isTrue);
      expect(hashed2.performance['web_release_bundle']!.skipped, isTrue);
      expect(hashed2.performance['web_service_worker']!.skipped, isTrue);

      // 3. Plain build preserves root index.html, copies sub/index.html verbatim, and deletes precache_manifest.json.
      queueDart2JsCompile(sourceMaps: false);
      final BuildResult plain1 = await runWebBuild(const <WebCompilerConfig>[
        JsCompilerConfig(sourceMaps: false),
      ]);
      expect(plain1.success, isTrue);
      expect(fs.file('/tmp_out/index.html'), exists);
      expect(fs.file('/tmp_out/sub/index.html').readAsStringSync(), equals(subIndexHtmlContent));
      expect(fs.file('/tmp_out/flutter_bootstrap.js'), exists);
      expect(fs.file('/tmp_out/precache_manifest.json'), isNot(exists));
      expect((environment.logger as BufferLogger).warningText, isEmpty);

      // 4. Consecutive plain build skips.
      final BuildResult plain2 = await runWebBuild(const <WebCompilerConfig>[
        JsCompilerConfig(sourceMaps: false),
      ]);
      expect(plain2.performance['web_templated_files']!.skipped, isTrue);
      expect(plain2.performance['web_release_bundle']!.skipped, isTrue);
      expect(plain2.performance['web_service_worker']!.skipped, isTrue);
      expect(processManager, hasNoRemainingExpectations);
    });

    test(
      'plain build skips web_release_bundle when web/ only has index.html and it is edited',
      () async {
        setUpWebProject();
        environment.projectDir.childFile('web/favicon.png').deleteSync();
        const configs = <WebCompilerConfig>[JsCompilerConfig(sourceMaps: false)];

        queueDart2JsCompile(sourceMaps: false);
        expect((await runWebBuild(configs)).success, isTrue);

        final BuildResult noOp = await runWebBuild(configs);
        expect(noOp.performance['web_release_bundle']!.skipped, isTrue);

        environment.projectDir
            .childFile('web/index.html')
            .writeAsStringSync('<html><head><title>Edited</title></head></html>');
        final BuildResult afterEdit = await runWebBuild(configs);
        expect(afterEdit.performance['web_templated_files']!.skipped, isFalse);
        expect(afterEdit.performance['web_release_bundle']!.skipped, isTrue);
        expect(
          environment.outputDir.childFile('index.html').readAsStringSync(),
          contains('<title>Edited</title>'),
        );
        expect(processManager, hasNoRemainingExpectations);
      },
    );

    test('deleting custom flutter_bootstrap.js or index.html invalidates web_templated_files and cleans up stale index.html', () async {
      setUpWebProject();
      const configs = <WebCompilerConfig>[
        JsCompilerConfig(webContentHash: true, sourceMaps: false),
      ];

      final File customBootstrap = environment.projectDir.childFile('web/flutter_bootstrap.js')
        ..writeAsStringSync('''
{{flutter_js}}
{{flutter_build_config}}
// custom-marker
_flutter.loader.load();
''');
      queueDart2JsCompile(sourceMaps: false);
      final BuildResult initialBuild = await runWebBuild(configs);
      expect(initialBuild.success, isTrue);
      expect(
        environment.outputDir.childFile('flutter_bootstrap.js').readAsStringSync(),
        allOf(contains('// custom-marker'), contains('"assetManifest":')),
      );
      expect(environment.outputDir.childFile('index.html'), exists);

      // Deleting custom web/flutter_bootstrap.js restores default bootstrap and hashed manifest config.
      customBootstrap.deleteSync();
      final BuildResult afterDeleteBootstrap = await runWebBuild(configs);
      expect(afterDeleteBootstrap.success, isTrue);
      expect(afterDeleteBootstrap.performance['web_templated_files']!.skipped, isFalse);
      expect(afterDeleteBootstrap.performance['web_release_bundle']!.skipped, isFalse);
      expect(
        environment.outputDir.childFile('flutter_bootstrap.js').readAsStringSync(),
        allOf(
          isNot(contains('// custom-marker')),
          contains('_flutter.loader.load()'),
          contains('"assetManifest":'),
        ),
      );

      final BuildResult noOpAfterDeleteBootstrap = await runWebBuild(configs);
      expect(noOpAfterDeleteBootstrap.performance['web_templated_files']!.skipped, isTrue);
      expect(noOpAfterDeleteBootstrap.performance['web_release_bundle']!.skipped, isTrue);
      expect(noOpAfterDeleteBootstrap.performance['web_service_worker']!.skipped, isTrue);

      // Deleting web/index.html re-runs web_templated_files and removes stale outputDir/index.html.
      environment.projectDir.childFile('web/index.html').deleteSync();
      final BuildResult afterDeleteIndexHtml = await runWebBuild(configs);
      expect(afterDeleteIndexHtml.success, isTrue);
      expect(afterDeleteIndexHtml.performance['web_templated_files']!.skipped, isFalse);
      expect(environment.outputDir.childFile('index.html'), isNot(exists));

      final BuildResult noOpAfterDeleteIndexHtml = await runWebBuild(configs);
      expect(noOpAfterDeleteIndexHtml.performance['web_templated_files']!.skipped, isTrue);
      expect(noOpAfterDeleteIndexHtml.performance['web_release_bundle']!.skipped, isTrue);
      expect(noOpAfterDeleteIndexHtml.performance['web_service_worker']!.skipped, isTrue);
      expect(environment.outputDir.childFile('index.html'), isNot(exists));

      // Recreating web/index.html invalidates web_templated_files and restores outputDir/index.html.
      environment.projectDir.childFile('web/index.html').writeAsStringSync('''
<!DOCTYPE html>
<html>
<head><base href="$kBaseHrefPlaceholder"><title>Restored</title></head>
<body><script>{{flutter_bootstrap_js}}</script></body>
</html>
''');
      final BuildResult afterRecreateIndexHtml = await runWebBuild(configs);
      expect(afterRecreateIndexHtml.success, isTrue);
      expect(afterRecreateIndexHtml.performance['web_templated_files']!.skipped, isFalse);
      expect(afterRecreateIndexHtml.performance['web_release_bundle']!.skipped, isFalse);
      expect(
        environment.outputDir.childFile('index.html').readAsStringSync(),
        allOf(contains('<title>Restored</title>'), contains('"assetManifest":')),
      );

      final BuildResult noOpAfterRecreateIndexHtml = await runWebBuild(configs);
      expect(noOpAfterRecreateIndexHtml.performance['web_templated_files']!.skipped, isTrue);
      expect(noOpAfterRecreateIndexHtml.performance['web_release_bundle']!.skipped, isTrue);
      expect(noOpAfterRecreateIndexHtml.performance['web_service_worker']!.skipped, isTrue);
      expect(processManager, hasNoRemainingExpectations);
    });

    test('adding custom web/flutter_service_worker.js with symlinked projectDir and outputDir preserves custom service worker', () async {
      fs.directory('/private/tmp/real_proj').createSync(recursive: true);
      fs.directory('/private/tmp/real_out').createSync(recursive: true);
      fs.link('/tmp_proj').createSync('/private/tmp/real_proj');
      fs.link('/tmp_out').createSync('/private/tmp/real_out');
      writePackageConfigFiles(
        directory: fs.currentDirectory,
        mainLibName: 'my_app',
        packages: <String, String>{'foo': 'tmp_proj/'},
        languageVersions: <String, String>{'foo': '2.7'},
      );

      setUpWebProject(projectDir: fs.directory('/tmp_proj'), outputDir: fs.directory('/tmp_out'));

      queueDart2JsCompile(sourceMaps: false);
      final BuildResult initialHashed = await runWebBuild(const <WebCompilerConfig>[
        JsCompilerConfig(webContentHash: true, sourceMaps: false),
      ]);
      expect(initialHashed.success, isTrue);
      expect(
        fs.file('/tmp_out/flutter_service_worker.js').readAsStringSync(),
        equals(serviceWorkerStub),
      );

      // Add custom web/flutter_service_worker.js and transition to a plain build.
      final File customSw = environment.projectDir.childFile('web/flutter_service_worker.js')
        ..writeAsStringSync('// custom-service-worker-v1');
      queueDart2JsCompile(sourceMaps: false);
      final BuildResult plainWithCustomSw = await runWebBuild(const <WebCompilerConfig>[
        JsCompilerConfig(sourceMaps: false),
      ]);
      expect(plainWithCustomSw.success, isTrue);
      expect(fs.file('/tmp_out/flutter_service_worker.js'), exists);
      expect(
        fs.file('/tmp_out/flutter_service_worker.js').readAsStringSync(),
        equals('// custom-service-worker-v1'),
      );

      // Editing custom web/flutter_service_worker.js updates outputDir and skips on the next no-op build.
      customSw.writeAsStringSync('// custom-service-worker-v2');
      final BuildResult afterEditCustomSw = await runWebBuild(const <WebCompilerConfig>[
        JsCompilerConfig(sourceMaps: false),
      ]);
      expect(afterEditCustomSw.success, isTrue);
      expect(afterEditCustomSw.performance['web_release_bundle']!.skipped, isFalse);
      expect(
        fs.file('/tmp_out/flutter_service_worker.js').readAsStringSync(),
        equals('// custom-service-worker-v2'),
      );

      final BuildResult noOpAfterCustomSw = await runWebBuild(const <WebCompilerConfig>[
        JsCompilerConfig(sourceMaps: false),
      ]);
      expect(noOpAfterCustomSw.performance['web_templated_files']!.skipped, isTrue);
      expect(noOpAfterCustomSw.performance['web_release_bundle']!.skipped, isTrue);
      expect(noOpAfterCustomSw.performance['web_service_worker']!.skipped, isTrue);
      expect(processManager, hasNoRemainingExpectations);
    });
  });

  test('injectManifestBuildConfig drops stale manifest keys that are absent from the new hash result, including when all manifests become absent', () {
    final fileSystem = MemoryFileSystem.test();
    final Directory outputDir = fileSystem.directory('/out')..createSync(recursive: true);
    final File bootstrapFile = outputDir.childFile('flutter_bootstrap.js')
      ..writeAsStringSync(
        '_flutter.buildConfig = {"builds":[], '
        '"fontManifest":"FontManifest.old.json", '
        '"extraAssets":{"NOTICES":"NOTICES.old"}};',
      );

    injectManifestBuildConfig(
      outputDir,
      const WebAssetHashResult(
        renamedFiles: <String, File>{},
        assetManifestBinJson: 'AssetManifest.bin.new.json',
      ),
    );

    final String partialUpdated = bootstrapFile.readAsStringSync();
    expect(partialUpdated, contains('"assetManifest":"AssetManifest.bin.new.json"'));
    expect(partialUpdated, isNot(contains('"fontManifest"')));
    expect(partialUpdated, isNot(contains('"extraAssets"')));

    injectManifestBuildConfig(outputDir, const WebAssetHashResult(renamedFiles: <String, File>{}));

    final String allEmptyUpdated = bootstrapFile.readAsStringSync();
    expect(allEmptyUpdated, isNot(contains('"assetManifest"')));
    expect(allEmptyUpdated, isNot(contains('"fontManifest"')));
    expect(allEmptyUpdated, isNot(contains('"extraAssets"')));
  });

  group('FlutterBuildSystem compiler and artifact tracking transitions', () {
    late FlutterBuildSystem buildSystem;

    void setUpWebProject() {
      final Directory resolvedProjectDir = fs.currentDirectory.childDirectory('foo');
      final Directory resolvedOutputDir = fs.currentDirectory.childDirectory('bar');
      fs.file('bin/cache/engine.stamp').createSync(recursive: true);
      fs
          .file('packages/flutter_tools/lib/src/build_system/targets/web.dart')
          .createSync(recursive: true);
      fs
          .file('packages/flutter_tools/lib/src/build_system/targets/native_assets.dart')
          .createSync(recursive: true);
      fs
          .directory(environment.artifacts.getHostArtifact(HostArtifact.flutterWebSdk))
          .childDirectory('canvaskit')
          .childFile('canvaskit.wasm')
        ..createSync(recursive: true)
        ..writeAsBytesSync(_kMinimalWasmHeader);
      final File mainDart = resolvedProjectDir.childFile('lib/main.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('void main() {}');
      environment = Environment.test(
        fs.currentDirectory,
        projectDir: resolvedProjectDir,
        outputDir: resolvedOutputDir,
        defines: <String, String>{
          kTargetFile: mainDart.path,
          kBuildMode: BuildMode.release.cliName,
        },
        engineVersion: _kEngineRevision,
        artifacts: environment.artifacts,
        featureFlags: TestFeatureFlags(isRecordUseEnabled: true),
        processManager: processManager,
        logger: environment.logger,
        fileSystem: fs,
      );
      environment.buildDir.createSync(recursive: true);
      environment.projectDir.childFile('pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
name: foo
flutter:
  assets:
    - assets/logo.png
''');
      environment.projectDir.childFile('assets/logo.png')
        ..createSync(recursive: true)
        ..writeAsStringSync('logo-bytes');
      environment.projectDir.childFile('web/index.html')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
<!DOCTYPE html>
<html>
<head>
  <base href="$kBaseHrefPlaceholder">
  <title>Initial Title</title>
</head>
<body>
  <script src="flutter_bootstrap.js" async></script>
</body>
</html>
''');
      environment.projectDir.childFile('web/favicon.png')
        ..createSync(recursive: true)
        ..writeAsStringSync('favicon');
      buildSystem = FlutterBuildSystem(fileSystem: fs, platform: linux, logger: environment.logger);
    }

    void queueDart2JsCompile({
      required bool sourceMaps,
      bool dumpInfo = false,
      String jsCode = 'console.log("app");',
      String? recordedUsesJson,
    }) {
      final File mainDart = environment.projectDir.childFile('lib/main.dart');
      final common = <String>[
        ..._kDart2jsLinuxArgs,
        '-Ddart.vm.product=true',
        ..._kStandardFlutterWebDefines,
        if (!sourceMaps) '--no-source-maps',
        '-O4',
        '--minify',
      ];
      processManager.addCommands(<FakeCommand>[
        FakeCommand(
          command: <String>[
            ...common,
            '-o',
            environment.buildDir.childFile('app.dill').absolute.path,
            '--packages=/.dart_tool/package_config.json',
            '--cfe-only',
            environment.buildDir.childFile('main.dart').absolute.path,
          ],
          onRun: (_) {
            environment.buildDir.childFile('app.dill').writeAsStringSync('dill');
            environment.buildDir
                .childFile('app.dill.deps')
                .writeAsStringSync('${mainDart.absolute.uri}\n');
          },
        ),
        FakeCommand(
          command: <String>[
            ...common,
            if (dumpInfo) '--stage=dump-info-all',
            '-o',
            environment.buildDir.childFile('main.dart.js').absolute.path,
            environment.buildDir.childFile('app.dill').absolute.path,
          ],
          onRun: (_) {
            final mapComment = sourceMaps ? '\n//# sourceMappingURL=main.dart.js.map\n' : '\n';
            environment.buildDir.childFile('main.dart.js').writeAsStringSync('$jsCode$mapComment');
            if (sourceMaps) {
              environment.buildDir.childFile('main.dart.js.map').writeAsStringSync('{"version":3}');
            }
            if (dumpInfo) {
              environment.buildDir
                  .childFile('main.dart.js.info.json')
                  .writeAsStringSync('{"dump":true}');
            }
            if (recordedUsesJson != null) {
              environment.buildDir
                  .childFile('main.dart.js.resources.json')
                  .writeAsStringSync(recordedUsesJson);
            }
          },
        ),
      ]);
    }

    void queueDart2WasmCompile({
      required bool sourceMaps,
      required bool dryRun,
      String supportJs = '(WebAssembly.validate(new Uint8Array([0,97,115,109])))',
      String recordedUsesJson = '{"wasm":true}',
    }) {
      final File mainDart = environment.projectDir.childFile('lib/main.dart');
      final File depFile = environment.buildDir.childFile('dart2wasm.d');
      final File outWasm = environment.buildDir.childFile('main.dart.wasm');
      processManager.addCommand(
        FakeCommand(
          command: <String>[
            ..._kDart2WasmLinuxArgs,
            '-Ddart.vm.profile=false',
            '-Ddart.vm.product=true',
            '--extra-compiler-option=--delete-tostring-package-uri=dart:ui',
            '--extra-compiler-option=--delete-tostring-package-uri=package:flutter',
            '--extra-compiler-option=--import-shared-memory',
            '--extra-compiler-option=--shared-memory-max-pages=32768',
            '-DFLUTTER_WEB_USE_SKIA=false',
            '-DFLUTTER_WEB_USE_SKWASM=true',
            '-DFLUTTER_WEB_CANVASKIT_URL=https://www.gstatic.com/flutter-canvaskit/$_kEngineRevision/',
            '--extra-compiler-option=--depfile=${depFile.path}',
            '--recorded-uses=${environment.buildDir.childFile('recorded_uses_wasm.json').path}',
            '-O2',
            '--strip-wasm',
            if (!sourceMaps) '--no-source-maps',
            '--minify',
            if (dryRun) '--extra-compiler-option=--dry-run',
            '-o',
            outWasm.path,
            environment.buildDir.childFile('main.dart').path,
          ],
          onRun: (_) {
            if (dryRun) {
              return;
            }
            outWasm.writeAsBytesSync(_kMinimalWasmHeader);
            environment.buildDir.childFile('main.dart.mjs').writeAsStringSync('export {};\n');
            environment.buildDir
                .childFile('main.dart.support.js')
                .writeAsStringSync('$supportJs\n');
            environment.buildDir
                .childFile('recorded_uses_wasm.json')
                .writeAsStringSync(recordedUsesJson);
            if (sourceMaps) {
              environment.buildDir
                  .childFile('main.dart.wasm.map')
                  .writeAsStringSync('{"version":3}');
            }
            depFile.writeAsStringSync('${outWasm.path}: ${mainDart.absolute.path}\n');
          },
        ),
      );
    }

    Future<BuildResult> runWebBuild(List<WebCompilerConfig> configs) async {
      final BuildResult result = await buildSystem.build(
        WebServiceWorker(
          fs,
          configs,
          const NoOpAnalytics(),
          environment.artifacts,
          engineRevision: _kEngineRevision,
        ),
        environment,
      );
      expect(result.exceptions, isEmpty, reason: (environment.logger as BufferLogger).traceText);
      return result;
    }

    test('wasm dry run cleans stale recorded_uses_wasm.json, dart2wasm.d, and buildDir wasm outputs from a previous --wasm build', () async {
      setUpWebProject();

      queueDart2WasmCompile(sourceMaps: false, dryRun: false);
      queueDart2JsCompile(sourceMaps: false);
      await runWebBuild(const <WebCompilerConfig>[
        WasmCompilerConfig(sourceMaps: false),
        JsCompilerConfig(sourceMaps: false),
      ]);
      expect(environment.buildDir.childFile('recorded_uses_wasm.json'), exists);
      expect(environment.buildDir.childFile('main.dart.wasm'), exists);
      expect(environment.buildDir.childFile('dart2wasm.d'), exists);

      // Switching to default JS (with wasm dryRun) skips dart2js (same config),
      // invalidates link_hooks so recorded_uses_js.json replaces recorded_uses_wasm.json,
      // and runs the wasm dry-run, cleaning stale wasm outputs from buildDir.
      queueDart2WasmCompile(sourceMaps: false, dryRun: true);
      final BuildResult dryRunResult = await runWebBuild(const <WebCompilerConfig>[
        JsCompilerConfig(sourceMaps: false),
        WasmCompilerConfig(sourceMaps: false, dryRun: true),
      ]);
      expect(dryRunResult.performance['dart2js']!.skipped, isTrue);
      expect(dryRunResult.performance['link_hooks']!.skipped, isFalse);

      expect(environment.buildDir.childFile('recorded_uses_wasm.json'), isNot(exists));
      expect(environment.buildDir.childFile('main.dart.wasm'), isNot(exists));
      expect(environment.buildDir.childFile('dart2wasm.d'), isNot(exists));

      // Repeating an unchanged default JS build (with wasm dryRun: true)
      // re-runs dart2wasm because `dart compile wasm --dry-run` exits
      // before writing `dart2wasm.d` (and dry-run warnings are not cached),
      // while skipping dart2js, link_hooks, web_templated_files,
      // web_release_bundle, and web_service_worker.
      queueDart2WasmCompile(sourceMaps: false, dryRun: true);
      final BuildResult repeatDryRunResult = await runWebBuild(const <WebCompilerConfig>[
        JsCompilerConfig(sourceMaps: false),
        WasmCompilerConfig(sourceMaps: false, dryRun: true),
      ]);
      expect(repeatDryRunResult.performance['dart2wasm']!.skipped, isFalse);
      expect(repeatDryRunResult.performance['dart2js']!.skipped, isTrue);
      expect(repeatDryRunResult.performance['link_hooks']!.skipped, isTrue);
      expect(repeatDryRunResult.performance['web_templated_files']!.skipped, isTrue);
      expect(repeatDryRunResult.performance['web_release_bundle']!.skipped, isTrue);
      expect(repeatDryRunResult.performance['web_service_worker']!.skipped, isTrue);
      expect(processManager, hasNoRemainingExpectations);
    });

    test('cleans stale wasm, dump-info, and source map outputs and skips consecutive compiler builds across toggles', () async {
      setUpWebProject();

      // 1. JS-only build with dumpInfo: true (no Dart2WasmTarget, so recorded_uses_wasm.json does not exist).
      queueDart2JsCompile(sourceMaps: true, dumpInfo: true);
      final BuildResult jsDumpInfo = await runWebBuild(const <WebCompilerConfig>[
        JsCompilerConfig(dumpInfo: true),
      ]);
      expect(jsDumpInfo.success, isTrue);
      expect(environment.outputDir.childFile('main.dart.js'), exists);
      expect(environment.outputDir.childFile('main.dart.js.map'), exists);
      expect(environment.outputDir.childFile('main.dart.js.info.json'), exists);

      // 2. Switch to unhashed --wasm with sourceMaps: true (dumpInfo: false cleans main.dart.js.info.json).
      const wasmPlainConfigs = <WebCompilerConfig>[WasmCompilerConfig(), JsCompilerConfig()];
      queueDart2WasmCompile(sourceMaps: true, dryRun: false);
      queueDart2JsCompile(sourceMaps: true);
      final BuildResult wasmPlain1 = await runWebBuild(wasmPlainConfigs);
      expect(wasmPlain1.success, isTrue);
      expect(environment.outputDir.childFile('main.dart.wasm'), exists);
      expect(environment.outputDir.childFile('main.dart.mjs'), exists);
      expect(environment.outputDir.childFile('main.dart.wasm.map'), exists);
      expect(environment.outputDir.childFile('main.dart.js'), exists);
      expect(environment.outputDir.childFile('main.dart.js.map'), exists);
      expect(environment.outputDir.childFile('main.dart.js.info.json'), isNot(exists));
      expect(environment.buildDir.childFile('main.dart.js.info.json'), isNot(exists));
      expect(environment.buildDir.childFile('main.dart.support.js'), exists);
      expect(
        environment.outputDir.childFile('flutter_bootstrap.js').readAsStringSync(),
        contains('_flutter.supportsDart2Wasm'),
      );

      // 3. Consecutive unhashed --wasm with sourceMaps: true skips compile and bundle targets.
      final BuildResult wasmPlain2 = await runWebBuild(wasmPlainConfigs);
      expect(wasmPlain2.success, isTrue);
      expect(wasmPlain2.performance['dart2wasm']!.skipped, isTrue);
      expect(wasmPlain2.performance['dart2js']!.skipped, isTrue);
      expect(wasmPlain2.performance['web_release_bundle']!.skipped, isTrue);
      expect(wasmPlain2.performance['web_service_worker']!.skipped, isTrue);

      // 4. Switch to plain JS build without source maps (with wasm dryRun).
      const jsOnlyConfigs = <WebCompilerConfig>[
        JsCompilerConfig(sourceMaps: false),
        WasmCompilerConfig(sourceMaps: false, dryRun: true),
      ];
      queueDart2JsCompile(sourceMaps: false);
      queueDart2WasmCompile(sourceMaps: false, dryRun: true);
      final BuildResult jsPlain = await runWebBuild(jsOnlyConfigs);
      expect(jsPlain.success, isTrue);
      expect(environment.outputDir.childFile('main.dart.js'), exists);
      expect(environment.outputDir.childFile('main.dart.js.map'), isNot(exists));
      expect(environment.buildDir.childFile('main.dart.js.map'), isNot(exists));
      expect(environment.outputDir.childFile('main.dart.wasm'), isNot(exists));
      expect(environment.buildDir.childFile('main.dart.wasm'), isNot(exists));
      expect(environment.buildDir.childFile('dart2wasm.d'), isNot(exists));
      expect(environment.outputDir.childFile('main.dart.mjs'), isNot(exists));
      expect(environment.outputDir.childFile('main.dart.wasm.map'), isNot(exists));
      expect(environment.outputDir.childFile('main.dart.support.js'), isNot(exists));
      expect(environment.buildDir.childFile('main.dart.support.js'), isNot(exists));
      expect(
        environment.outputDir.childFile('flutter_bootstrap.js').readAsStringSync(),
        isNot(contains('_flutter.supportsDart2Wasm')),
      );

      // 5. Switch to --wasm --web-content-hash (sourceMaps: true) and verify consecutive compiler skipping.
      const wasmHashConfigs = <WebCompilerConfig>[
        WasmCompilerConfig(webContentHash: true),
        JsCompilerConfig(webContentHash: true),
      ];
      queueDart2WasmCompile(sourceMaps: true, dryRun: false);
      queueDart2JsCompile(sourceMaps: true);
      final BuildResult wasmHash1 = await runWebBuild(wasmHashConfigs);
      expect(wasmHash1.success, isTrue);
      expect(environment.outputDir.childFile('precache_manifest.json'), exists);
      expect(environment.outputDir.childFile('main.dart.wasm.map'), isNot(exists));
      expect(environment.outputDir.childFile('main.dart.js'), isNot(exists));
      expect(environment.outputDir.childFile('main.dart.wasm'), isNot(exists));
      expect(environment.outputDir.childFile('main.dart.mjs'), isNot(exists));
      final List<Directory> dualHashDirs = environment.outputDir
          .childDirectory('flutter_build')
          .listSync()
          .whereType<Directory>()
          .toList();
      expect(dualHashDirs, hasLength(2));
      expect(
        dualHashDirs.any((Directory d) => d.childFile('main.dart.wasm.map').existsSync()),
        isTrue,
      );
      expect(
        dualHashDirs.any((Directory d) => d.childFile('main.dart.js.map').existsSync()),
        isTrue,
      );
      expect(
        environment.outputDir.childFile('flutter_bootstrap.js').readAsStringSync(),
        allOf(
          contains('_flutter.supportsDart2Wasm'),
          contains('"assetManifest":'),
          matches(RegExp(r'"mainWasmPath":"flutter_build/[a-f0-9]{8}/main\.dart\.wasm"')),
          matches(RegExp(r'"jsSupportRuntimePath":"flutter_build/[a-f0-9]{8}/main\.dart\.mjs"')),
          matches(RegExp(r'"mainJsPath":"flutter_build/[a-f0-9]{8}/main\.dart\.js"')),
        ),
      );

      final BuildResult wasmHash2 = await runWebBuild(wasmHashConfigs);
      expect(wasmHash2.success, isTrue);
      expect(wasmHash2.performance['dart2wasm']!.skipped, isTrue);
      expect(wasmHash2.performance['dart2js']!.skipped, isTrue);
      expect(wasmHash2.performance['web_templated_files']!.skipped, isTrue);
      expect(wasmHash2.performance['web_release_bundle']!.skipped, isTrue);
      expect(wasmHash2.performance['web_service_worker']!.skipped, isTrue);

      // 6. Switch directly to --web-content-hash --no-wasm-dry-run (Dart2WasmTarget omitted).
      // Stale main.dart.support.js and recorded_uses_wasm.json remain in buildDir,
      // and must be excluded from WebReleaseBundle and WebTemplatedFiles inputs.
      const jsHashNoDryRunConfigs = <WebCompilerConfig>[
        JsCompilerConfig(webContentHash: true, sourceMaps: false),
      ];
      final jsHashBundle = WebReleaseBundle(
        jsHashNoDryRunConfigs,
        const NoOpAnalytics(),
        engineRevision: _kEngineRevision,
      );
      expect(
        jsHashBundle.resolveInputs(environment).sources.map((File f) => f.basename),
        isNot(contains('main.dart.support.js')),
      );
      expect(
        jsHashBundle.templatedFilesTarget
            .resolveInputs(environment)
            .sources
            .map((File f) => f.basename),
        isNot(contains('main.dart.support.js')),
      );

      queueDart2JsCompile(sourceMaps: false);
      final BuildResult jsHash1 = await runWebBuild(jsHashNoDryRunConfigs);
      expect(jsHash1.success, isTrue);
      expect(
        environment.outputDir.childFile('flutter_bootstrap.js').readAsStringSync(),
        isNot(contains('_flutter.supportsDart2Wasm')),
      );

      final BuildResult jsHash2 = await runWebBuild(jsHashNoDryRunConfigs);
      expect(jsHash2.success, isTrue);
      expect(jsHash2.performance['dart2js']!.skipped, isTrue);
      expect(jsHash2.performance['web_templated_files']!.skipped, isTrue);
      expect(jsHash2.performance['web_release_bundle']!.skipped, isTrue);
      expect(jsHash2.performance['web_service_worker']!.skipped, isTrue);
      expect(processManager, hasNoRemainingExpectations);
    });

    test('WebReleaseBundle preserves user web/vendor/main.dart.support.js in inputs and rebuilds when edited', () async {
      setUpWebProject();
      final File vendorSupportJs =
          environment.projectDir.childFile('web/vendor/main.dart.support.js')
            ..createSync(recursive: true)
            ..writeAsStringSync('// vendor v1\n');
      // Leave a stale compiler main.dart.support.js in buildDir as well.
      environment.buildDir.childFile(Dart2WasmTarget.supportJsFileName).writeAsStringSync('true\n');

      const jsHashConfigs = <WebCompilerConfig>[
        JsCompilerConfig(webContentHash: true, sourceMaps: false),
      ];
      queueDart2JsCompile(sourceMaps: false);
      final BuildResult firstBuild = await runWebBuild(jsHashConfigs);
      expect(firstBuild.success, isTrue);
      expect(
        environment.outputDir.childFile('vendor/main.dart.support.js').readAsStringSync(),
        '// vendor v1\n',
      );

      final bundle = WebReleaseBundle(
        jsHashConfigs,
        const NoOpAnalytics(),
        engineRevision: _kEngineRevision,
      );
      final List<String> resolvedInputPaths = bundle
          .resolveInputs(environment)
          .sources
          .map((File f) => f.path)
          .toList();
      expect(resolvedInputPaths, contains(vendorSupportJs.path));
      expect(
        resolvedInputPaths,
        isNot(contains(environment.buildDir.childFile(Dart2WasmTarget.supportJsFileName).path)),
      );

      // Editing web/vendor/main.dart.support.js invalidates web_release_bundle.
      vendorSupportJs.writeAsStringSync('// vendor v2\n');
      final BuildResult secondBuild = await runWebBuild(jsHashConfigs);
      expect(secondBuild.success, isTrue);
      expect(secondBuild.performance['dart2js']!.skipped, isTrue);
      expect(secondBuild.performance['web_release_bundle']!.skipped, isFalse);
      expect(
        environment.outputDir.childFile('vendor/main.dart.support.js').readAsStringSync(),
        '// vendor v2\n',
      );
      expect(processManager, hasNoRemainingExpectations);
    });

    test('WebReleaseBundle passes active recordedUsesFileNames to IconTreeShaker and drops Wasm-only glyph on --no-wasm-dry-run', () async {
      setUpWebProject();
      environment.defines[kIconTreeShakerFlag] = 'true';
      environment.projectDir.childFile('pubspec.yaml').writeAsStringSync('''
name: foo
flutter:
  fonts:
    - family: MaterialIcons
      fonts:
        - asset: fonts/MaterialIcons-Regular.otf
''');
      const ttfHeader = <int>[0, 1, 0, 0, 0, 15, 0, 128, 0, 3, 0, 112];
      final File inputFont = environment.projectDir.childFile('fonts/MaterialIcons-Regular.otf')
        ..createSync(recursive: true)
        ..writeAsBytesSync(<int>[...ttfHeader, ...List<int>.filled(100, 0)]);
      final String fontSubsetPath = environment.artifacts.getArtifactPath(Artifact.fontSubset);
      fs.file(fontSubsetPath).createSync(recursive: true);

      String encodeIconRecording(int codePoint) {
        const iconLibrary = record_use.Library('package:flutter/src/widgets/icon_data.dart');
        const iconClass = record_use.Class('IconData', iconLibrary);
        return json.encode(
          record_use.Recordings(
            calls: <record_use.DefinitionWithStaticCalls, List<record_use.CallReference>>{},
            instances: <record_use.DefinitionWithInstances, List<record_use.InstanceReference>>{
              iconClass: <record_use.InstanceReference>[
                record_use.InstanceConstantReference(
                  instanceConstant: record_use.InstanceConstant(
                    definition: iconClass,
                    fields: <String, record_use.Constant>{
                      'codePoint': record_use.IntConstant(codePoint),
                      'fontFamily': const record_use.StringConstant('MaterialIcons'),
                    },
                  ),
                  loadingUnit: const record_use.LoadingUnit('root'),
                ),
              ],
            },
          ).toJson(),
        );
      }

      final String outputFontPath = environment.resolvedOutputDir
          .childDirectory('assets')
          .childFile('fonts/MaterialIcons-Regular.otf')
          .path;

      void queueFontSubset(CompleterIOSink stdinSink) {
        stdinSink.clear();
        processManager.addCommand(
          FakeCommand(
            command: <String>[fontSubsetPath, outputFontPath, inputFont.path],
            stdin: stdinSink,
            onRun: (_) {
              fs.file(outputFontPath)
                ..createSync(recursive: true)
                ..writeAsBytesSync(ttfHeader);
            },
          ),
        );
      }

      // 1. Build with --wasm: JS uses glyph 59470, Wasm uses Wasm-only glyph 59471.
      queueDart2WasmCompile(
        sourceMaps: false,
        dryRun: false,
        recordedUsesJson: encodeIconRecording(59471),
      );
      queueDart2JsCompile(sourceMaps: false, recordedUsesJson: encodeIconRecording(59470));
      final wasmStdin = CompleterIOSink();
      queueFontSubset(wasmStdin);

      final BuildResult wasmBuild = await runWebBuild(const <WebCompilerConfig>[
        WasmCompilerConfig(sourceMaps: false),
        JsCompilerConfig(sourceMaps: false),
      ]);
      expect(wasmBuild.success, isTrue);
      final String wasmFontSubsetStdin = wasmStdin.getAndClear();
      expect(wasmFontSubsetStdin, contains('59470'));
      expect(wasmFontSubsetStdin, contains('59471'));

      // 2. Switch to --no-wasm-dry-run (Dart2WasmTarget omitted; stale recorded_uses_wasm.json stays in buildDir).
      final jsOnlyStdin = CompleterIOSink();
      queueFontSubset(jsOnlyStdin);

      const jsNoDryRunConfigs = <WebCompilerConfig>[JsCompilerConfig(sourceMaps: false)];
      final jsBundle = WebReleaseBundle(
        jsNoDryRunConfigs,
        const NoOpAnalytics(),
        engineRevision: _kEngineRevision,
      );
      final List<String> jsBundleInputs = jsBundle
          .resolveInputs(environment)
          .sources
          .map((File f) => f.basename)
          .toList();
      expect(jsBundleInputs, contains(LinkHooks.recordedUsesJsFileName));
      expect(jsBundleInputs, isNot(contains(LinkHooks.recordedUsesWasmFileName)));

      final BuildResult jsBuild = await runWebBuild(jsNoDryRunConfigs);
      expect(jsBuild.success, isTrue);
      expect(environment.buildDir.childFile('recorded_uses_wasm.json'), exists);
      final String jsFontSubsetStdin = jsOnlyStdin.getAndClear();
      expect(jsFontSubsetStdin, contains('59470'));
      expect(jsFontSubsetStdin, isNot(contains('59471')));
      expect(processManager, hasNoRemainingExpectations);
    });

    test('deferred JS and Wasm webContentHash builds skip no-ops, shift hash on map-only edits, wipe old hash dirs, and clean flutter_build on toggle off', () async {
      setUpWebProject();
      final File mainDart = environment.projectDir.childFile('lib/main.dart');

      void queueDeferredJs({
        required bool sourceMaps,
        String jsCode = 'console.log("app-v1");',
        String partCode = 'console.log("part-v1");',
        String jsMap = '{"version":3,"rev":1}',
        String partMap = '{"version":3,"part":1,"rev":1}',
      }) {
        final common = <String>[
          ..._kDart2jsLinuxArgs,
          '-Ddart.vm.product=true',
          ..._kStandardFlutterWebDefines,
          if (!sourceMaps) '--no-source-maps',
          '-O4',
          '--minify',
        ];
        processManager.addCommands(<FakeCommand>[
          FakeCommand(
            command: <String>[
              ...common,
              '-o',
              environment.buildDir.childFile('app.dill').absolute.path,
              '--packages=/.dart_tool/package_config.json',
              '--cfe-only',
              environment.buildDir.childFile('main.dart').absolute.path,
            ],
            onRun: (_) {
              environment.buildDir.childFile('app.dill').writeAsStringSync('dill');
              environment.buildDir
                  .childFile('app.dill.deps')
                  .writeAsStringSync('${mainDart.absolute.uri}\n');
            },
          ),
          FakeCommand(
            command: <String>[
              ...common,
              '-o',
              environment.buildDir.childFile('main.dart.js').absolute.path,
              environment.buildDir.childFile('app.dill').absolute.path,
            ],
            onRun: (_) {
              environment.buildDir.childFile('main.dart.js').writeAsStringSync(jsCode);
              environment.buildDir.childFile('main.dart.js_1.part.js').writeAsStringSync(partCode);
              if (sourceMaps) {
                environment.buildDir.childFile('main.dart.js.map').writeAsStringSync(jsMap);
                environment.buildDir
                    .childFile('main.dart.js_1.part.js.map')
                    .writeAsStringSync(partMap);
              }
            },
          ),
        ]);
      }

      void queueDeferredWasm({
        required bool sourceMaps,
        List<int> mainWasmBytes = _kMinimalWasmHeader,
        List<int> module1Bytes = const <int>[0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x01],
        String wasmMap = '{"version":3,"wasm":0}',
        String module1Map = '{"version":3,"wasm":1}',
      }) {
        final File depFile = environment.buildDir.childFile('dart2wasm.d');
        final File outWasm = environment.buildDir.childFile('main.dart.wasm');
        processManager.addCommand(
          FakeCommand(
            command: <String>[
              ..._kDart2WasmLinuxArgs,
              '-Ddart.vm.profile=false',
              '-Ddart.vm.product=true',
              '--extra-compiler-option=--delete-tostring-package-uri=dart:ui',
              '--extra-compiler-option=--delete-tostring-package-uri=package:flutter',
              '--extra-compiler-option=--import-shared-memory',
              '--extra-compiler-option=--shared-memory-max-pages=32768',
              '-DFLUTTER_WEB_USE_SKIA=false',
              '-DFLUTTER_WEB_USE_SKWASM=true',
              '-DFLUTTER_WEB_CANVASKIT_URL=https://www.gstatic.com/flutter-canvaskit/$_kEngineRevision/',
              '--extra-compiler-option=--depfile=${depFile.path}',
              '--recorded-uses=${environment.buildDir.childFile('recorded_uses_wasm.json').path}',
              '-O2',
              '--strip-wasm',
              if (!sourceMaps) '--no-source-maps',
              '--minify',
              '--enable-deferred-loading',
              '-o',
              outWasm.path,
              environment.buildDir.childFile('main.dart').path,
            ],
            onRun: (_) {
              outWasm.writeAsBytesSync(mainWasmBytes);
              environment.buildDir
                  .childFile('main.dart_module1.wasm')
                  .writeAsBytesSync(module1Bytes);
              environment.buildDir.childFile('main.dart.mjs').writeAsStringSync('export {};\n');
              environment.buildDir.childFile('main.dart.support.js').writeAsStringSync('true\n');
              environment.buildDir
                  .childFile('recorded_uses_wasm.json')
                  .writeAsStringSync('{"wasm":true}');
              if (sourceMaps) {
                environment.buildDir.childFile('main.dart.wasm.map').writeAsStringSync(wasmMap);
                environment.buildDir
                    .childFile('main.dart_module1.wasm.map')
                    .writeAsStringSync(module1Map);
              }
              depFile.writeAsStringSync('${outWasm.path}: ${mainDart.absolute.path}\n');
            },
          ),
        );
      }

      const hashedConfigs = <WebCompilerConfig>[
        WasmCompilerConfig(webContentHash: true, enableWasmDeferredLoading: true),
        JsCompilerConfig(webContentHash: true),
      ];

      // 1. Initial dual JS + Wasm deferred build with --web-content-hash and --source-maps.
      queueDeferredWasm(sourceMaps: true);
      queueDeferredJs(sourceMaps: true);
      final BuildResult build1 = await runWebBuild(hashedConfigs);
      expect(build1.success, isTrue);

      final String bootstrap1 = environment.outputDir
          .childFile('flutter_bootstrap.js')
          .readAsStringSync();
      final String jsHash1 = RegExp(r'"mainJsPath":"flutter_build/([a-f0-9]{8})/main\.dart\.js"')
          .firstMatch(bootstrap1)!
          .group(1)!;
      final String wasmHash1 = RegExp(
        r'"mainWasmPath":"flutter_build/([a-f0-9]{8})/main\.dart\.wasm"',
      ).firstMatch(bootstrap1)!.group(1)!;
      expect(jsHash1, isNot(wasmHash1));
      expect(
        bootstrap1,
        contains('"jsSupportRuntimePath":"flutter_build/$wasmHash1/main.dart.mjs"'),
      );
      // App `.wasm` modules must not appear in wasmHashes; canvaskit.wasm must.
      expect(bootstrap1, contains('"canvaskit.wasm":'));
      expect(bootstrap1, isNot(contains('"main.dart.wasm":')));
      expect(bootstrap1, isNot(contains('"main.dart_module1.wasm":')));

      final Directory jsDir1 = environment.outputDir.childDirectory('flutter_build/$jsHash1');
      final Directory wasmDir1 = environment.outputDir.childDirectory('flutter_build/$wasmHash1');
      expect(jsDir1.childFile('main.dart.js'), exists);
      expect(jsDir1.childFile('main.dart.js_1.part.js'), exists);
      expect(jsDir1.childFile('main.dart.js.map'), exists);
      expect(jsDir1.childFile('main.dart.js_1.part.js.map'), exists);
      expect(wasmDir1.childFile('main.dart.wasm'), exists);
      expect(wasmDir1.childFile('main.dart_module1.wasm'), exists);
      expect(wasmDir1.childFile('main.dart.mjs'), exists);
      expect(wasmDir1.childFile('main.dart.wasm.map'), exists);
      expect(wasmDir1.childFile('main.dart_module1.wasm.map'), exists);
      expect(environment.outputDir.childFile('main.dart.js'), isNot(exists));
      expect(environment.outputDir.childFile('main.dart.wasm'), isNot(exists));
      expect(environment.outputDir.childFile('main.dart.wasm.map'), isNot(exists));

      // precache_manifest.json marks all flutter_build/<hash>/* runtime files as urlHashed: true
      // and excludes `.map` files.
      final manifestJson = jsonDecode(
        environment.outputDir.childFile('precache_manifest.json').readAsStringSync(),
      ) as Map<String, Object?>;
      final List<Map<String, Object?>> manifestEntries = (manifestJson['entries']! as List<Object?>)
          .cast<Map<String, Object?>>();
      final entriesByUrl = <String, Map<String, Object?>>{
        for (final Map<String, Object?> entry in manifestEntries) entry['url']! as String: entry,
      };
      for (final url in <String>[
        'flutter_build/$jsHash1/main.dart.js',
        'flutter_build/$jsHash1/main.dart.js_1.part.js',
        'flutter_build/$wasmHash1/main.dart.wasm',
        'flutter_build/$wasmHash1/main.dart_module1.wasm',
        'flutter_build/$wasmHash1/main.dart.mjs',
      ]) {
        expect(entriesByUrl[url], isNotNull, reason: 'missing $url');
        expect(entriesByUrl[url]!['urlHashed'], isTrue, reason: url);
      }
      expect(entriesByUrl.keys.where((String u) => u.endsWith('.map')), isEmpty);

      // 2. Consecutive no-op build skips all targets.
      final BuildResult build2 = await runWebBuild(hashedConfigs);
      expect(build2.success, isTrue);
      expect(build2.performance['dart2wasm']!.skipped, isTrue);
      expect(build2.performance['dart2js']!.skipped, isTrue);
      expect(build2.performance['web_templated_files']!.skipped, isTrue);
      expect(build2.performance['web_release_bundle']!.skipped, isTrue);
      expect(build2.performance['web_service_worker']!.skipped, isTrue);

      // 3. Comment-only Dart edit changes ONLY main.dart.js.map (leaving main.dart.js and all
      // Wasm outputs byte-identical): <js-hash> must shift, old <js-hash>/ dir must be wiped,
      // and <wasm-hash> must remain stable.
      mainDart.writeAsStringSync('// comment change\nvoid main() {}');
      queueDeferredWasm(sourceMaps: true);
      queueDeferredJs(sourceMaps: true, jsMap: '{"version":3,"rev":2}');
      final BuildResult build3 = await runWebBuild(hashedConfigs);
      expect(build3.success, isTrue);

      final String bootstrap3 = environment.outputDir
          .childFile('flutter_bootstrap.js')
          .readAsStringSync();
      final String jsHash3 = RegExp(r'"mainJsPath":"flutter_build/([a-f0-9]{8})/main\.dart\.js"')
          .firstMatch(bootstrap3)!
          .group(1)!;
      final String wasmHash3 = RegExp(
        r'"mainWasmPath":"flutter_build/([a-f0-9]{8})/main\.dart\.wasm"',
      ).firstMatch(bootstrap3)!.group(1)!;
      expect(jsHash3, isNot(jsHash1));
      expect(wasmHash3, wasmHash1);
      expect(jsDir1, isNot(exists));
      expect(
        environment.outputDir.childDirectory('flutter_build').listSync().whereType<Directory>(),
        hasLength(2),
      );
      expect(
        environment.outputDir
            .childFile('flutter_build/$jsHash3/main.dart.js.map')
            .readAsStringSync(),
        '{"version":3,"rev":2}',
      );

      // 4. Consecutive no-op build after hash shift skips all targets.
      final BuildResult build4 = await runWebBuild(hashedConfigs);
      expect(build4.success, isTrue);
      expect(build4.performance['dart2wasm']!.skipped, isTrue);
      expect(build4.performance['dart2js']!.skipped, isTrue);
      expect(build4.performance['web_templated_files']!.skipped, isTrue);
      expect(build4.performance['web_release_bundle']!.skipped, isTrue);
      expect(build4.performance['web_service_worker']!.skipped, isTrue);

      // 5. Toggling --no-web-content-hash removes flutter_build/ completely and restores root outputs.
      const plainConfigs = <WebCompilerConfig>[
        WasmCompilerConfig(enableWasmDeferredLoading: true),
        JsCompilerConfig(),
      ];
      queueDeferredWasm(sourceMaps: true);
      queueDeferredJs(sourceMaps: true);
      final BuildResult build5 = await runWebBuild(plainConfigs);
      expect(build5.success, isTrue);
      expect(environment.outputDir.childDirectory('flutter_build'), isNot(exists));
      expect(environment.outputDir.childFile('precache_manifest.json'), isNot(exists));
      expect(environment.outputDir.childFile('main.dart.js'), exists);
      expect(environment.outputDir.childFile('main.dart.js_1.part.js'), exists);
      expect(environment.outputDir.childFile('main.dart.wasm'), exists);
      expect(environment.outputDir.childFile('main.dart_module1.wasm'), exists);
      expect(environment.outputDir.childFile('main.dart.mjs'), exists);
      expect(processManager, hasNoRemainingExpectations);
    });
  });

  test(
    'WebCompiledArtifact.tryParse classifies hashed, unhashed, multi-dot, and negative basenames',
    () {
      const positiveCases = <(String, WebCompiledArtifact)>[
        ('main.dart.js', WebCompiledArtifact.mainJs),
        ('main.dart.a1b2c3d4.js', WebCompiledArtifact.mainJs),
        ('main.dart.js.map', WebCompiledArtifact.mainJsMap),
        ('main.dart.deadbeef.js.map', WebCompiledArtifact.mainJsMap),
        ('main.dart.js.info.json', WebCompiledArtifact.jsDumpInfo),
        ('main.dart.js_1.part.js', WebCompiledArtifact.jsPart),
        ('main.dart.js_12.foo.bar.part.js', WebCompiledArtifact.jsPart),
        ('main.dart.js_1.part.js.map', WebCompiledArtifact.jsPartMap),
        ('main.dart.js_9.foo.part.js.map', WebCompiledArtifact.jsPartMap),
        ('main.dart.wasm', WebCompiledArtifact.mainWasm),
        ('main.dart.01234567.wasm', WebCompiledArtifact.mainWasm),
        ('main.dart.wasm.map', WebCompiledArtifact.mainWasmMap),
        ('main.dart.mjs', WebCompiledArtifact.mainMjs),
        ('main.dart.cafebabe.mjs', WebCompiledArtifact.mainMjs),
        ('main.dart_module1.wasm', WebCompiledArtifact.wasmModule),
        ('main.dart_module12.extra.wasm', WebCompiledArtifact.wasmModule),
        ('main.dart_module1.wasm.map', WebCompiledArtifact.wasmModuleMap),
        ('main.dart_module0.extra.wasm.map', WebCompiledArtifact.wasmModuleMap),
      ];
      for (final (String basename, WebCompiledArtifact expected) in positiveCases) {
        expect(WebCompiledArtifact.tryParse(basename), expected, reason: basename);
      }

      for (final WebCompiledArtifact artifact in WebCompiledArtifact.values) {
        expect(artifact.isJsArtifact, !artifact.isWasmArtifact, reason: artifact.name);
      }
      expect(WebCompiledArtifact.mainJs.isJsArtifact, isTrue);
      expect(WebCompiledArtifact.jsDumpInfo.isJsArtifact, isTrue);
      expect(WebCompiledArtifact.jsPartMap.isJsArtifact, isTrue);
      expect(WebCompiledArtifact.mainWasm.isWasmArtifact, isTrue);
      expect(WebCompiledArtifact.mainMjs.isWasmArtifact, isTrue);
      expect(WebCompiledArtifact.wasmModuleMap.isWasmArtifact, isTrue);

      const negativeCases = <String>[
        '',
        'index.html',
        'flutter_bootstrap.js',
        'flutter.js',
        'flutter.js.map',
        'main.dart',
        'main.dart.dill',
        'main.dart.support.js',
        'main.dart.mjs.map',
        'main.dart.feedface.mjs.map',
        'main.dart.89abcdef.wasm.map',
        'main.dart.js.deps',
        'main.dart.js.resources.json',
        'main.dart.deadbeef.js.info.json',
        'main.dart.ABCDEF12.js',
        'main.dart.1234567g.wasm',
        'main.dart..js',
        'main.dart.js_.part.js',
        'main.dart.js_a.part.js',
        'main.dart.js_1.part.js.bak',
        'main.dart_module.wasm',
        'main.dart_moduleX.wasm',
        'other.dart.js',
      ];
      for (final basename in negativeCases) {
        expect(WebCompiledArtifact.tryParse(basename), isNull, reason: basename);
      }
    },
  );
}
