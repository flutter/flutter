// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';

import 'package:gn_to_bazel/gn_to_bazel.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  const yaml = '''
compile-configs:
  - name: dart2js-canvaskit
    compiler: dart2js
    renderer: canvaskit
  - name: dart2wasm-skwasm
    compiler: dart2wasm
    renderer: skwasm

test-sets:
  - name: engine
    directory: engine
  - name: fallbacks
    directory: fallbacks

test-bundles:
  - name: dart2js-canvaskit-engine
    test-set: engine
    compile-configs: dart2js-canvaskit
  - name: fallbacks
    test-set: fallbacks
    compile-configs:
      - dart2wasm-skwasm
      - dart2js-canvaskit

run-configs:
  - name: chrome
    browser: chrome
    canvaskit-variant: chromium
  - name: safari-wasm
    browser: safari
    wasm-allow-list:
      webkit: true

test-suites:
  - name: chrome-dart2js-canvaskit-engine
    test-bundle: dart2js-canvaskit-engine
    run-config: chrome
    artifact-deps: [ canvaskit_chromium ]
  - name: safari-fallbacks
    test-bundle: fallbacks
    run-config: safari-wasm
    artifact-deps: [ canvaskit, skwasm ]
    enable-ci: false
''';

  // felt's copy step, as far as its test fonts go (dev/steps/copy_artifacts_step.dart).
  const copyStep = r'''
class CopyArtifactsStep implements PipelineStep {
  Future<void> copyTestFonts() async {
    const testFonts = <String, String>{
      'Ahem': 'ahem.ttf',
      'Roboto': 'Roboto-VariableFont_wdth,wght.ttf',
      'Noto Naskh Arabic UI': 'NotoNaskhArabic-Regular.ttf',
    };

    final String fontsPath = pathlib.join(
      environment.flutterDirectory.path,
      'txt',
      'third_party',
      'fonts',
    );

    final fontManifest = <dynamic>[];
    for (final MapEntry<String, String> fontEntry in testFonts.entries) {
      final String family = fontEntry.key;
      final String fontFile = fontEntry.value;

      fontManifest.add(<String, dynamic>{
        'family': family,
        'fonts': <dynamic>[
          <String, String>{
            'asset': 'fonts/$fontFile',
            // The variable weight range, for the browser's FontFace.
            if (family == 'Roboto') 'weight': '100 900',
          },
        ],
      });

      final sourceTtf = io.File(pathlib.join(fontsPath, fontFile));
      final destinationTtf = io.File(
        pathlib.join(environment.webTestsArtifactsDir.path, 'assets', 'fonts', fontFile),
      );
      await destinationTtf.create(recursive: true);
      await sourceTtf.copy(destinationTtf.path);
    }

    final fontManifestFile = io.File(
      pathlib.join(environment.webTestsArtifactsDir.path, 'assets', 'FontManifest.json'),
    );
    await fontManifestFile.create(recursive: true);
    await fontManifestFile.writeAsString(const JsonEncoder.withIndent('  ').convert(fontManifest));
  }
}
''';

  group('FeltConfig', () {
    test('reads the five tables and the references among them', () {
      final config = FeltConfig.parse(yaml);
      expect(config.compileConfigs.keys, <String>['dart2js-canvaskit', 'dart2wasm-skwasm']);
      expect(config.compileConfigs['dart2wasm-skwasm']!.compiler, 'dart2wasm');
      expect(config.compileConfigs['dart2wasm-skwasm']!.renderer, 'skwasm');
      expect(config.testSets, <String, String>{'engine': 'engine', 'fallbacks': 'fallbacks'});
      // One compile configuration or a list: a list either way.
      expect(config.testBundles['dart2js-canvaskit-engine']!.compileConfigs, <String>[
        'dart2js-canvaskit',
      ]);
      expect(config.testBundles['fallbacks']!.compileConfigs, <String>[
        'dart2wasm-skwasm',
        'dart2js-canvaskit',
      ]);
      expect(config.testBundles['fallbacks']!.testSet, 'fallbacks');
      // A run configuration is its browser and what names a screenshot's trace in
      // Gold; the browser's flags and the wasm allow list are felt's.
      expect(config.runConfigs.keys, <String>['chrome', 'safari-wasm']);
      expect(config.runConfigs['chrome']!.browser, 'chrome');
      expect(config.runConfigs['chrome']!.canvasKitVariant, 'chromium');
      expect(config.runConfigs['chrome']!.crossOriginIsolated, isFalse);
      expect(config.runConfigs['safari-wasm']!.browser, 'safari');
      expect(config.runConfigs['safari-wasm']!.canvasKitVariant, isNull);
      final FeltTestSuite suite = config.testSuites['safari-fallbacks']!;
      expect(suite.testBundle, 'fallbacks');
      expect(suite.runConfig, 'safari-wasm');
      expect(suite.artifactDeps, <String>['canvaskit', 'skwasm']);
      // enable-ci: felt's default is true; a suite that opts out stays off CI.
      expect(suite.enableCi, isFalse);
      expect(config.testSuites['chrome-dart2js-canvaskit-engine']!.enableCi, isTrue);
    });

    test('writes the tables as one Starlark dict, sorted', () {
      final String starlark = FeltConfig.parse(yaml).toStarlark();
      expect(starlark, startsWith('# GENERATED by tools/gn_to_bazel'));
      expect(starlark, contains('FELT_CONFIG = {\n    "compile_configs": {\n'));
      expect(
        starlark,
        contains('"dart2js-canvaskit": {"compiler": "dart2js", "renderer": "canvaskit"},'),
      );
      expect(starlark, contains('    "test_sets": {\n        "engine": "engine",\n'));
      expect(
        starlark,
        contains(
          '        "fallbacks": {\n'
          '            "compile_configs": ["dart2wasm-skwasm", "dart2js-canvaskit"],\n'
          '            "test_set": "fallbacks",\n'
          '        },\n',
        ),
      );
      expect(starlark, contains('        "safari-wasm": {"browser": "safari"},\n'));
      expect(
        starlark,
        contains(
          '        "safari-fallbacks": {\n'
          '            "artifact_deps": ["canvaskit", "skwasm"],\n'
          '            "enable_ci": False,\n'
          '            "run_config": "safari-wasm",\n'
          '            "test_bundle": "fallbacks",\n'
          '        },\n',
        ),
      );
      // Only a suite that opts out carries the key.
      expect(
        starlark,
        contains(
          '        "chrome-dart2js-canvaskit-engine": {\n'
          '            "artifact_deps": ["canvaskit_chromium"],\n'
          '            "gold_keys": {"Browser": "chrome", "CanvasKitVariant": "chromium", '
          '"Platform": "linux", "Renderer": "canvaskit"},\n'
          '            "run_config": "chrome",\n',
        ),
      );
      // Sorted: chrome's suite before safari's, as buildifier would order the keys.
      expect(
        starlark.indexOf('"chrome-dart2js-canvaskit-engine": {'),
        lessThan(starlark.indexOf('"safari-fallbacks": {')),
      );
    });

    test("a run configuration's flag that is no boolean is refused, naming the entry", () {
      expect(
        () => FeltConfig.parse(
          yaml.replaceFirst(
            '    canvaskit-variant: chromium\n',
            '    canvaskit-variant: chromium\n    cross-origin-isolated: sometimes\n',
          ),
        ),
        throwsA(
          isA<FormatException>().having(
            (FormatException e) => e.message,
            'message',
            'run config chrome has a non-boolean cross-origin-isolated: sometimes',
          ),
        ),
      );
    });

    test('rejects a dangling reference, naming the entry', () {
      expect(
        () => FeltConfig.parse(yaml.replaceFirst('run-config: chrome', 'run-config: edge')),
        throwsA(
          isA<FormatException>().having(
            (FormatException e) => e.message,
            'message',
            'test suite chrome-dart2js-canvaskit-engine names an unknown run config: edge',
          ),
        ),
      );
      expect(
        () => FeltConfig.parse(yaml.replaceFirst('test-set: engine', 'test-set: ui')),
        throwsA(
          isA<FormatException>().having(
            (FormatException e) => e.message,
            'message',
            'test bundle dart2js-canvaskit-engine names an unknown test set: ui',
          ),
        ),
      );
      expect(
        () => FeltConfig.parse(
          yaml.replaceFirst('      - dart2wasm-skwasm\n', '      - dart2js-skwasm\n'),
        ),
        throwsA(
          isA<FormatException>().having(
            (FormatException e) => e.message,
            'message',
            'test bundle fallbacks names an unknown compile config: dart2js-skwasm',
          ),
        ),
      );
      expect(
        () => FeltConfig.parse(yaml.replaceFirst('enable-ci: false', 'enable-ci: no')),
        throwsA(
          isA<FormatException>().having(
            (FormatException e) => e.message,
            'message',
            'test suite safari-fallbacks has a non-boolean enable-ci: no',
          ),
        ),
      );
      expect(
        () => FeltConfig.parse(
          '$yaml  - name: safari-fallbacks\n    test-bundle: fallbacks\n    run-config: chrome\n',
        ),
        throwsA(
          isA<FormatException>().having(
            (FormatException e) => e.message,
            'message',
            'duplicate test suite name: safari-fallbacks',
          ),
        ),
      );
    });

    test("reads the engine's own felt_config.yaml", () {
      // test/ of this package is tools/gn_to_bazel/test; the engine is three up.
      final String engine = p.normalize(p.join(Directory.current.path, '..', '..'));
      final file = File(p.join(engine, 'lib', 'web_ui', 'test', 'felt_config.yaml'));
      expect(file.existsSync(), isTrue, reason: file.path);
      final config = FeltConfig.parse(file.readAsStringSync());
      // Every suite's bundle and run configuration resolve (parse would have
      // thrown), and the Linux host's browsers are among the run configurations.
      expect(config.testSuites, isNotEmpty);
      expect(
        config.runConfigs.values.map((FeltRunConfig run) => run.browser).toSet(),
        containsAll(<String>['chrome', 'firefox']),
      );
      for (final FeltTestSuite suite in config.testSuites.values) {
        expect(config.testBundles, contains(suite.testBundle));
        expect(config.runConfigs, contains(suite.runConfig));
      }
    });
  });

  group('Gold keys', () {
    // Every way felt's run step names a renderer, and the suites it makes no
    // client for.
    const goldYaml = '''
compile-configs:
  - name: dart2js-canvaskit
    compiler: dart2js
    renderer: canvaskit
  - name: dart2wasm-canvaskit
    compiler: dart2wasm
    renderer: canvaskit
  - name: dart2wasm-skwasm
    compiler: dart2wasm
    renderer: skwasm

test-sets:
  - name: ui
    directory: ui
  - name: fallbacks
    directory: fallbacks

test-bundles:
  - name: dart2js-canvaskit-ui
    test-set: ui
    compile-configs: dart2js-canvaskit
  - name: dart2wasm-canvaskit-ui
    test-set: ui
    compile-configs: dart2wasm-canvaskit
  - name: dart2wasm-skwasm-ui
    test-set: ui
    compile-configs: dart2wasm-skwasm
  - name: fallbacks
    test-set: fallbacks
    compile-configs:
      - dart2wasm-skwasm
      - dart2js-canvaskit

run-configs:
  - name: chrome
    browser: chrome
    canvaskit-variant: chromium
  - name: chrome-full
    browser: chrome
    canvaskit-variant: full
  - name: chrome-coi
    browser: chrome
    canvaskit-variant: chromium
    cross-origin-isolated: true
  - name: chrome-force-st
    browser: chrome
    canvaskit-variant: chromium
    cross-origin-isolated: true
    force-single-threaded-skwasm: true
  - name: chrome-wimp
    browser: chrome
    canvaskit-variant: chromium
    cross-origin-isolated: true
    enable-wimp: true
  - name: chrome-wimp-st
    browser: chrome
    canvaskit-variant: chromium
    enable-wimp: true
  - name: chrome-webparagraph
    browser: chrome
    browser-flags:
      - --enable-experimental-web-platform-features
    enable-webparagraph: true
  - name: firefox
    browser: firefox
    canvaskit-variant: full
  - name: safari
    browser: safari
    canvaskit-variant: full

test-suites:
  - name: chrome-canvaskit
    test-bundle: dart2js-canvaskit-ui
    run-config: chrome
  - name: chrome-full-canvaskit
    test-bundle: dart2js-canvaskit-ui
    run-config: chrome-full
  - name: chrome-wasm-canvaskit
    test-bundle: dart2wasm-canvaskit-ui
    run-config: chrome
  - name: chrome-coi-skwasm
    test-bundle: dart2wasm-skwasm-ui
    run-config: chrome-coi
  - name: chrome-skwasm
    test-bundle: dart2wasm-skwasm-ui
    run-config: chrome
  - name: chrome-force-st-skwasm
    test-bundle: dart2wasm-skwasm-ui
    run-config: chrome-force-st
  - name: chrome-wimp
    test-bundle: dart2wasm-skwasm-ui
    run-config: chrome-wimp
  - name: chrome-wimp-st
    test-bundle: dart2wasm-skwasm-ui
    run-config: chrome-wimp-st
  - name: chrome-webparagraph
    test-bundle: dart2js-canvaskit-ui
    run-config: chrome-webparagraph
  - name: firefox-skwasm
    test-bundle: dart2wasm-skwasm-ui
    run-config: firefox
  - name: safari-canvaskit
    test-bundle: dart2js-canvaskit-ui
    run-config: safari
  - name: chrome-fallbacks
    test-bundle: fallbacks
    run-config: chrome
''';

    // felt's run step, as far as its Skia Gold client goes
    // (dev/steps/run_suite_step.dart).
    const runSuiteStep = r'''
class RunSuiteStep implements PipelineStep {
  Future<void> run() async {
    final SkiaGoldClient? skiaClient = await _createSkiaClient();
  }

  Future<SkiaGoldClient?> _createSkiaClient() async {
    if (suite.testBundle.compileConfigs.length > 1) {
      // Multiple compile configs are only used for our fallback tests, which
      // do not collect goldens.
      print('Did not create SkiaGoldClient. Reason: Multiple compile configs.');
      return null;
    }
    if (suite.runConfig.browser == BrowserName.safari) {
      // See https://github.com/flutter/flutter/issues/143591
      print('Did not create SkiaGoldClient. Reason: Safari browser.');
      return null;
    }

    final Renderer renderer = suite.testBundle.compileConfigs.first.renderer;
    final CanvasKitVariant? variant = suite.runConfig.variant;
    final io.Directory workDirectory = getSkiaGoldDirectoryForSuite(suite);
    if (workDirectory.existsSync()) {
      workDirectory.deleteSync(recursive: true);
    }
    final isWasm = suite.testBundle.compileConfigs.first.compiler == Compiler.dart2wasm;
    final bool singleThreaded =
        suite.runConfig.forceSingleThreadedSkwasm || !suite.runConfig.crossOriginIsolated;
    String rendererName = renderer.name;
    if (renderer == Renderer.skwasm) {
      if (suite.runConfig.enableWimp) {
        rendererName = singleThreaded ? 'wimp_st' : 'wimp';
      } else {
        rendererName = singleThreaded ? 'skwasm_st' : 'skwasm';
      }
    }
    final bool isWebParagraph = suite.runConfig.enableWebParagraph;

    final dimensions = <String, String>{
      // The screenshots' baselines are those of Linux on CI, on every host.
      'Platform': 'linux',
      'Browser': suite.runConfig.browser.name,
      if (isWasm) 'Wasm': 'true',
      'Renderer': rendererName,
      'CanvasKitVariant': ?variant?.name,
      if (isWebParagraph) 'WebParagraph': 'true',
    };
    final skiaClient = SkiaGoldClient(
      workDirectory,
      dimensions: dimensions,
      goldctlTimeoutPolicy: (timeout: const Duration(seconds: 5), maxAttempts: 3),
    );

    final (bool success, String? reason) = await _checkSkiaClient(skiaClient);
    if (success) {
      print('Created SkiaGoldClient. Dimensions: $dimensions');
      return skiaClient;
    }
    return null;
  }
}
''';

    test("a suite's keys are those felt's run step gives its Skia Gold client", () {
      final config = FeltConfig.parse(goldYaml);
      const chromium = <String, String>{
        'Platform': 'linux',
        'Browser': 'chrome',
        'CanvasKitVariant': 'chromium',
      };
      expect(config.goldKeys('chrome-canvaskit'), <String, String>{
        ...chromium,
        'Renderer': 'canvaskit',
      });
      expect(config.goldKeys('chrome-full-canvaskit'), <String, String>{
        'Platform': 'linux',
        'Browser': 'chrome',
        'Renderer': 'canvaskit',
        'CanvasKitVariant': 'full',
      });
      // dart2wasm is a key of its own, whatever the renderer.
      expect(config.goldKeys('chrome-wasm-canvaskit'), <String, String>{
        ...chromium,
        'Wasm': 'true',
        'Renderer': 'canvaskit',
      });
      // skwasm runs on several threads only when the page is cross-origin
      // isolated and the run configuration does not force one.
      expect(config.goldKeys('chrome-coi-skwasm'), <String, String>{
        ...chromium,
        'Wasm': 'true',
        'Renderer': 'skwasm',
      });
      expect(config.goldKeys('chrome-skwasm')!['Renderer'], 'skwasm_st');
      expect(config.goldKeys('chrome-force-st-skwasm')!['Renderer'], 'skwasm_st');
      expect(config.goldKeys('chrome-wimp')!['Renderer'], 'wimp');
      expect(config.goldKeys('chrome-wimp-st')!['Renderer'], 'wimp_st');
      // No variant, no key; the web paragraph is one.
      expect(config.goldKeys('chrome-webparagraph'), <String, String>{
        'Platform': 'linux',
        'Browser': 'chrome',
        'Renderer': 'canvaskit',
        'WebParagraph': 'true',
      });
      // A browser felt takes no screenshots of has no keys, though felt makes
      // a client for its suites.
      expect(FeltConfig.noScreenshotBrowsers, <String>{'firefox', 'edge'});
      expect(config.goldKeys('firefox-skwasm'), isNull);
      // No client: Safari, and a bundle of several compile configurations.
      expect(config.goldKeys('safari-canvaskit'), isNull);
      expect(config.goldKeys('chrome-fallbacks'), isNull);
    });

    test('the keys go into the Starlark dict sorted, for the suites that have them', () {
      final String starlark = FeltConfig.parse(goldYaml).toStarlark();
      expect(
        starlark,
        contains(
          '        "chrome-coi-skwasm": {\n'
          '            "artifact_deps": [],\n'
          '            "gold_keys": {"Browser": "chrome", "CanvasKitVariant": "chromium", '
          '"Platform": "linux", "Renderer": "skwasm", "Wasm": "true"},\n'
          '            "run_config": "chrome-coi",\n',
        ),
      );
      expect(
        starlark,
        contains(
          '            "gold_keys": {"Browser": "chrome", "Platform": "linux", '
          '"Renderer": "canvaskit", "WebParagraph": "true"},\n'
          '            "run_config": "chrome-webparagraph",\n',
        ),
      );
      for (final suite in <String>['safari-canvaskit', 'chrome-fallbacks']) {
        expect(
          starlark,
          contains(
            '        "$suite": {\n            "artifact_deps": [],\n            "run_config": ',
          ),
          reason: suite,
        );
      }
    });

    test("felt's method as it is written is accepted; annotations and a comma may go", () {
      FeltConfig.checkGoldKeys(runSuiteStep);
      final String plain = runSuiteStep
          .replaceFirst('final Renderer renderer', 'final renderer')
          .replaceFirst('final CanvasKitVariant? variant', 'final variant')
          .replaceFirst('final bool singleThreaded', 'final singleThreaded')
          .replaceFirst('String rendererName', 'var rendererName')
          .replaceFirst('final bool isWebParagraph', 'final isWebParagraph')
          .replaceFirst('final dimensions = <String, String>{', 'final dimensions = {')
          .replaceFirst("'WebParagraph': 'true',", "'WebParagraph': 'true'");
      expect(RegExp(r'final (Renderer|CanvasKitVariant\?|bool) ').allMatches(plain), isEmpty);
      FeltConfig.checkGoldKeys(plain);
    });

    test('a method written another way is refused, and the message says what was not found', () {
      void refused(String from, String to, String message) {
        final String source = runSuiteStep.replaceFirst(from, to);
        expect(source, isNot(runSuiteStep), reason: from);
        expect(
          () => FeltConfig.checkGoldKeys(source),
          throwsA(
            isA<FormatException>().having((FormatException e) => e.message, 'message', message),
          ),
          reason: from,
        );
      }

      refused(
        'Future<SkiaGoldClient?> _createSkiaClient() async {',
        'Future<SkiaGoldClient?> _makeSkiaClient() async {',
        'there is no method _createSkiaClient',
      );
      refused(
        'compileConfigs.length > 1',
        'compileConfigs.length > 2',
        '_createSkiaClient no longer starts by making no client for a bundle of several compile '
            'configurations',
      );
      refused(
        'BrowserName.safari',
        'BrowserName.edge',
        '_createSkiaClient no longer makes no client for Safari',
      );
      refused(
        'compileConfigs.first.compiler == Compiler.dart2wasm',
        'compileConfigs.last.compiler == Compiler.dart2wasm',
        "_createSkiaClient no longer takes the renderer and the compiler from the bundle's first "
            'compile configuration',
      );
      refused(
        'suite.runConfig.enableWebParagraph;',
        'suite.runConfig.enableWebParagraph && isWasm;',
        "_createSkiaClient no longer takes the variant and the web paragraph from the suite's "
            'run configuration',
      );
      refused(
        "'skwasm_st' : 'skwasm'",
        "'skwasm_single' : 'skwasm'",
        '_createSkiaClient no longer names the skwasm renderer after wimp and the single thread '
            'the way the converter reads it',
      );
      refused(
        "'Browser': suite.runConfig.browser.name,",
        "'Browser': suite.runConfig.browser.name,\n      'Headless': 'true',",
        '_createSkiaClient no longer makes the keys Platform, Browser, Wasm, Renderer, '
            'CanvasKitVariant and WebParagraph the way the converter reads them',
      );
      refused(
        'dimensions: dimensions,',
        'dimensions: <String, String>{...dimensions, ...more},',
        '_createSkiaClient no longer gives the client those keys',
      );
      refused(
        'final bool isWebParagraph',
        "if (isWasm) {\n      rendererName = '\$rendererName-wasm';\n    }\n    final bool "
            'isWebParagraph',
        '_createSkiaClient names the renderer elsewhere than where the converter reads it',
      );
    });

    test("reads the engine's own run step, and its suites' keys", () {
      final String engine = p.normalize(p.join(Directory.current.path, '..', '..'));
      final step = File(p.join(engine, 'lib', 'web_ui', 'dev', 'steps', 'run_suite_step.dart'));
      expect(step.existsSync(), isTrue, reason: step.path);
      FeltConfig.checkGoldKeys(step.readAsStringSync());
      final config = FeltConfig.parse(
        File(p.join(engine, 'lib', 'web_ui', 'test', 'felt_config.yaml')).readAsStringSync(),
      );
      expect(config.goldKeys('chrome-dart2js-canvaskit-ui'), <String, String>{
        'Platform': 'linux',
        'Browser': 'chrome',
        'Renderer': 'canvaskit',
        'CanvasKitVariant': 'chromium',
      });
      expect(config.goldKeys('chrome-coi-dart2wasm-skwasm-ui')!['Renderer'], 'skwasm');
      expect(config.goldKeys('chrome-force-st-dart2wasm-skwasm-ui')!['Renderer'], 'skwasm_st');
      expect(config.goldKeys('chrome-dart2wasm-wimp-ui')!['Renderer'], 'wimp');
      expect(config.goldKeys('chrome-dart2js-webparagraph-ui')!['WebParagraph'], 'true');
      expect(config.goldKeys('safari-dart2js-canvaskit-ui'), isNull);
      expect(config.goldKeys('chrome-fallbacks'), isNull);
    });
  });

  group('FeltConfig.checkScreenshots', () {
    // felt's browser drivers, as far as screenshots go (dev/browser.dart,
    // dev/firefox.dart, dev/edge.dart).
    const base = '''
abstract class Browser {
  /// Returns whether this browser supports taking screenshots
  bool get supportsScreenshots => false;

  Future<Image> captureScreenshot(math.Rectangle<num> region) =>
      throw Exception('This browser does not support screenshots');
}
''';
    const firefox = '''
class Firefox extends Browser {
  factory Firefox(Uri url, BrowserInstallation installation, {bool debug = false}) {}
}
''';
    const edge = '''
class Edge extends Browser {
  factory Edge(Uri url) {}
}
''';
    const drivers = <String, String>{'firefox': firefox, 'edge': edge};

    void refused(String message, {String base = base, Map<String, String> drivers = drivers}) {
      expect(
        () => FeltConfig.checkScreenshots(base: base, drivers: drivers),
        throwsA(
          isA<FormatException>().having((FormatException e) => e.message, 'message', message),
        ),
        reason: message,
      );
    }

    test('drivers that leave the base class to say no are accepted', () {
      FeltConfig.checkScreenshots(base: base, drivers: drivers);
    });

    test('a base class that says anything else is refused', () {
      refused(
        'Browser no longer says `bool get supportsScreenshots => false;`',
        base: base.replaceFirst('=> false;', '=> true;'),
      );
      refused(
        'Browser no longer says `bool get supportsScreenshots => false;`',
        base: base.replaceFirst('supportsScreenshots', 'takesScreenshots'),
      );
    });

    test('a driver that begins to say whether it takes screenshots is refused, by name', () {
      refused(
        "firefox's driver now says whether it takes screenshots (supportsScreenshots)",
        drivers: <String, String>{
          ...drivers,
          'firefox': firefox.replaceFirst(
            'factory Firefox',
            '@override\n  bool get supportsScreenshots => Platform.isLinux;\n\n  factory Firefox',
          ),
        },
      );
      refused(
        "edge's driver no longer has a class that extends Browser",
        drivers: <String, String>{
          ...drivers,
          'edge': edge.replaceFirst('extends Browser', 'extends WebDriverBrowser'),
        },
      );
      refused('there is no driver for edge', drivers: <String, String>{'firefox': firefox});
    });

    test("reads the engine's own drivers, and its Firefox suites have no keys", () {
      final String dev = p.normalize(
        p.join(Directory.current.path, '..', '..', 'lib', 'web_ui', 'dev'),
      );
      FeltConfig.checkScreenshots(
        base: File(p.join(dev, 'browser.dart')).readAsStringSync(),
        drivers: <String, String>{
          for (final String browser in FeltConfig.noScreenshotBrowsers)
            browser: File(p.join(dev, '$browser.dart')).readAsStringSync(),
        },
      );
      final config = FeltConfig.parse(
        File(p.join(dev, '..', 'test', 'felt_config.yaml')).readAsStringSync(),
      );
      final firefoxSuites = <String>[
        for (final MapEntry<String, FeltTestSuite> suite in config.testSuites.entries)
          if (config.runConfigs[suite.value.runConfig]!.browser == 'firefox') suite.key,
      ];
      expect(firefoxSuites, isNotEmpty);
      for (final suite in firefoxSuites) {
        expect(config.goldKeys(suite), isNull, reason: suite);
      }
    });
  });

  group('FeltTestFont', () {
    const families = <String>['Ahem', 'Roboto', 'Noto Naskh Arabic UI'];
    const files = <String>[
      'ahem.ttf',
      'Roboto-VariableFont_wdth,wght.ttf',
      'NotoNaskhArabic-Regular.ttf',
    ];

    test(
      "reads the copy step's fonts in its table's order, and what the manifest says of each",
      () {
        final List<FeltTestFont> fonts = FeltTestFont.parseCopyStep(copyStep);
        expect(fonts.map((FeltTestFont font) => font.family), families);
        expect(fonts.map((FeltTestFont font) => font.file), files);
        expect(fonts[0].descriptors, isEmpty);
        expect(fonts[1].descriptors, <String, String>{'weight': '100 900'});
        expect(fonts[2].descriptors, isEmpty);
      },
    );

    test('type annotations and trailing commas may come and go', () {
      final String plain = copyStep
          .replaceFirst('const testFonts = <String, String>{', 'const testFonts = {')
          .replaceFirst('final String fontsPath', 'final fontsPath')
          .replaceFirst("'fonts',\n    );", "'fonts'\n    );")
          .replaceFirst('final fontManifest = <dynamic>[];', 'final fontManifest = [];')
          .replaceFirst('final MapEntry<String, String> fontEntry', 'final fontEntry')
          .replaceFirst('final String family', 'final family')
          .replaceFirst('final String fontFile', 'final fontFile')
          .replaceFirst('fontManifest.add(<String, dynamic>{', 'fontManifest.add({')
          .replaceFirst("'fonts': <dynamic>[", "'fonts': [")
          .replaceFirst("<String, String>{\n            'asset'", "{\n            'asset'")
          .replaceFirst("'weight': '100 900',", "'weight': '100 900'");
      expect(RegExp('<String, (String|dynamic)>|<dynamic>').allMatches(plain), isEmpty);
      final List<FeltTestFont> fonts = FeltTestFont.parseCopyStep(plain);
      expect(fonts.map((FeltTestFont font) => font.family), families);
      expect(fonts.map((FeltTestFont font) => font.file), files);
      expect(fonts[1].descriptors, <String, String>{'weight': '100 900'});
    });

    test('a method written another way is refused, and the message says what was not found', () {
      void refused(String from, String to, String message) {
        final String source = copyStep.replaceFirst(from, to);
        expect(source, isNot(copyStep), reason: from);
        expect(
          () => FeltTestFont.parseCopyStep(source),
          throwsA(
            isA<FormatException>().having((FormatException e) => e.message, 'message', message),
          ),
          reason: from,
        );
      }

      refused('copyTestFonts()', 'copyFonts()', 'there is no method copyTestFonts');
      refused(
        "'Ahem': 'ahem.ttf',",
        "'Ahem': ahem,",
        'copyTestFonts has no table of families and files (testFonts)',
      );
      refused(
        "'third_party',",
        "'fonts_of_another_place',",
        'copyTestFonts no longer takes the fonts from txt/third_party/fonts',
      );
      refused(
        "'assets', 'fonts', fontFile",
        "'assets', 'test_fonts', fontFile",
        "copyTestFonts no longer copies a font to the artifacts' assets/fonts under its own name",
      );
      refused(
        "withIndent('  ')",
        "withIndent('    ')",
        "copyTestFonts no longer writes the manifest to the artifacts' assets/FontManifest.json, "
            'indented by two spaces',
      );
      refused(
        "'family': family,",
        "'family': family.toLowerCase(),",
        'copyTestFonts no longer writes one FontManifest.json entry a font the way the converter '
            'reads it',
      );
      refused(
        'await fontManifestFile.create',
        'fontManifest.shuffle();\n    await fontManifestFile.create',
        'copyTestFonts touches fontManifest elsewhere than where it is made, filled and written',
      );
      refused(
        "family == 'Roboto'",
        "family == 'Robot'",
        'copyTestFonts describes a family its table does not have: Robot',
      );
    });

    test('the fonts go into the Starlark dict in their own order, each with its descriptors', () {
      final String starlark = FeltConfig.parse(
        yaml,
        testFonts: FeltTestFont.parseCopyStep(copyStep),
      ).toStarlark();
      expect(
        starlark,
        contains(
          '    "test_fonts": [\n'
          '        {"family": "Ahem", "file": "ahem.ttf"},\n'
          '        {"descriptors": {"weight": "100 900"}, "family": "Roboto", '
          '"file": "Roboto-VariableFont_wdth,wght.ttf"},\n'
          '        {"family": "Noto Naskh Arabic UI", "file": "NotoNaskhArabic-Regular.ttf"},\n'
          '    ],\n'
          '    "test_sets": {\n',
        ),
      );
      // No font, an empty list, as buildifier writes one.
      expect(FeltConfig.parse(yaml).toStarlark(), contains('    "test_fonts": [],\n'));
    });

    test("reads the engine's own copy step, whose fonts are in txt/third_party/fonts", () {
      final String engine = p.normalize(p.join(Directory.current.path, '..', '..'));
      final file = File(
        p.join(engine, 'lib', 'web_ui', 'dev', 'steps', 'copy_artifacts_step.dart'),
      );
      expect(file.existsSync(), isTrue, reason: file.path);
      final List<FeltTestFont> fonts = FeltTestFont.parseCopyStep(file.readAsStringSync());
      expect(fonts, isNotEmpty);
      for (final font in fonts) {
        expect(
          File(p.join(engine, 'txt', 'third_party', 'fonts', font.file)).existsSync(),
          isTrue,
          reason: font.file,
        );
      }
    });
  });
}
