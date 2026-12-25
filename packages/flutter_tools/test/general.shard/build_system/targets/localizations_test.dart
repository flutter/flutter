// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/memory.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/depfile.dart';
import 'package:flutter_tools/src/build_system/targets/localizations.dart';
import 'package:flutter_tools/src/localizations/localizations_utils.dart';

import '../../../src/common.dart';
import '../../../src/fake_process_manager.dart';
import '../../../src/fakes.dart';

const _target = GenerateLocalizationsTarget();
const _arbDirectoryFileName = 'gen_localizations_arb_directory.txt';

void main() {
  test('generateLocalizations is skipped if l10n.yaml does not exist.', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final environment = Environment.test(
      fileSystem.currentDirectory,
      artifacts: Artifacts.test(),
      featureFlags: TestFeatureFlags(),
      fileSystem: fileSystem,
      logger: BufferLogger.test(),
      processManager: FakeProcessManager.any(),
    );

    expect(await const GenerateLocalizationsTarget().canSkip(environment), true);

    environment.projectDir.childFile('l10n.yaml').createSync();

    expect(await const GenerateLocalizationsTarget().canSkip(environment), false);
  });

  test('parseLocalizationsOptions handles valid yaml configuration', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final File configFile = fileSystem.file('l10n.yaml')
      ..writeAsStringSync('''
arb-dir: arb
template-arb-file: example.arb
output-localization-file: bar
untranslated-messages-file: untranslated
output-class: Foo
header-file: header
header: HEADER
use-deferred-loading: true
preferred-supported-locales: en_US
required-resource-attributes: false
nullable-getter: false
use-explicit-plural-values: true
''');

    final LocalizationOptions options = parseLocalizationsOptionsFromYAML(
      file: configFile,
      logger: BufferLogger.test(),
      fileSystem: fileSystem,
      defaultArbDir: fileSystem.path.join('lib', 'l10n'),
    );

    expect(options.arbDir, Uri.parse('arb').path);
    expect(options.templateArbFile, Uri.parse('example.arb').path);
    expect(options.outputLocalizationFile, Uri.parse('bar').path);
    expect(options.untranslatedMessagesFile, Uri.parse('untranslated').path);
    expect(options.outputClass, 'Foo');
    expect(options.headerFile, Uri.parse('header').path);
    expect(options.header, 'HEADER');
    expect(options.useDeferredLoading, true);
    expect(options.preferredSupportedLocales, <String>['en_US']);
    expect(options.requiredResourceAttributes, false);
    expect(options.nullableGetter, false);
    expect(options.useExplicitPluralValues, true);
  });

  test('parseLocalizationsOptions refuses synthetic-package: true', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final File configFile = fileSystem.file('l10n.yaml')
      ..writeAsStringSync('''
arb-dir: arb
synthetic-package: true
template-arb-file: example.arb
output-localization-file: bar
untranslated-messages-file: untranslated
output-class: Foo
header-file: header
header: HEADER
use-deferred-loading: true
preferred-supported-locales: en_US
required-resource-attributes: false
nullable-getter: false
''');

    expect(
      () => parseLocalizationsOptionsFromYAML(
        file: configFile,
        logger: BufferLogger.test(),
        fileSystem: fileSystem,
        defaultArbDir: fileSystem.path.join('lib', 'l10n'),
      ),
      throwsToolExit(message: 'synthetic-package'),
    );
  });

  test('parseLocalizationsOptions warns on synthetic-package: false', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final File configFile = fileSystem.file('l10n.yaml')
      ..writeAsStringSync('''
arb-dir: arb
synthetic-package: false
template-arb-file: example.arb
output-localization-file: bar
untranslated-messages-file: untranslated
output-class: Foo
header-file: header
header: HEADER
use-deferred-loading: true
preferred-supported-locales: en_US
required-resource-attributes: false
nullable-getter: false
''');

    final logger = BufferLogger.test();
    expect(
      () => parseLocalizationsOptionsFromYAML(
        file: configFile,
        logger: logger,
        fileSystem: fileSystem,
        defaultArbDir: fileSystem.path.join('lib', 'l10n'),
      ),
      returnsNormally,
    );

    expect(logger.warningText, contains('synthetic-package'));
  });

  test('parseLocalizationsOptions handles preferredSupportedLocales as list', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final File configFile = fileSystem.file('l10n.yaml')
      ..writeAsStringSync('''
preferred-supported-locales: ['en_US', 'de']
''');

    final LocalizationOptions options = parseLocalizationsOptionsFromYAML(
      file: configFile,
      logger: BufferLogger.test(),
      fileSystem: fileSystem,
      defaultArbDir: fileSystem.path.join('lib', 'l10n'),
    );

    expect(options.preferredSupportedLocales, <String>['en_US', 'de']);
  });

  test('parseLocalizationsOptions throws exception on invalid yaml configuration', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final File configFile = fileSystem.file('l10n.yaml')
      ..writeAsStringSync('''
use-deferred-loading: string
''');

    expect(
      () => parseLocalizationsOptionsFromYAML(
        file: configFile,
        logger: BufferLogger.test(),
        fileSystem: fileSystem,
        defaultArbDir: fileSystem.path.join('lib', 'l10n'),
      ),
      throwsException,
    );
  });

  test('parseLocalizationsOptions tool exits on malformed Yaml', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final File configFile = fileSystem.file('l10n.yaml')
      ..writeAsStringSync('''
template-arb-file: {name}_en.arb
''');

    expect(
      () => parseLocalizationsOptionsFromYAML(
        file: configFile,
        logger: BufferLogger.test(),
        fileSystem: fileSystem,
        defaultArbDir: fileSystem.path.join('lib', 'l10n'),
      ),
      throwsToolExit(),
    );
  });

  // Regression test for https://github.com/flutter/flutter/issues/110714.
  for (final (platformName, style, arbDir) in <(String, FileSystemStyle, String?)>[
    ('Linux', FileSystemStyle.posix, null),
    ('Linux', FileSystemStyle.posix, './lib/translations/'),
    ('Windows', FileSystemStyle.windows, null),
    ('Windows', FileSystemStyle.windows, 'lib/translations'),
  ]) {
    test(
      'new ARB files invalidate an incremental build ($platformName, ${arbDir ?? 'default arb-dir'})',
      () async {
        final FileSystem fileSystem = MemoryFileSystem.test(style: style);
        final Environment environment = _createLocalizationsEnvironment(
          fileSystem,
          platform: FakePlatform(operatingSystem: platformName.toLowerCase()),
          arbDir: arbDir,
        );

        final Directory translations = _createArbDirectory(environment, arbDir);
        _writeArb(translations, 'en', 'Hello World');
        final File generated = translations.childFile('app_localizations.dart');

        final Future<bool> Function() build = _incrementalBuild(environment);

        expect(await build(), isFalse);
        expect(generated.readAsStringSync(), isNot(contains("Locale('es')")));

        translations.childFile('notes.txt').writeAsStringSync('Not a localization input');
        translations.childFile(fileSystem.path.join('nested', 'app_fr.arb'))
          ..createSync(recursive: true)
          ..writeAsStringSync('{"helloWorld": "Bonjour"}');
        expect(await build(), isTrue);

        final File spanishArb = _writeArb(translations, 'es', 'Hola Mundo');
        final File generatedSpanish = translations.childFile('app_localizations_es.dart');
        expect(await build(), isFalse);
        expect(generated.readAsStringSync(), contains("Locale('es')"));
        expect(generatedSpanish.readAsStringSync(), contains('Hola Mundo'));
        expect(await build(), isTrue);

        spanishArb.deleteSync();
        expect(await build(), isFalse);
        expect(generated.readAsStringSync(), isNot(contains("Locale('es')")));
        expect(generatedSpanish.existsSync(), isFalse);
        expect(await build(), isTrue);
      },
    );
  }

  test('equivalent Windows paths in the localization depfile are not new inputs', () async {
    final fileSystem = MemoryFileSystem.test(style: FileSystemStyle.windows);
    final Environment environment = _createLocalizationsEnvironment(
      fileSystem,
      platform: FakePlatform(operatingSystem: 'windows'),
    );
    final Directory translations = _createArbDirectory(environment);
    final File template = _writeArb(translations, 'en', 'Hello World');
    expect(await _incrementalBuild(environment)(), isFalse);

    final File depfileFile = environment.buildDir.childFile(_target.depfiles.single);
    final Depfile depfile = environment.depFileService.parse(depfileFile);
    // The Windows memory filesystem is case-sensitive, so exercise the input
    // discovery comparison directly after changing the spelling in the depfile.
    environment.depFileService.writeToFile(
      Depfile(<File>[
        for (final File input in depfile.inputs)
          if (input.path == template.path)
            fileSystem.file(r'c:/TEST APP/lib\l10n\app_en.arb')
          else
            input,
      ], depfile.outputs),
      depfileFile,
    );
    final ResolvedFiles inputs = _target.resolveInputs(environment);
    expect(inputs.containsNewDepfile, isFalse);
    expect(inputs.sources.where((File input) => input.basename == 'app_en.arb'), hasLength(1));
  });

  test(
    'changing arb-dir makes incremental builds discover files only in the new directory',
    () async {
      final Environment environment = _createLocalizationsEnvironment(MemoryFileSystem.test());
      final Directory oldDir = _createArbDirectory(environment);
      _writeArb(oldDir, 'en', 'Hello from the old directory');
      final Future<bool> Function() build = _incrementalBuild(environment);
      expect(await build(), isFalse);

      final Directory newDir = _createArbDirectory(environment, 'lib/translations');
      _writeArb(newDir, 'en', 'Hello from the new directory');
      environment.projectDir.childFile('l10n.yaml').writeAsStringSync('''
arb-dir: lib/translations
format: false
''');
      expect(await build(), isFalse);
      expect(environment.buildDir.childFile(_arbDirectoryFileName).readAsStringSync(), newDir.path);
      expect(
        newDir.childFile('app_localizations_en.dart').readAsStringSync(),
        contains('Hello from the new directory'),
      );
      _writeArb(newDir, 'es', 'Hola Mundo');
      expect(await build(), isFalse);
      expect(
        newDir.childFile('app_localizations_es.dart').readAsStringSync(),
        contains('Hola Mundo'),
      );
      _writeArb(oldDir, 'fr', 'Bonjour');
      expect(await build(), isTrue);
    },
  );

  test('new ARBs invalidate the build cache across build system instances', () async {
    final Environment environment = _createLocalizationsEnvironment(MemoryFileSystem.test());
    final Directory translations = _createArbDirectory(environment);
    _writeArb(translations, 'en', 'Hello World');
    Future<bool> build() async =>
        _wasSkipped(await _buildSystem(environment).build(_target, environment));

    expect(await build(), isFalse);
    expect(await build(), isTrue);
    environment.buildDir.childFile(_arbDirectoryFileName).deleteSync();
    expect(await build(), isFalse);
    expect(await build(), isTrue);
    _writeArb(translations, 'es', 'Hola Mundo');
    expect(await build(), isFalse);
    expect(
      translations.childFile('app_localizations_es.dart').readAsStringSync(),
      contains('Hola Mundo'),
    );
    expect(await build(), isTrue);
  });

  test(
    'invalid ARB directory metadata is repaired without scanning the working directory',
    () async {
      final fileSystem = MemoryFileSystem.test();
      final Environment environment = _createLocalizationsEnvironment(
        fileSystem,
        arbDir: '.',
        projectDirectoryName: 'test app ',
      );
      final Directory translations = environment.projectDir;
      _writeArb(translations, 'en', 'Hello World');
      final File unrelatedArb = _writeArb(fileSystem.currentDirectory, 'fr', 'Bonjour');
      final Future<bool> Function() build = _incrementalBuild(environment);
      expect(await build(), isFalse);

      final File marker = environment.buildDir.childFile(_arbDirectoryFileName);
      for (final (description, contents) in <(String, List<int>)>[
        ('relative', '.'.codeUnits),
        ('empty', <int>[]),
        ('missing directory', '/missing'.codeUnits),
        ('invalid UTF-8', <int>[0xff]),
      ]) {
        marker.writeAsBytesSync(contents);
        final ResolvedFiles inputs = _target.resolveInputs(environment);
        expect(
          inputs.sources.map((File file) => file.path),
          isNot(contains(unrelatedArb.path)),
          reason: description,
        );
        expect(inputs.containsNewDepfile, isTrue, reason: description);
        expect(await build(), isFalse, reason: description);
        expect(marker.readAsStringSync(), translations.path, reason: description);
        expect(await build(), isTrue, reason: description);
      }

      _writeArb(translations, 'es', 'Hola Mundo');
      expect(await build(), isFalse);
      expect(
        translations.childFile('app_localizations_es.dart').readAsStringSync(),
        contains('Hola Mundo'),
      );
    },
  );

  test('an ARB added during generation still invalidates the next incremental build', () async {
    final processManager = FakeProcessManager.empty();
    final Environment environment = _createLocalizationsEnvironment(
      MemoryFileSystem.test(),
      processManager: processManager,
      format: true,
    );
    final Directory translations = _createArbDirectory(environment);
    _writeArb(translations, 'en', 'Hello World');
    final File generated = translations.childFile('app_localizations.dart');
    final File english = translations.childFile('app_localizations_en.dart');
    final File spanish = translations.childFile('app_localizations_es.dart');
    processManager.addCommands(<FakeCommand>[
      FakeCommand(
        command: <String>['Artifact.engineDartBinary', 'format', english.path, generated.path],
        onRun: (_) {
          // The first run has already determined its inputs before formatting.
          _writeArb(translations, 'es', 'Hola Mundo');
        },
      ),
      FakeCommand(
        command: <String>[
          'Artifact.engineDartBinary',
          'format',
          english.path,
          spanish.path,
          generated.path,
        ],
      ),
    ]);
    final Future<bool> Function() build = _incrementalBuild(environment);

    expect(await build(), isFalse);
    expect(spanish.existsSync(), isFalse);

    expect(await build(), isFalse);
    expect(generated.readAsStringSync(), contains("Locale('es')"));
    expect(spanish.readAsStringSync(), contains('Hola Mundo'));
    expect(processManager, hasNoRemainingExpectations);
  });

  // Regression test for https://github.com/flutter/flutter/issues/191072.
  test('GenerateLocalizationsTarget rebuilds when pubspec.yaml dependencies change', () async {
    const flutterLocalizationsImport =
        "import 'package:flutter_localizations/flutter_localizations.dart';";
    const materialUiImport =
        "import 'package:material_ui/material_ui.dart' show GlobalMaterialLocalizations;";

    final FileSystem fileSystem = MemoryFileSystem.test();
    final logger = BufferLogger.test();
    final platform = FakePlatform();
    final environment = Environment.test(
      fileSystem.currentDirectory,
      artifacts: Artifacts.test(),
      featureFlags: TestFeatureFlags(),
      fileSystem: fileSystem,
      logger: logger,
      platform: platform,
      processManager: FakeProcessManager.empty(),
    );

    environment.flutterRootDir
        .childFile(
          fileSystem.path.join(
            'packages',
            'flutter_tools',
            'lib',
            'src',
            'build_system',
            'targets',
            'localizations.dart',
          ),
        )
        .createSync(recursive: true);

    environment.projectDir.childFile('l10n.yaml')
      ..createSync(recursive: true)
      ..writeAsStringSync('format: false\n');
    environment.projectDir.childFile(fileSystem.path.join('lib', 'l10n', 'app_en.arb'))
      ..createSync(recursive: true)
      ..writeAsStringSync('''
{
  "@@locale": "en",
  "helloWorld": "Hello World"
}
''');
    final File pubspecFile = environment.projectDir.childFile('pubspec.yaml')
      ..createSync(recursive: true)
      ..writeAsStringSync('''
name: test_app
dependencies:
  flutter:
    sdk: flutter
flutter:
  generate: true
''');

    final buildSystem = FlutterBuildSystem(
      fileSystem: fileSystem,
      logger: logger,
      platform: platform,
    );

    final BuildResult firstResult = await buildSystem.build(
      const GenerateLocalizationsTarget(),
      environment,
    );
    expect(firstResult.hasException, false);

    final File generatedFile = environment.projectDir.childFile(
      fileSystem.path.join('lib', 'l10n', 'app_localizations.dart'),
    );
    expect(generatedFile.readAsStringSync(), contains(flutterLocalizationsImport));

    pubspecFile.writeAsStringSync('''
name: test_app
dependencies:
  flutter:
    sdk: flutter
  material_ui: ^1.0.0
flutter:
  generate: true
''');

    final BuildResult secondResult = await buildSystem.build(
      const GenerateLocalizationsTarget(),
      environment,
    );
    expect(secondResult.hasException, false);

    final String regeneratedContent = generatedFile.readAsStringSync();
    expect(regeneratedContent, contains(materialUiImport));
    expect(regeneratedContent, isNot(contains(flutterLocalizationsImport)));
  });
}

Environment _createLocalizationsEnvironment(
  FileSystem fileSystem, {
  Platform? platform,
  String? arbDir,
  bool format = false,
  FakeProcessManager? processManager,
  String projectDirectoryName = 'test app',
}) {
  final environment = Environment.test(
    fileSystem.currentDirectory,
    artifacts: Artifacts.test(),
    featureFlags: TestFeatureFlags(),
    fileSystem: fileSystem,
    logger: BufferLogger.test(),
    platform: platform ?? FakePlatform(),
    processManager: processManager ?? FakeProcessManager.empty(),
    projectDir: fileSystem.currentDirectory.childDirectory(projectDirectoryName)..createSync(),
  );
  environment.flutterRootDir
      .childFile(
        fileSystem.path.join(
          'packages',
          'flutter_tools',
          'lib',
          'src',
          'build_system',
          'targets',
          'localizations.dart',
        ),
      )
      .createSync(recursive: true);
  environment.projectDir.childFile('pubspec.yaml').writeAsStringSync('''
name: test_app
dependencies:
  flutter:
    sdk: flutter
flutter:
  generate: true
''');
  environment.projectDir
      .childFile('l10n.yaml')
      .writeAsStringSync('format: $format\n${arbDir == null ? '' : 'arb-dir: $arbDir\n'}');
  return environment;
}

FlutterBuildSystem _buildSystem(Environment environment) => FlutterBuildSystem(
  fileSystem: environment.fileSystem,
  logger: environment.logger,
  platform: environment.platform,
);

bool _wasSkipped(BuildResult result) {
  expect(result.success, isTrue, reason: result.exceptions.toString());
  return result.performance[_target.name]!.skipped;
}

Future<bool> Function() _incrementalBuild(Environment environment) {
  final FlutterBuildSystem buildSystem = _buildSystem(environment);
  BuildResult? previous;
  return () async {
    final BuildResult result = await buildSystem.buildIncremental(_target, environment, previous);
    previous = result;
    return _wasSkipped(result);
  };
}

Directory _createArbDirectory(Environment environment, [String? arbDir]) =>
    environment.projectDir.childDirectory(
      arbDir == null
          ? environment.fileSystem.path.join('lib', 'l10n')
          : environment.fileSystem.path.normalize(arbDir),
    )..createSync(recursive: true);

File _writeArb(Directory translations, String locale, String message) =>
    translations.childFile('app_$locale.arb')..writeAsStringSync('{"helloWorld": "$message"}');
