// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/memory.dart';
import 'package:file_testing/file_testing.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/convert.dart';
import 'package:flutter_tools/src/localizations/gen_l10n.dart';
import 'package:flutter_tools/src/localizations/gen_l10n_types.dart';
import 'package:flutter_tools/src/localizations/localizations_utils.dart';

import '../src/common.dart';
import '../src/fake_process_manager.dart';

const defaultTemplateArbFileName = 'app_en.arb';
const defaultOutputFileString = 'output-localization-file.dart';
const defaultClassNameString = 'AppLocalizations';
const singleMessageArbFileString = '''
{
  "title": "Title",
  "@title": {
    "description": "Title for the application."
  }
}''';
const twoMessageArbFileString = '''
{
  "title": "Title",
  "@title": {
    "description": "Title for the application."
  },
  "subtitle": "Subtitle",
  "@subtitle": {
    "description": "Subtitle for the application."
  }
}''';
const esArbFileName = 'app_es.arb';
const singleEsMessageArbFileString = '''
{
  "title": "Título"
}''';
const singleZhMessageArbFileString = '''
{
  "title": "标题"
}''';
const intlImportDartCode = '''
import 'package:intl/intl.dart' as intl;
''';
const foundationImportDartCode = '''
import 'package:flutter/foundation.dart';
''';

void _standardFlutterDirectoryL10nSetup(FileSystem fs) {
  final Directory l10nDirectory = fs.currentDirectory.childDirectory('lib').childDirectory('l10n')
    ..createSync(recursive: true);
  l10nDirectory.childFile(defaultTemplateArbFileName).writeAsStringSync(singleMessageArbFileString);
  l10nDirectory.childFile(esArbFileName).writeAsStringSync(singleEsMessageArbFileString);
  fs.file('pubspec.yaml')
    ..createSync(recursive: true)
    ..writeAsStringSync('''
flutter:
  generate: true
''');
}

void main() {
  late MemoryFileSystem fs;
  late BufferLogger logger;
  late Artifacts artifacts;
  late String defaultL10nPath;

  LocalizationsGenerator setupLocalizations(
    Map<String, String> localeToArbFile, {
    String? yamlFile,
    String? outputPathString,
    String? outputFileString,
    String? headerString,
    String? headerFile,
    String? untranslatedMessagesFile,
    bool isFromYaml = false,
    bool usesNullableGetter = true,
    String? inputsAndOutputsListPath,
    List<String>? preferredSupportedLocales,
    bool useDeferredLoading = false,
    bool useEscaping = false,
    bool areResourceAttributeRequired = false,
    bool suppressWarnings = false,
    bool relaxSyntax = false,
    bool useNamedParameters = false,
    bool useExplicitPluralValues = false,
    bool useIntl4x = false,
    void Function(Directory)? setup,
    FileSystem? fileSystem,
  }) {
    final Directory l10nDirectory = (fileSystem ?? fs).directory(defaultL10nPath)
      ..createSync(recursive: true);
    for (final String locale in localeToArbFile.keys) {
      l10nDirectory.childFile('app_$locale.arb').writeAsStringSync(localeToArbFile[locale]!);
    }
    if (setup != null) {
      setup(l10nDirectory);
    }
    return LocalizationsGenerator(
        fileSystem: fileSystem ?? fs,
        inputPathString: l10nDirectory.path,
        outputPathString: outputPathString ?? l10nDirectory.path,
        templateArbFileName: defaultTemplateArbFileName,
        outputFileString: outputFileString ?? defaultOutputFileString,
        classNameString: defaultClassNameString,
        headerString: headerString,
        headerFile: headerFile,
        logger: logger,
        untranslatedMessagesFile: untranslatedMessagesFile,
        inputsAndOutputsListPath: inputsAndOutputsListPath,
        usesNullableGetter: usesNullableGetter,
        preferredSupportedLocales: preferredSupportedLocales,
        useDeferredLoading: useDeferredLoading,
        useEscaping: useEscaping,
        areResourceAttributesRequired: areResourceAttributeRequired,
        suppressWarnings: suppressWarnings,
        useRelaxedSyntax: relaxSyntax,
        useNamedParameters: useNamedParameters,
        useExplicitPluralValues: useExplicitPluralValues,
        useIntl4x: useIntl4x,
        projectPathString: (fileSystem ?? fs).currentDirectory.path,
      )
      ..loadResources()
      ..writeOutputFiles(isFromYaml: isFromYaml);
  }

  String getGeneratedFileContent({String? locale}) {
    final fileName = locale == null
        ? 'output-localization-file.dart'
        : 'output-localization-file_$locale.dart';
    return fs.file(fs.path.join(defaultL10nPath, fileName)).readAsStringSync();
  }

  setUp(() {
    fs = MemoryFileSystem.test();
    logger = BufferLogger.test();
    artifacts = Artifacts.test();

    defaultL10nPath = fs.path.join('lib', 'l10n');
    precacheLanguageAndRegionTags();
  });

  group('Setters', () {
    test('setInputDirectory fails if the directory does not exist', () {
      expect(
        () => LocalizationsGenerator.inputDirectoryFromPath(fs, 'lib', fs.directory('bogus')),
        throwsA(
          isA<L10nException>().having(
            (L10nException e) => e.message,
            'message',
            contains('Make sure that the correct path was provided'),
          ),
        ),
      );
    });

    test('setting className fails if input string is empty', () {
      _standardFlutterDirectoryL10nSetup(fs);
      expect(
        () => LocalizationsGenerator.classNameFromString(''),
        throwsA(
          isA<L10nException>().having(
            (L10nException e) => e.message,
            'message',
            contains('cannot be empty'),
          ),
        ),
      );
    });

    test('sets absolute path of the target Flutter project', () {
      // Set up project directory.
      final Directory l10nDirectory =
          fs.currentDirectory
              .childDirectory('absolute')
              .childDirectory('path')
              .childDirectory('to')
              .childDirectory('flutter_project')
              .childDirectory('lib')
              .childDirectory('l10n')
            ..createSync(recursive: true);
      l10nDirectory
          .childFile(defaultTemplateArbFileName)
          .writeAsStringSync(singleMessageArbFileString);
      l10nDirectory.childFile(esArbFileName).writeAsStringSync(singleEsMessageArbFileString);

      // Run localizations generator in specified absolute path.
      final String flutterProjectPath = fs.path.join('absolute', 'path', 'to', 'flutter_project');
      LocalizationsGenerator(
          fileSystem: fs,
          projectPathString: flutterProjectPath,
          inputPathString: defaultL10nPath,
          outputPathString: defaultL10nPath,
          templateArbFileName: defaultTemplateArbFileName,
          outputFileString: defaultOutputFileString,
          classNameString: defaultClassNameString,
          logger: logger,
        )
        ..loadResources()
        ..writeOutputFiles();

      // Output files should be generated in the provided absolute path.
      expect(
        fs.isFileSync(
          fs.path.join(flutterProjectPath, 'lib', 'l10n', 'output-localization-file_en.dart'),
        ),
        true,
      );
      expect(
        fs.isFileSync(
          fs.path.join(flutterProjectPath, 'lib', 'l10n', 'output-localization-file_es.dart'),
        ),
        true,
      );
    });

    test('throws error when directory at absolute path does not exist', () {
      // Set up project directory.
      final Directory l10nDirectory =
          fs.currentDirectory.childDirectory('lib').childDirectory('l10n')
            ..createSync(recursive: true);
      l10nDirectory
          .childFile(defaultTemplateArbFileName)
          .writeAsStringSync(singleMessageArbFileString);
      l10nDirectory.childFile(esArbFileName).writeAsStringSync(singleEsMessageArbFileString);

      // Project path should be intentionally a directory that does not exist.
      expect(
        () => LocalizationsGenerator(
          fileSystem: fs,
          projectPathString: 'absolute/path/to/flutter_project',
          inputPathString: defaultL10nPath,
          outputPathString: defaultL10nPath,
          templateArbFileName: defaultTemplateArbFileName,
          outputFileString: defaultOutputFileString,
          classNameString: defaultClassNameString,
          logger: logger,
        ),
        throwsA(
          isA<L10nException>().having(
            (L10nException e) => e.message,
            'message',
            contains('Directory does not exist'),
          ),
        ),
      );
    });

    test('throws error when arb file does not exist', () {
      // Set up project directory.
      fs.currentDirectory.childDirectory('lib').childDirectory('l10n').createSync(recursive: true);

      // Arb file should be nonexistent in the l10n directory.
      expect(
        () => LocalizationsGenerator(
          fileSystem: fs,
          projectPathString: './',
          inputPathString: defaultL10nPath,
          outputPathString: defaultL10nPath,
          templateArbFileName: defaultTemplateArbFileName,
          outputFileString: defaultOutputFileString,
          classNameString: defaultClassNameString,
          logger: logger,
        ),
        throwsA(
          isA<L10nException>().having(
            (L10nException e) => e.message,
            'message',
            contains(', does not exist.'),
          ),
        ),
      );
    });

    group('className should only take valid Dart class names', () {
      setUp(() {
        _standardFlutterDirectoryL10nSetup(fs);
      });

      test('fails on string with spaces', () {
        expect(
          () => LocalizationsGenerator.classNameFromString('String with spaces'),
          throwsA(
            isA<L10nException>().having(
              (L10nException e) => e.message,
              'message',
              contains('is not a valid public Dart class name'),
            ),
          ),
        );
      });

      test('fails on non-alphanumeric symbols', () {
        expect(
          () => LocalizationsGenerator.classNameFromString('TestClass@123'),
          throwsA(
            isA<L10nException>().having(
              (L10nException e) => e.message,
              'message',
              contains('is not a valid public Dart class name'),
            ),
          ),
        );
      });

      test('fails on camel-case', () {
        expect(
          () => LocalizationsGenerator.classNameFromString('camelCaseClassName'),
          throwsA(
            isA<L10nException>().having(
              (L10nException e) => e.message,
              'message',
              contains('is not a valid public Dart class name'),
            ),
          ),
        );
      });

      test('fails when starting with a number', () {
        expect(
          () => LocalizationsGenerator.classNameFromString('123ClassName'),
          throwsA(
            isA<L10nException>().having(
              (L10nException e) => e.message,
              'message',
              contains('is not a valid public Dart class name'),
            ),
          ),
        );
      });
    });
  });

  test('correctly adds a headerString when it is set', () {
    final LocalizationsGenerator generator = setupLocalizations(<String, String>{
      'en': singleMessageArbFileString,
      'es': singleEsMessageArbFileString,
    }, headerString: '/// Sample header');
    expect(generator.header, '/// Sample header');
  });

  test('correctly adds a headerFile when it is set', () {
    final LocalizationsGenerator generator = setupLocalizations(
      <String, String>{'en': singleMessageArbFileString, 'es': singleEsMessageArbFileString},
      headerFile: 'header.txt',
      setup: (Directory l10nDirectory) {
        l10nDirectory.childFile('header.txt').writeAsStringSync('/// Sample header in a text file');
      },
    );
    expect(generator.header, '/// Sample header in a text file');
  });

  test('sets templateArbFileName with more than one underscore correctly', () {
    setupLocalizations(<String, String>{
      'en': singleMessageArbFileString,
      'es': singleEsMessageArbFileString,
    });
    final Directory outputDirectory = fs.directory(defaultL10nPath);
    expect(outputDirectory.childFile('output-localization-file.dart').existsSync(), isTrue);
    expect(outputDirectory.childFile('output-localization-file_en.dart').existsSync(), isTrue);
    expect(outputDirectory.childFile('output-localization-file_es.dart').existsSync(), isTrue);
  });

  test('filenames with invalid locales should not be recognized', () {
    expect(
      () {
        // This attempts to create 'app_localizations_en_CA_foo.arb'.
        setupLocalizations(<String, String>{
          'en': singleMessageArbFileString,
          'en_CA_foo': singleMessageArbFileString,
        });
      },
      throwsA(
        isA<L10nException>().having(
          (L10nException e) => e.message,
          'message',
          contains("The following .arb file's locale could not be determined"),
        ),
      ),
    );
  });

  test('correctly creates an untranslated messages file', () {
    final String untranslatedMessagesFilePath = fs.path.join(
      'lib',
      'l10n',
      'unimplemented_message_translations.json',
    );
    setupLocalizations(<String, String>{
      'en': twoMessageArbFileString,
      'es': singleMessageArbFileString,
    }, untranslatedMessagesFile: untranslatedMessagesFilePath);
    final String unimplementedOutputString = fs
        .file(untranslatedMessagesFilePath)
        .readAsStringSync();
    try {
      // Since ARB file is essentially JSON, decoding it should not fail.
      json.decode(unimplementedOutputString);
    } on Exception {
      fail('Parsing arb file should not fail');
    }
    expect(unimplementedOutputString, contains('es'));
    expect(unimplementedOutputString, contains('subtitle'));
  });

  test('does not include inherited keys in untranslated messages file', () {
    final String untranslatedMessagesFilePath = fs.path.join(
      'lib',
      'l10n',
      'unimplemented_message_translations.json',
    );
    setupLocalizations(<String, String>{
      'en': twoMessageArbFileString,
      'en_US': singleMessageArbFileString,
    }, untranslatedMessagesFile: untranslatedMessagesFilePath);
    final String unimplementedOutputString = fs
        .file(untranslatedMessagesFilePath)
        .readAsStringSync();
    try {
      json.decode(unimplementedOutputString);
    } on Exception {
      fail('Parsing arb file should not fail');
    }
    // en_US misses 'subtitle', but it is present in 'en' (base/template).
    // So it should NOT be in the untranslated messages file.
    expect(unimplementedOutputString, isNot(contains('en_US')));
    expect(unimplementedOutputString, isNot(contains('subtitle')));
  });

  test('correctly creates an untranslated messages file when project directory is '
      'not the current directory', () {
    // Regression test for https://github.com/flutter/flutter/issues/174205
    final String untranslatedMessagesFilePath = fs.path.join(
      'lib',
      'l10n',
      'unimplemented_message_translations.json',
    );

    final Directory projectRoot = fs.directory('/my/project/root/')..createSync(recursive: true);
    final Directory current = fs.currentDirectory;
    try {
      fs.currentDirectory = projectRoot;
      _standardFlutterDirectoryL10nSetup(fs);
    } finally {
      fs.currentDirectory = current;
    }
    final generator =
        LocalizationsGenerator(
            fileSystem: fs,
            inputPathString: defaultL10nPath,
            outputPathString: defaultL10nPath,
            templateArbFileName: defaultTemplateArbFileName,
            outputFileString: defaultOutputFileString,
            classNameString: defaultClassNameString,
            logger: logger,
            projectPathString: projectRoot.path,
            untranslatedMessagesFile: untranslatedMessagesFilePath,
          )
          ..loadResources()
          ..writeOutputFiles();
    expect(generator.untranslatedMessagesFile, exists);
  });

  test('untranslated messages suggestion is printed when translation is missing: '
      'command line message', () {
    setupLocalizations(<String, String>{
      'en': twoMessageArbFileString,
      'es': singleEsMessageArbFileString,
    });
    expect(
      logger.statusText,
      contains('To see a detailed report, use the --untranslated-messages-file'),
    );
    expect(
      logger.statusText,
      contains('flutter gen-l10n --untranslated-messages-file=desiredFileName.txt'),
    );
  });

  test('untranslated messages suggestion is printed when translation is missing: '
      'l10n.yaml message', () {
    setupLocalizations(<String, String>{
      'en': twoMessageArbFileString,
      'es': singleEsMessageArbFileString,
    }, isFromYaml: true);
    expect(
      logger.statusText,
      contains('To see a detailed report, use the untranslated-messages-file'),
    );
    expect(logger.statusText, contains('untranslated-messages-file: desiredFileName.txt'));
  });

  test('unimplemented messages suggestion is not printed when all messages '
      'are fully translated', () {
    setupLocalizations(<String, String>{
      'en': twoMessageArbFileString,
      'es': twoMessageArbFileString,
    });
    expect(logger.statusText, equals(''));
  });

  test('untranslated messages file included in generated JSON list of outputs', () {
    final String untranslatedMessagesFilePath = fs.path.join(
      'lib',
      'l10n',
      'unimplemented_message_translations.json',
    );
    setupLocalizations(
      <String, String>{'en': twoMessageArbFileString, 'es': singleEsMessageArbFileString},
      untranslatedMessagesFile: untranslatedMessagesFilePath,
      inputsAndOutputsListPath: defaultL10nPath,
    );
    final File inputsAndOutputsList = fs.file(
      fs.path.join(defaultL10nPath, 'gen_l10n_inputs_and_outputs.json'),
    );
    expect(inputsAndOutputsList.existsSync(), isTrue);
    final jsonResult = json.decode(inputsAndOutputsList.readAsStringSync()) as Map<String, dynamic>;
    expect(jsonResult.containsKey('outputs'), isTrue);
    final outputList = jsonResult['outputs'] as List<dynamic>;
    expect(outputList, contains(contains('unimplemented_message_translations.json')));
  });

  test('uses inputPathString as outputPathString when the outputPathString is null', () {
    _standardFlutterDirectoryL10nSetup(fs);
    LocalizationsGenerator(
        fileSystem: fs,
        inputPathString: defaultL10nPath,
        // outputPathString is intentionally not defined
        templateArbFileName: defaultTemplateArbFileName,
        outputFileString: defaultOutputFileString,
        classNameString: defaultClassNameString,
        logger: logger,
        projectPathString: fs.currentDirectory.path,
      )
      ..loadResources()
      ..writeOutputFiles();

    final Directory outputDirectory = fs.directory(defaultL10nPath);
    expect(outputDirectory.childFile('output-localization-file.dart').existsSync(), isTrue);
    expect(outputDirectory.childFile('output-localization-file_en.dart').existsSync(), isTrue);
    expect(outputDirectory.childFile('output-localization-file_es.dart').existsSync(), isTrue);
  });

  test('correctly generates output files in non-default output directory if it already exists', () {
    final Directory l10nDirectory = fs.currentDirectory.childDirectory(defaultL10nPath)
      ..createSync(recursive: true);

    l10nDirectory
        .childFile(defaultTemplateArbFileName)
        .writeAsStringSync(singleMessageArbFileString);
    l10nDirectory.childFile(esArbFileName).writeAsStringSync(singleEsMessageArbFileString);

    LocalizationsGenerator(
        fileSystem: fs,
        inputPathString: defaultL10nPath,
        outputPathString: fs.path.join('lib', 'l10n', 'output'),
        templateArbFileName: defaultTemplateArbFileName,
        outputFileString: defaultOutputFileString,
        classNameString: defaultClassNameString,
        logger: logger,
        projectPathString: fs.currentDirectory.path,
      )
      ..loadResources()
      ..writeOutputFiles();

    final Directory outputDirectory = fs.directory(defaultL10nPath).childDirectory('output');
    expect(outputDirectory.existsSync(), isTrue);
    expect(outputDirectory.childFile('output-localization-file.dart').existsSync(), isTrue);
    expect(outputDirectory.childFile('output-localization-file_en.dart').existsSync(), isTrue);
    expect(outputDirectory.childFile('output-localization-file_es.dart').existsSync(), isTrue);
  });

  test('correctly creates output directory if it does not exist and writes files in it', () {
    _standardFlutterDirectoryL10nSetup(fs);

    LocalizationsGenerator(
        fileSystem: fs,
        inputPathString: defaultL10nPath,
        outputPathString: fs.path.join('lib', 'l10n', 'output'),
        templateArbFileName: defaultTemplateArbFileName,
        outputFileString: defaultOutputFileString,
        classNameString: defaultClassNameString,
        logger: logger,
        projectPathString: fs.currentDirectory.path,
      )
      ..loadResources()
      ..writeOutputFiles();

    final Directory outputDirectory = fs.directory(defaultL10nPath).childDirectory('output');
    expect(outputDirectory.existsSync(), isTrue);
    expect(outputDirectory.childFile('output-localization-file.dart').existsSync(), isTrue);
    expect(outputDirectory.childFile('output-localization-file_en.dart').existsSync(), isTrue);
    expect(outputDirectory.childFile('output-localization-file_es.dart').existsSync(), isTrue);
  });

  test('generates nullable localizations class getter via static `of` method '
      'by default', () {
    final LocalizationsGenerator generator = setupLocalizations(<String, String>{
      'en': singleMessageArbFileString,
      'es': singleEsMessageArbFileString,
    });
    expect(generator.outputDirectory.existsSync(), isTrue);
    expect(
      generator.outputDirectory.childFile('output-localization-file.dart').existsSync(),
      isTrue,
    );
    expect(
      generator.outputDirectory.childFile('output-localization-file.dart').readAsStringSync(),
      contains('static AppLocalizations? of(BuildContext context)'),
    );
    expect(
      generator.outputDirectory.childFile('output-localization-file.dart').readAsStringSync(),
      contains('return Localizations.of<AppLocalizations>(context, AppLocalizations);'),
    );
  });

  test('can generate non-nullable localizations class getter via static `of` method ', () {
    final LocalizationsGenerator generator = setupLocalizations(<String, String>{
      'en': singleMessageArbFileString,
      'es': singleEsMessageArbFileString,
    }, usesNullableGetter: false);
    expect(generator.outputDirectory.existsSync(), isTrue);
    expect(
      generator.outputDirectory.childFile('output-localization-file.dart').existsSync(),
      isTrue,
    );
    expect(
      generator.outputDirectory.childFile('output-localization-file.dart').readAsStringSync(),
      contains('static AppLocalizations of(BuildContext context)'),
    );
    expect(
      generator.outputDirectory.childFile('output-localization-file.dart').readAsStringSync(),
      contains('return Localizations.of<AppLocalizations>(context, AppLocalizations)!;'),
    );
  });

  test('creates list of inputs and outputs when file path is specified', () {
    setupLocalizations(<String, String>{
      'en': singleMessageArbFileString,
      'es': singleEsMessageArbFileString,
    }, inputsAndOutputsListPath: defaultL10nPath);
    final File inputsAndOutputsList = fs.file(
      fs.path.join(defaultL10nPath, 'gen_l10n_inputs_and_outputs.json'),
    );
    expect(inputsAndOutputsList.existsSync(), isTrue);

    final jsonResult = json.decode(inputsAndOutputsList.readAsStringSync()) as Map<String, dynamic>;
    expect(jsonResult.containsKey('inputs'), isTrue);
    final inputList = jsonResult['inputs'] as List<dynamic>;
    expect(inputList, contains(fs.path.absolute('lib', 'l10n', 'app_en.arb')));
    expect(inputList, contains(fs.path.absolute('lib', 'l10n', 'app_es.arb')));

    expect(jsonResult.containsKey('outputs'), isTrue);
    final outputList = jsonResult['outputs'] as List<dynamic>;
    expect(
      outputList,
      contains(fs.path.absolute(defaultL10nPath, 'output-localization-file.dart')),
    );
    expect(
      outputList,
      contains(fs.path.absolute(defaultL10nPath, 'output-localization-file_en.dart')),
    );
    expect(
      outputList,
      contains(fs.path.absolute(defaultL10nPath, 'output-localization-file_es.dart')),
    );
  });

  test('generates normalized input & output file paths', () {
    const Platform platform = LocalPlatform();
    final FileSystem fs = MemoryFileSystem.test(
      style: platform.isWindows ? FileSystemStyle.windows : FileSystemStyle.posix,
    );
    setupLocalizations(
      <String, String>{'en': singleMessageArbFileString, 'es': singleEsMessageArbFileString},
      fileSystem: fs,
      inputsAndOutputsListPath: defaultL10nPath,
    );
    final File inputsAndOutputsList = fs.file(
      fs.path.join(defaultL10nPath, 'gen_l10n_inputs_and_outputs.json'),
    );
    expect(inputsAndOutputsList.existsSync(), isTrue);

    final jsonResult = json.decode(inputsAndOutputsList.readAsStringSync()) as Map<String, Object?>;
    final oppositeSeparator = platform.isWindows ? '/' : r'\';
    final inputList = jsonResult['inputs']! as List<Object?>;
    expect(inputList, everyElement(isNot(contains(oppositeSeparator))));
    final outputList = jsonResult['outputs']! as List<Object?>;
    expect(outputList, everyElement(isNot(contains(oppositeSeparator))));
  });

  test('setting both a headerString and a headerFile should fail', () {
    expect(
      () {
        setupLocalizations(
          <String, String>{'en': singleMessageArbFileString, 'es': singleEsMessageArbFileString},
          headerString: '/// Sample header in a text file',
          headerFile: 'header.txt',
          setup: (Directory l10nDirectory) {
            l10nDirectory
                .childFile('header.txt')
                .writeAsStringSync('/// Sample header in a text file');
          },
        );
      },
      throwsA(
        isA<L10nException>().having(
          (L10nException e) => e.message,
          'message',
          contains('Cannot accept both header and header file arguments'),
        ),
      ),
    );
  });

  test('setting a headerFile that does not exist should fail', () {
    expect(
      () {
        setupLocalizations(<String, String>{
          'en': singleMessageArbFileString,
          'es': singleEsMessageArbFileString,
        }, headerFile: 'header.txt');
      },
      throwsA(
        isA<L10nException>().having(
          (L10nException e) => e.message,
          'message',
          contains('Failed to read header file'),
        ),
      ),
    );
  });

  group('generateLocalizations', () {
    test('works even if CWD does not have a pubspec.yaml', () async {
      final Directory projectDir = fs.currentDirectory.childDirectory('project')
        ..createSync(recursive: true);
      final Directory l10nDirectory = projectDir.childDirectory('lib').childDirectory('l10n')
        ..createSync(recursive: true);
      l10nDirectory
          .childFile(defaultTemplateArbFileName)
          .writeAsStringSync(singleMessageArbFileString);
      l10nDirectory.childFile(esArbFileName).writeAsStringSync(singleEsMessageArbFileString);
      projectDir.childFile('pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
flutter:
  generate: true
''');

      final Logger logger = BufferLogger.test();
      logger.printError('An error output from a different tool in flutter_tools');

      // Should run without error.
      await generateLocalizations(
        fileSystem: fs,
        options: LocalizationOptions(
          arbDir: Uri.directory(defaultL10nPath).path,
          outputDir: Uri.directory(defaultL10nPath, windows: false).path,
          templateArbFile: Uri.file(defaultTemplateArbFileName, windows: false).path,
        ),
        logger: logger,
        projectDir: projectDir,
        dependenciesDir: fs.currentDirectory,
        artifacts: artifacts,
        processManager: FakeProcessManager.any(),
      );
    });

    test('other logs from flutter_tools does not affect gen-l10n', () async {
      _standardFlutterDirectoryL10nSetup(fs);

      final Logger logger = BufferLogger.test();
      logger.printError('An error output from a different tool in flutter_tools');

      // Should run without error.
      await generateLocalizations(
        fileSystem: fs,
        options: LocalizationOptions(
          arbDir: Uri.directory(defaultL10nPath).path,
          outputDir: Uri.directory(defaultL10nPath, windows: false).path,
          templateArbFile: Uri.file(defaultTemplateArbFileName, windows: false).path,
        ),
        logger: logger,
        projectDir: fs.currentDirectory,
        dependenciesDir: fs.currentDirectory,
        artifacts: artifacts,
        processManager: FakeProcessManager.any(),
      );
    });

    test('forwards arguments correctly', () async {
      _standardFlutterDirectoryL10nSetup(fs);
      final options = LocalizationOptions(
        header: 'HEADER',
        arbDir: Uri.directory(defaultL10nPath).path,
        useDeferredLoading: true,
        outputClass: 'Foo',
        outputLocalizationFile: Uri.file('bar.dart', windows: false).path,
        outputDir: Uri.directory(defaultL10nPath, windows: false).path,
        preferredSupportedLocales: <String>['es'],
        templateArbFile: Uri.file(defaultTemplateArbFileName, windows: false).path,
        untranslatedMessagesFile: Uri.file('untranslated', windows: false).path,
        requiredResourceAttributes: true,
        nullableGetter: false,
      );

      // Verify that values are correctly passed through the localizations target.
      final LocalizationsGenerator generator = await generateLocalizations(
        fileSystem: fs,
        options: options,
        logger: logger,
        projectDir: fs.currentDirectory,
        dependenciesDir: fs.currentDirectory,
        artifacts: artifacts,
        processManager: FakeProcessManager.any(),
      );

      expect(generator.inputDirectory.path, '/lib/l10n/');
      expect(generator.outputDirectory.path, '/lib/l10n/');
      expect(generator.templateArbFile.path, '/lib/l10n/app_en.arb');
      expect(generator.baseOutputFile.path, '/lib/l10n/bar.dart');
      expect(generator.className, 'Foo');
      expect(generator.preferredSupportedLocales.single, LocaleInfo.fromString('es'));
      expect(generator.header, 'HEADER');
      expect(generator.useDeferredLoading, isTrue);
      expect(generator.inputsAndOutputsListFile?.path, '/gen_l10n_inputs_and_outputs.json');
      expect(generator.projectDirectory.path, '/');
      expect(generator.areResourceAttributesRequired, isTrue);
      expect(generator.untranslatedMessagesFile?.path, '/untranslated');
      expect(generator.usesNullableGetter, isFalse);

      // Just validate one file.
      expect(fs.file('/lib/l10n/bar_en.dart').readAsStringSync(), '''
HEADER

// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'bar.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class FooEn extends Foo {
  FooEn([String locale = 'en']) : super(locale);

  @override
  String get title => 'Title';
}
''');
    });

    test('throws exception on missing flutter: generate: true flag', () async {
      _standardFlutterDirectoryL10nSetup(fs);

      // Missing flutter: generate: true should throw exception.
      fs.file('pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
flutter:
  uses-material-design: true
''');

      final options = LocalizationOptions(
        header: 'HEADER',
        headerFile: Uri.file('header', windows: false).path,
        arbDir: Uri.file('arb', windows: false).path,
        useDeferredLoading: true,
        outputClass: 'Foo',
        outputLocalizationFile: Uri.file('bar', windows: false).path,
        preferredSupportedLocales: <String>['en_US'],
        templateArbFile: Uri.file('example.arb', windows: false).path,
        untranslatedMessagesFile: Uri.file('untranslated', windows: false).path,
      );

      expect(
        () => generateLocalizations(
          fileSystem: fs,
          options: options,
          logger: BufferLogger.test(),
          projectDir: fs.currentDirectory,
          dependenciesDir: fs.currentDirectory,
          artifacts: artifacts,
          processManager: FakeProcessManager.any(),
        ),
        throwsToolExit(
          message:
              'Attempted to generate localizations code without having the '
              'flutter: generate flag turned on.',
        ),
      );
    });

    test('uses the same line terminator as pubspec.yaml', () async {
      _standardFlutterDirectoryL10nSetup(fs);

      fs.file('pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
flutter:\r
  generate: true\r
''');

      final options = LocalizationOptions(
        arbDir: fs.path.join('lib', 'l10n'),
        outputClass: defaultClassNameString,
        outputLocalizationFile: defaultOutputFileString,
      );
      await generateLocalizations(
        fileSystem: fs,
        options: options,
        logger: BufferLogger.test(),
        projectDir: fs.currentDirectory,
        dependenciesDir: fs.currentDirectory,
        artifacts: artifacts,
        processManager: FakeProcessManager.any(),
      );
      final String content = getGeneratedFileContent(locale: 'en');
      expect(content, contains('\r\n'));
    });

    test('blank lines generated nicely', () async {
      _standardFlutterDirectoryL10nSetup(fs);

      // Test without headers.
      await generateLocalizations(
        fileSystem: fs,
        options: LocalizationOptions(
          arbDir: Uri.directory(defaultL10nPath).path,
          outputDir: Uri.directory(defaultL10nPath, windows: false).path,
          templateArbFile: Uri.file(defaultTemplateArbFileName, windows: false).path,
        ),
        logger: BufferLogger.test(),
        projectDir: fs.currentDirectory,
        dependenciesDir: fs.currentDirectory,
        artifacts: artifacts,
        processManager: FakeProcessManager.any(),
      );

      expect(fs.file('/lib/l10n/app_localizations_en.dart').readAsStringSync(), '''
// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get title => 'Title';
}
''');

      // Test with headers.
      await generateLocalizations(
        fileSystem: fs,
        options: LocalizationOptions(
          header: 'HEADER',
          arbDir: Uri.directory(defaultL10nPath).path,
          outputDir: Uri.directory(defaultL10nPath, windows: false).path,
          templateArbFile: Uri.file(defaultTemplateArbFileName, windows: false).path,
        ),
        logger: logger,
        projectDir: fs.currentDirectory,
        dependenciesDir: fs.currentDirectory,
        artifacts: artifacts,
        processManager: FakeProcessManager.any(),
      );

      expect(fs.file('/lib/l10n/app_localizations_en.dart').readAsStringSync(), '''
HEADER

// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get title => 'Title';
}
''');
    });

    test('throws ToolExit when dart format fails', () async {
      _standardFlutterDirectoryL10nSetup(fs);
      final processManager = FakeProcessManager.list(<FakeCommand>[
        const FakeCommand(
          command: <String>[
            'Artifact.engineDartBinary',
            'format',
            '/lib/l10n/app_localizations_en.dart',
            '/lib/l10n/app_localizations_es.dart',
            '/lib/l10n/app_localizations.dart',
          ],
          exitCode: 65,
          stdout: 'Formatted no files in 0.00 seconds.',
          stderr: 'Could not format because the source could not be parsed.',
        ),
      ]);

      await expectLater(
        generateLocalizations(
          fileSystem: fs,
          options: LocalizationOptions(
            arbDir: Uri.directory(defaultL10nPath).path,
            outputDir: Uri.directory(defaultL10nPath, windows: false).path,
            templateArbFile: Uri.file(defaultTemplateArbFileName, windows: false).path,
          ),
          logger: BufferLogger.test(),
          projectDir: fs.currentDirectory,
          dependenciesDir: fs.currentDirectory,
          artifacts: artifacts,
          processManager: processManager,
        ),
        throwsToolExit(
          message: '''
`dart format` failed with exit code 65

stdout:
Formatted no files in 0.00 seconds.

stderr:
Could not format because the source could not be parsed.''',
        ),
      );
      expect(processManager, hasNoRemainingExpectations);
    });
  });

  group('loadResources', () {
    test('correctly initializes supportedLocales and supportedLanguageCodes properties', () {
      _standardFlutterDirectoryL10nSetup(fs);

      final generator = LocalizationsGenerator(
        fileSystem: fs,
        inputPathString: defaultL10nPath,
        outputPathString: defaultL10nPath,
        templateArbFileName: defaultTemplateArbFileName,
        outputFileString: defaultOutputFileString,
        classNameString: defaultClassNameString,
        logger: logger,
        projectPathString: fs.currentDirectory.path,
      )..loadResources();

      expect(generator.supportedLocales.contains(LocaleInfo.fromString('en')), true);
      expect(generator.supportedLocales.contains(LocaleInfo.fromString('es')), true);
    });

    test('correctly sorts supportedLocales and supportedLanguageCodes alphabetically', () {
      final Directory l10nDirectory =
          fs.currentDirectory.childDirectory('lib').childDirectory('l10n')
            ..createSync(recursive: true);
      // Write files in non-alphabetical order so that read performs in that order
      l10nDirectory.childFile('app_zh.arb').writeAsStringSync(singleZhMessageArbFileString);
      l10nDirectory.childFile('app_es.arb').writeAsStringSync(singleEsMessageArbFileString);
      l10nDirectory.childFile('app_en.arb').writeAsStringSync(singleMessageArbFileString);

      final generator = LocalizationsGenerator(
        fileSystem: fs,
        inputPathString: defaultL10nPath,
        outputPathString: defaultL10nPath,
        templateArbFileName: defaultTemplateArbFileName,
        outputFileString: defaultOutputFileString,
        classNameString: defaultClassNameString,
        logger: logger,
        projectPathString: fs.currentDirectory.path,
      )..loadResources();

      expect(generator.supportedLocales.first, LocaleInfo.fromString('en'));
      expect(generator.supportedLocales.elementAt(1), LocaleInfo.fromString('es'));
      expect(generator.supportedLocales.elementAt(2), LocaleInfo.fromString('zh'));
    });

    test('adds preferred locales to the top of supportedLocales and supportedLanguageCodes', () {
      final Directory l10nDirectory =
          fs.currentDirectory.childDirectory('lib').childDirectory('l10n')
            ..createSync(recursive: true);
      l10nDirectory.childFile('app_en.arb').writeAsStringSync(singleMessageArbFileString);
      l10nDirectory.childFile('app_es.arb').writeAsStringSync(singleEsMessageArbFileString);
      l10nDirectory.childFile('app_zh.arb').writeAsStringSync(singleZhMessageArbFileString);

      const preferredSupportedLocale = <String>['zh', 'es'];
      final generator = LocalizationsGenerator(
        fileSystem: fs,
        inputPathString: defaultL10nPath,
        outputPathString: defaultL10nPath,
        templateArbFileName: defaultTemplateArbFileName,
        outputFileString: defaultOutputFileString,
        classNameString: defaultClassNameString,
        preferredSupportedLocales: preferredSupportedLocale,
        logger: logger,
        projectPathString: fs.currentDirectory.path,
      )..loadResources();

      expect(generator.supportedLocales.first, LocaleInfo.fromString('zh'));
      expect(generator.supportedLocales.elementAt(1), LocaleInfo.fromString('es'));
      expect(generator.supportedLocales.elementAt(2), LocaleInfo.fromString('en'));
    });

    test('throws an error attempting to add preferred locales when there is no corresponding arb file for that locale', () {
      final Directory l10nDirectory =
          fs.currentDirectory.childDirectory('lib').childDirectory('l10n')
            ..createSync(recursive: true);
      l10nDirectory.childFile('app_en.arb').writeAsStringSync(singleMessageArbFileString);
      l10nDirectory.childFile('app_es.arb').writeAsStringSync(singleEsMessageArbFileString);
      l10nDirectory.childFile('app_zh.arb').writeAsStringSync(singleZhMessageArbFileString);

      const preferredSupportedLocale = <String>['am', 'es'];
      expect(
        () {
          LocalizationsGenerator(
            fileSystem: fs,
            inputPathString: defaultL10nPath,
            outputPathString: defaultL10nPath,
            templateArbFileName: defaultTemplateArbFileName,
            outputFileString: defaultOutputFileString,
            classNameString: defaultClassNameString,
            preferredSupportedLocales: preferredSupportedLocale,
            logger: logger,
            projectPathString: fs.currentDirectory.path,
          ).loadResources();
        },
        throwsA(
          isA<L10nException>().having(
            (L10nException e) => e.message,
            'message',
            contains("The preferred supported locale, 'am', cannot be added."),
          ),
        ),
      );
    });

    test('correctly sorts arbPathString alphabetically', () {
      final Directory l10nDirectory =
          fs.currentDirectory.childDirectory('lib').childDirectory('l10n')
            ..createSync(recursive: true);
      // Write files in non-alphabetical order so that read performs in that order
      l10nDirectory.childFile('app_zh.arb').writeAsStringSync(singleZhMessageArbFileString);
      l10nDirectory.childFile('app_es.arb').writeAsStringSync(singleEsMessageArbFileString);
      l10nDirectory.childFile('app_en.arb').writeAsStringSync(singleMessageArbFileString);

      final generator = LocalizationsGenerator(
        fileSystem: fs,
        inputPathString: defaultL10nPath,
        outputPathString: defaultL10nPath,
        templateArbFileName: defaultTemplateArbFileName,
        outputFileString: defaultOutputFileString,
        classNameString: defaultClassNameString,
        logger: logger,
        projectPathString: fs.currentDirectory.path,
      )..loadResources();

      expect(generator.arbPathStrings.first, fs.path.join('/', 'lib', 'l10n', 'app_en.arb'));
      expect(generator.arbPathStrings.elementAt(1), fs.path.join('/', 'lib', 'l10n', 'app_es.arb'));
      expect(generator.arbPathStrings.elementAt(2), fs.path.join('/', 'lib', 'l10n', 'app_zh.arb'));
    });

    test('correctly parses @@locale property in arb file', () {
      const arbFileWithEnLocale = '''
{
  "@@locale": "en",
  "title": "Title",
  "@title": {
    "description": "Title for the application"
  }
}''';

      const arbFileWithZhLocale = '''
{
  "@@locale": "zh",
  "title": "标题",
  "@title": {
    "description": "Title for the application"
  }
}''';

      final Directory l10nDirectory =
          fs.currentDirectory.childDirectory('lib').childDirectory('l10n')
            ..createSync(recursive: true);
      l10nDirectory.childFile('first_file.arb').writeAsStringSync(arbFileWithEnLocale);
      l10nDirectory.childFile('second_file.arb').writeAsStringSync(arbFileWithZhLocale);

      final generator = LocalizationsGenerator(
        fileSystem: fs,
        inputPathString: defaultL10nPath,
        outputPathString: defaultL10nPath,
        templateArbFileName: 'first_file.arb',
        outputFileString: defaultOutputFileString,
        classNameString: defaultClassNameString,
        logger: logger,
        projectPathString: fs.currentDirectory.path,
      )..loadResources();

      expect(generator.supportedLocales.contains(LocaleInfo.fromString('en')), true);
      expect(generator.supportedLocales.contains(LocaleInfo.fromString('zh')), true);
    });

    test(
      'correctly requires @@locale property in arb file to match the filename locale suffix',
      () {
        const arbFileWithEnLocale = '''
{
  "@@locale": "en",
  "title": "Stocks",
  "@title": {
    "description": "Title for the Stocks application"
  }
}''';

        const arbFileWithZhLocale = '''
{
  "@@locale": "zh",
  "title": "标题",
  "@title": {
    "description": "Title for the Stocks application"
  }
}''';

        final Directory l10nDirectory =
            fs.currentDirectory.childDirectory('lib').childDirectory('l10n')
              ..createSync(recursive: true);
        l10nDirectory.childFile('app_es.arb').writeAsStringSync(arbFileWithEnLocale);
        l10nDirectory.childFile('app_am.arb').writeAsStringSync(arbFileWithZhLocale);

        expect(
          () {
            LocalizationsGenerator(
              fileSystem: fs,
              inputPathString: defaultL10nPath,
              outputPathString: defaultL10nPath,
              templateArbFileName: 'app_es.arb',
              outputFileString: defaultOutputFileString,
              classNameString: defaultClassNameString,
              logger: logger,
              projectPathString: fs.currentDirectory.path,
            ).loadResources();
          },
          throwsA(
            isA<L10nException>().having(
              (L10nException e) => e.message,
              'message',
              contains('The locale specified in @@locale and the arb filename do not match.'),
            ),
          ),
        );
      },
    );

    test('handles pt_BR locale correctly', () {
      const ptArbFileString = '''
{
  "@@locale": "pt",
  "test": "test_PT"
}''';

      const ptBrArbFileString = '''
{
  "@@locale": "pt_BR",
  "test": "test_PT_BR"
}''';

      fs.currentDirectory.childDirectory('lib').childDirectory('l10n')
        ..createSync(recursive: true)
        ..childFile('pt.arb').writeAsStringSync(ptArbFileString)
        ..childFile('pt_BR.arb').writeAsStringSync(ptBrArbFileString);

      final generator = LocalizationsGenerator(
        fileSystem: fs,
        inputPathString: defaultL10nPath,
        outputPathString: defaultL10nPath,
        templateArbFileName: 'pt.arb',
        outputFileString: defaultOutputFileString,
        classNameString: defaultClassNameString,
        projectPathString: fs.currentDirectory.path,
        logger: logger,
      )..loadResources();

      expect(generator.supportedLocales.contains(LocaleInfo.fromString('pt')), true);
      expect(generator.supportedLocales.contains(LocaleInfo.fromString('pt_BR')), true);
    });

    test("throws when arb file's locale could not be determined", () {
      fs.currentDirectory.childDirectory('lib').childDirectory('l10n')
        ..createSync(recursive: true)
        ..childFile('app.arb').writeAsStringSync(singleMessageArbFileString);
      expect(
        () {
          LocalizationsGenerator(
            fileSystem: fs,
            inputPathString: defaultL10nPath,
            outputPathString: defaultL10nPath,
            templateArbFileName: 'app.arb',
            outputFileString: defaultOutputFileString,
            classNameString: defaultClassNameString,
            logger: logger,
            projectPathString: fs.currentDirectory.path,
          ).loadResources();
        },
        throwsA(
          isA<L10nException>().having(
            (L10nException e) => e.message,
            'message',
            contains('locale could not be determined'),
          ),
        ),
      );
    });

    test('throws when an empty string is used as a key', () {
      const arbFileStringWithEmptyResourceId = '''
{
  "market": "MARKET",
  "": {
    "description": "This key is invalid"
  }
}''';

      final Directory l10nDirectory =
          fs.currentDirectory.childDirectory('lib').childDirectory('l10n')
            ..createSync(recursive: true);
      l10nDirectory.childFile('app_en.arb').writeAsStringSync(arbFileStringWithEmptyResourceId);

      expect(
        () => LocalizationsGenerator(
          fileSystem: fs,
          inputPathString: defaultL10nPath,
          outputPathString: defaultL10nPath,
          templateArbFileName: 'app_en.arb',
          outputFileString: defaultOutputFileString,
          classNameString: defaultClassNameString,
          logger: logger,
          projectPathString: fs.currentDirectory.path,
        ).loadResources(),
        throwsA(
          isA<L10nException>().having(
            (L10nException e) => e.message,
            'message',
            contains('Invalid ARB resource name ""'),
          ),
        ),
      );
    });

    test('throws when the same locale is detected more than once', () {
      const secondMessageArbFileString = '''
{
  "market": "MARKET",
  "@market": {
    "description": "Label for the Market tab"
  }
}''';

      final Directory l10nDirectory =
          fs.currentDirectory.childDirectory('lib').childDirectory('l10n')
            ..createSync(recursive: true);
      l10nDirectory.childFile('app_en.arb').writeAsStringSync(singleMessageArbFileString);
      l10nDirectory.childFile('app2_en.arb').writeAsStringSync(secondMessageArbFileString);

      expect(
        () {
          LocalizationsGenerator(
            fileSystem: fs,
            inputPathString: defaultL10nPath,
            outputPathString: defaultL10nPath,
            templateArbFileName: 'app_en.arb',
            outputFileString: defaultOutputFileString,
            classNameString: defaultClassNameString,
            logger: logger,
            projectPathString: fs.currentDirectory.path,
          ).loadResources();
        },
        throwsA(
          isA<L10nException>().having(
            (L10nException e) => e.message,
            'message',
            contains("Multiple arb files with the same 'en' locale detected"),
          ),
        ),
      );
    });

    test('throws when the base locale does not exist', () {
      final Directory l10nDirectory =
          fs.currentDirectory.childDirectory('lib').childDirectory('l10n')
            ..createSync(recursive: true);
      l10nDirectory.childFile('app_en_US.arb').writeAsStringSync(singleMessageArbFileString);

      expect(
        () {
          LocalizationsGenerator(
            fileSystem: fs,
            inputPathString: defaultL10nPath,
            outputPathString: defaultL10nPath,
            templateArbFileName: 'app_en_US.arb',
            outputFileString: defaultOutputFileString,
            classNameString: defaultClassNameString,
            logger: logger,
            projectPathString: fs.currentDirectory.path,
          ).loadResources();
        },
        throwsA(
          isA<L10nException>().having(
            (L10nException e) => e.message,
            'message',
            contains('Arb file for a fallback, en, does not exist'),
          ),
        ),
      );
    });

    test('AppResourceBundle throws if file contains non-string value', () {
      const inputPathString = 'lib/l10n';
      const templateArbFileName = 'app_en.arb';
      const outputFileString = 'app_localizations.dart';
      const classNameString = 'AppLocalizations';

      fs.file(fs.path.join(inputPathString, templateArbFileName))
        ..createSync(recursive: true)
        ..writeAsStringSync('{ "helloWorld": "Hello World!" }');
      fs.file(fs.path.join(inputPathString, 'app_es.arb'))
        ..createSync(recursive: true)
        ..writeAsStringSync('{ "helloWorld": {} }');

      final generator = LocalizationsGenerator(
        fileSystem: fs,
        inputPathString: inputPathString,
        templateArbFileName: templateArbFileName,
        outputFileString: outputFileString,
        classNameString: classNameString,
        logger: logger,
        projectPathString: fs.currentDirectory.path,
      );
      expect(
        () => generator.loadResources(),
        throwsToolExit(
          message:
              'Localized message for key "helloWorld" in '
              '"/lib/l10n/app_es.arb" is not a string.',
        ),
      );
    });
  });

  group('writeOutputFiles', () {
    test('multiple messages with syntax error all log their errors', () {
      try {
        setupLocalizations(<String, String>{
          'en': r'''
{
  "msg1": "{",
  "msg2": "{ {"
}''',
        });
      } on L10nException catch (error) {
        expect(error.message, equals('Found syntax errors.'));
        expect(
          logger.errorText,
          contains('''
[app_en.arb:msg1] ICU Syntax Error: Expected "identifier" but found no tokens.
    {
      ^
[app_en.arb:msg2] ICU Syntax Error: Expected "identifier" but found "{".
    { {
      ^'''),
        );
      }
    });

    test('no description generates generic comment', () {
      setupLocalizations(<String, String>{
        'en': r'''
{
  "helloWorld": "Hello world!"
}''',
      });
      expect(getGeneratedFileContent(), contains('/// No description provided for @helloWorld.'));
    });

    test('multiline descriptions are correctly formatted as comments', () {
      setupLocalizations(<String, String>{
        'en': r'''
{
  "helloWorld": "Hello world!",
  "@helloWorld": {
    "description": "The generic example string in every language.\nUse this for tests!"
  }
}''',
      });
      expect(
        getGeneratedFileContent(),
        contains('''
  /// The generic example string in every language.
  /// Use this for tests!'''),
      );
    });

    test('message without placeholders - should generate code comment with description and template message translation', () {
      setupLocalizations(<String, String>{
        'en': singleMessageArbFileString,
        'es': singleEsMessageArbFileString,
      });
      final String content = getGeneratedFileContent();
      expect(content, contains('/// Title for the application.'));
      expect(
        content,
        contains('''
  /// In en, this message translates to:
  /// **'Title'**'''),
      );
    });

    test('template message translation handles newline characters', () {
      setupLocalizations(<String, String>{
        'en': r'''
{
  "title": "Title \n of the application",
  "@title": {
    "description": "Title for the application."
  }
}''',
        'es': singleEsMessageArbFileString,
      });
      final String content = getGeneratedFileContent();
      expect(content, contains('/// Title for the application.'));
      expect(
        content,
        contains(r'''
  /// In en, this message translates to:
  /// **'Title \n of the application'**'''),
      );
    });

    test('message with placeholders - should generate code comment with description and template message translation', () {
      setupLocalizations(<String, String>{
        'en': r'''
{
  "price": "The price of this item is: ${price}",
  "@price": {
    "description": "The price of an online shopping cart item.",
    "placeholders": {
      "price": {
        "type": "double",
        "format": "decimalPattern"
      }
    }
  }
}''',
        'es': r'''
{
  "price": "El precio de este artículo es: ${price}"
}''',
      });
      final String content = getGeneratedFileContent();
      expect(content, contains('/// The price of an online shopping cart item.'));
      expect(
        content,
        contains(r'''
  /// In en, this message translates to:
  /// **'The price of this item is: \${price}'**'''),
      );
    });

    test('should generate a file per language', () {
      setupLocalizations(<String, String>{
        'en': singleMessageArbFileString,
        'en_CA': '''
{
  "title": "Canadian Title"
}''',
      });
      expect(
        getGeneratedFileContent(locale: 'en'),
        contains('class AppLocalizationsEn extends AppLocalizations'),
      );
      expect(
        getGeneratedFileContent(locale: 'en'),
        contains('class AppLocalizationsEnCa extends AppLocalizationsEn'),
      );
      expect(() => getGeneratedFileContent(locale: 'en_US'), throwsException);
    });

    test('uses a script locale as the parent for a regional locale', () {
      final String untranslatedMessagesFilePath = fs.path.join(
        'lib',
        'l10n',
        'unimplemented_message_translations.json',
      );
      setupLocalizations(<String, String>{
        'en': twoMessageArbFileString,
        'zh': singleZhMessageArbFileString,
        'zh_Hant': '''
{
  "subtitle": "副標題"
}''',
        'zh_Hant_HK': '{}',
      }, untranslatedMessagesFile: untranslatedMessagesFilePath);

      final String content = getGeneratedFileContent(locale: 'zh');
      expect(content, contains('class AppLocalizationsZhHant extends AppLocalizationsZh'));
      expect(content, contains('class AppLocalizationsZhHantHk extends AppLocalizationsZhHant'));
      expect(content, contains('AppLocalizationsZhHant._withLocale(String locale): super(locale)'));
      expect(content, contains("AppLocalizationsZhHantHk(): super._withLocale('zh_Hant_HK')"));

      final untranslatedMessages = json.decode(
        fs.file(untranslatedMessagesFilePath).readAsStringSync(),
      ) as Map<String, Object?>;
      expect(untranslatedMessages, <String, Object?>{
        'zh': <String>['subtitle'],
      });
    });

    test('selects parent locales for script and country combinations', () {
      setupLocalizations(<String, String>{
        'en': singleMessageArbFileString,
        'sr': singleMessageArbFileString,
        'sr_Cyrl_RS': singleMessageArbFileString,
        'sr_Latn': singleMessageArbFileString,
        'sr_Latn_RS': singleMessageArbFileString,
        'sr_RS': singleMessageArbFileString,
      });

      final String content = getGeneratedFileContent(locale: 'sr');
      expect(content, contains('class AppLocalizationsSrLatn extends AppLocalizationsSr'));
      expect(content, contains('class AppLocalizationsSrRs extends AppLocalizationsSr'));
      expect(content, contains('class AppLocalizationsSrLatnRs extends AppLocalizationsSrLatn'));
      expect(content, contains('class AppLocalizationsSrCyrlRs extends AppLocalizationsSr'));
    });

    test('language imports are sorted when preferredSupportedLocaleString is given', () {
      const preferredSupportedLocales = <String>['zh'];
      setupLocalizations(<String, String>{
        'en': singleMessageArbFileString,
        'zh': singleZhMessageArbFileString,
        'es': singleEsMessageArbFileString,
      }, preferredSupportedLocales: preferredSupportedLocales);
      final String content = getGeneratedFileContent();
      expect(
        content,
        contains('''
import 'output-localization-file_en.dart';
import 'output-localization-file_es.dart';
import 'output-localization-file_zh.dart';
'''),
      );
    });

    // Regression test for https://github.com/flutter/flutter/issues/88356
    test('full output file suffix is retained', () {
      setupLocalizations(<String, String>{
        'en': singleMessageArbFileString,
      }, outputFileString: 'output-localization-file.g.dart');
      final String baseLocalizationsFile = fs
          .file(fs.path.join(defaultL10nPath, 'output-localization-file.g.dart'))
          .readAsStringSync();
      expect(
        baseLocalizationsFile,
        contains('''
import 'output-localization-file_en.g.dart';
'''),
      );

      final String englishLocalizationsFile = fs
          .file(fs.path.join(defaultL10nPath, 'output-localization-file_en.g.dart'))
          .readAsStringSync();
      expect(
        englishLocalizationsFile,
        contains('''
import 'output-localization-file.g.dart';
'''),
      );
    });

    test('throws an exception when invalid output file name is passed in', () {
      expect(
        () {
          setupLocalizations(<String, String>{
            'en': singleMessageArbFileString,
          }, outputFileString: 'asdf');
        },
        throwsA(
          isA<L10nException>().having(
            (L10nException e) => e.message,
            'message',
            allOf(
              contains('output-localization-file'),
              contains('asdf'),
              contains('is invalid'),
              contains('The file name must have a .dart extension.'),
            ),
          ),
        ),
      );
      expect(
        () {
          setupLocalizations(<String, String>{
            'en': singleMessageArbFileString,
          }, outputFileString: '.g.dart');
        },
        throwsA(
          isA<L10nException>().having(
            (L10nException e) => e.message,
            'message',
            allOf(
              contains('output-localization-file'),
              contains('.g.dart'),
              contains('is invalid'),
              contains('The base name cannot be empty.'),
            ),
          ),
        ),
      );
    });

    test('imports are deferred and loaded when useDeferredImports are set', () {
      setupLocalizations(<String, String>{
        'en': singleMessageArbFileString,
      }, useDeferredLoading: true);
      final String content = getGeneratedFileContent();
      expect(
        content,
        contains('''
import 'output-localization-file_en.dart' deferred as output-localization-file_en;
'''),
      );
      expect(content, contains('output-localization-file_en.loadLibrary()'));
    });

    group('placeholder tests', () {
      test('should automatically infer placeholders that are not explicitly defined', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "helloWorld": "Hello {name}"
}''',
        });
        final String content = getGeneratedFileContent(locale: 'en');
        expect(content, contains('String helloWorld(Object name) {'));
      });

      test('placeholder parameter list should be consistent between languages', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "helloWorld": "Hello {name}",
  "@helloWorld": {
    "placeholders": {
      "name": {}
    }
  }
}''',
          'es': '''
{
  "helloWorld": "Hola"
}
''',
        });
        expect(getGeneratedFileContent(locale: 'en'), contains('String helloWorld(Object name) {'));
        expect(getGeneratedFileContent(locale: 'es'), contains('String helloWorld(Object name) {'));
      });

      test('braces are ignored as special characters if placeholder does not exist', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "helloWorld": "Hello {name}",
  "@@helloWorld": {
    "placeholders": {
      "names": {}
    }
  }
}''',
        }, relaxSyntax: true);
        final String content = getGeneratedFileContent(locale: 'en');
        expect(content, contains("String get helloWorld => 'Hello {name}'"));
      });

      // Regression test for https://github.com/flutter/flutter/issues/163627
      //
      // If placeholders have no explicit type (like `int` or `String`) set
      // their type can be inferred.
      //
      // Later in the pipeline it is ensured that each locales placeholder types
      // matches the definitions in the template.
      //
      // If only the types of the template had been inferred,
      // and not for the translation there would be a mismatch:
      // in this case `num` for count and `null` (the default), which is incompatible
      // and `getSyntheticGeneratedFileContent` would throw an exception.
      //
      // This test ensures that both template and locale can be equally partially defined
      // in the arb.
      test('translation placeholder type definitions can be inferred for plurals', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "helloWorld": "{count, plural, one{Hello World!} other{Hello Worlds!}}",
  "@helloWorld": {
    "description": "The conventional newborn programmer greeting",
    "placeholders": {
      "count": {}
    }
  }
}''',
          'de': '''
{
  "helloWorld": "{count, plural, one{Hallo Welt!} other{Hallo Welten!}}",
  "@helloWorld": {
    "description": "The conventional newborn programmer greeting",
    "placeholders": {
      "count": {}
    }
  }
}''',
        });
        expect(getGeneratedFileContent(locale: 'en'), isA<String>());
      });
    });

    group('DateTime tests', () {
      test('imports package:intl', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "@@locale": "en",
  "springBegins": "Spring begins on {springStartDate}",
  "@springBegins": {
    "description": "The first day of spring",
    "placeholders": {
      "springStartDate": {
        "type": "DateTime",
        "format": "yMd"
      }
    }
  }
}''',
        });
        expect(getGeneratedFileContent(locale: 'en'), contains(intlImportDartCode));
      });

      test('throws an exception when improperly formatted date is passed in', () {
        expect(
          () {
            setupLocalizations(<String, String>{
              'en': '''
{
  "springBegins": "Spring begins on {springStartDate}",
  "@springBegins": {
    "placeholders": {
      "springStartDate": {
        "type": "DateTime",
        "format": "asdf"
      }
    }
  }
}''',
            });
          },
          throwsA(
            isA<L10nException>().having(
              (L10nException e) => e.message,
              'message',
              allOf(
                contains('message "springBegins"'),
                contains('locale "en"'),
                contains('asdf'),
                contains('springStartDate'),
                contains('does not have a corresponding DateFormat'),
              ),
            ),
          ),
        );
      });

      test('use standard date format whenever possible', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "springBegins": "Spring begins on {springStartDate}",
  "@springBegins": {
    "placeholders": {
      "springStartDate": {
        "type": "DateTime",
        "format": "yMd",
        "isCustomDateFormat": "true"
      }
    }
  }
}''',
        });
        final String content = getGeneratedFileContent(locale: 'en');
        expect(content, contains('DateFormat.yMd(localeName)'));
      });

      test('handle arbitrary formatted date', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "@@locale": "en",
  "springBegins": "Spring begins on {springStartDate}",
  "@springBegins": {
    "description": "The first day of spring",
    "placeholders": {
      "springStartDate": {
        "type": "DateTime",
        "format": "asdf o'clock",
        "isCustomDateFormat": "true"
      }
    }
  }
}''',
        });
        final String content = getGeneratedFileContent(locale: 'en');
        expect(content, contains(r"DateFormat('asdf o\'clock', localeName)"));
      });

      test('handle arbitrary formatted date with actual boolean', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "@@locale": "en",
  "springBegins": "Spring begins on {springStartDate}",
  "@springBegins": {
    "description": "The first day of spring",
    "placeholders": {
      "springStartDate": {
        "type": "DateTime",
        "format": "asdf o'clock",
        "isCustomDateFormat": true
      }
    }
  }
}''',
        });
        final String content = getGeneratedFileContent(locale: 'en');
        expect(content, contains(r"DateFormat('asdf o\'clock', localeName)"));
      });

      test('handles adding two valid formats', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "loggedIn": "Last logged in on {lastLoginDate}",
  "@loggedIn": {
    "placeholders": {
      "lastLoginDate": {
        "type": "DateTime",
        "format": "yMd+jms"
      }
    }
  }
}''',
        });
        final String content = getGeneratedFileContent(locale: 'en');
        expect(content, contains(r'DateFormat.yMd(localeName).add_jms()'));
      });

      test('handles adding three valid formats', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "loggedIn": "Last logged in on {lastLoginDate}",
  "@loggedIn": {
    "placeholders": {
      "lastLoginDate": {
        "type": "DateTime",
        "format": "yMMMMEEEEd+QQQQ+Hm"
      }
    }
  }
}''',
        });
        final String content = getGeneratedFileContent(locale: 'en');
        expect(content, contains(r'DateFormat.yMMMMEEEEd(localeName).add_QQQQ().add_Hm()'));
      });

      test('throws an exception when adding invalid formats', () {
        expect(
          () {
            setupLocalizations(<String, String>{
              'en': '''
{
  "loggedIn": "Last logged in on {lastLoginDate}",
  "@loggedIn": {
    "placeholders": {
      "lastLoginDate": {
        "type": "DateTime",
        "format": "foo+bar+baz"
      }
    }
  }
}''',
            });
          },
          throwsA(
            isA<L10nException>().having(
              (L10nException e) => e.message,
              'message',
              allOf(
                contains('message "loggedIn"'),
                contains('locale "en"'),
                contains('"foo+bar+baz"'),
                contains('lastLoginDate'),
                contains('contains at least one invalid date format'),
              ),
            ),
          ),
        );
      });

      test('throws an exception when adding formats and trailing plus sign', () {
        expect(
          () {
            setupLocalizations(<String, String>{
              'en': '''
{
  "loggedIn": "Last logged in on {lastLoginDate}",
  "@loggedIn": {
    "placeholders": {
      "lastLoginDate": {
        "type": "DateTime",
        "format": "yMd+Hm+"
      }
    }
  }
}''',
            });
          },
          throwsA(
            isA<L10nException>().having(
              (L10nException e) => e.message,
              'message',
              allOf(
                contains('message "loggedIn"'),
                contains('locale "en"'),
                contains('"yMd+Hm+"'),
                contains('lastLoginDate'),
                contains('contains at least one invalid date format'),
              ),
            ),
          ),
        );
      });

      test('throws an exception when no format attribute is passed in', () {
        expect(
          () {
            setupLocalizations(<String, String>{
              'en': '''
{
  "springBegins": "Spring begins on {springStartDate}",
  "@springBegins": {
    "description": "The first day of spring",
    "placeholders": {
      "springStartDate": {
        "type": "DateTime"
      }
    }
  }
}''',
            });
          },
          throwsA(
            isA<L10nException>().having(
              (L10nException e) => e.message,
              'message',
              allOf(
                contains('message "springBegins"'),
                contains('locale "en"'),
                contains('the "format" attribute needs to be set'),
              ),
            ),
          ),
        );
      });

      test('handle date with multiple locale', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "@@locale": "en",
  "springBegins": "Spring begins on {springStartDate}",
  "@springBegins": {
    "description": "The first day of spring",
    "placeholders": {
      "springStartDate": {
        "type": "DateTime",
        "format": "MMMd"
      }
    }
  }
}''',
          'ja': '''
{
  "@@locale": "ja",
  "springBegins": "春が始まるのは{springStartDate}",
  "@springBegins": {
    "placeholders": {
      "springStartDate": {
        "type": "DateTime",
        "format": "MMMMd"
      }
    }
  }
}''',
        });

        expect(getGeneratedFileContent(locale: 'en'), contains('intl.DateFormat.MMMd(localeName)'));
        expect(
          getGeneratedFileContent(locale: 'ja'),
          contains('intl.DateFormat.MMMMd(localeName)'),
        );
        expect(
          getGeneratedFileContent(locale: 'en'),
          contains('String springBegins(DateTime springStartDate)'),
        );
        expect(
          getGeneratedFileContent(locale: 'ja'),
          contains('String springBegins(DateTime springStartDate)'),
        );
      });

      test('handle date with multiple locale when only template has placeholders', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "@@locale": "en",
  "springBegins": "Spring begins on {springStartDate}",
  "@springBegins": {
    "description": "The first day of spring",
    "placeholders": {
      "springStartDate": {
        "type": "DateTime",
        "format": "MMMd"
      }
    }
  }
}''',
          'ja': '''
{
  "@@locale": "ja",
  "springBegins": "春が始まるのは{springStartDate}"
}''',
        });

        expect(getGeneratedFileContent(locale: 'en'), contains('intl.DateFormat.MMMd(localeName)'));
        expect(getGeneratedFileContent(locale: 'ja'), contains('intl.DateFormat.MMMd(localeName)'));
        expect(
          getGeneratedFileContent(locale: 'en'),
          contains('String springBegins(DateTime springStartDate)'),
        );
        expect(
          getGeneratedFileContent(locale: 'ja'),
          contains('String springBegins(DateTime springStartDate)'),
        );
      });

      test('handle date with multiple locale when there is unused placeholder', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "@@locale": "en",
  "springBegins": "Spring begins on {springStartDate}",
  "@springBegins": {
    "description": "The first day of spring",
    "placeholders": {
      "springStartDate": {
        "type": "DateTime",
        "format": "MMMd"
      }
    }
  }
}''',
          'ja': '''
{
  "@@locale": "ja",
  "springBegins": "春が始まるのは{springStartDate}",
  "@springBegins": {
    "description": "The first day of spring",
    "placeholders": {
      "notUsed": {
        "type": "DateTime",
        "format": "MMMMd"
      }
    }
  }
}''',
        });

        expect(getGeneratedFileContent(locale: 'en'), contains('intl.DateFormat.MMMd(localeName)'));
        expect(getGeneratedFileContent(locale: 'ja'), contains('intl.DateFormat.MMMd(localeName)'));
        expect(
          getGeneratedFileContent(locale: 'en'),
          contains('String springBegins(DateTime springStartDate)'),
        );
        expect(
          getGeneratedFileContent(locale: 'ja'),
          contains('String springBegins(DateTime springStartDate)'),
        );
        expect(getGeneratedFileContent(locale: 'ja'), isNot(contains('notUsed')));
      });

      test('handle date with multiple locale when placeholders are incompatible', () {
        expect(
          () {
            setupLocalizations(<String, String>{
              'en': '''
    {
      "@@locale": "en",
      "springBegins": "Spring begins on {springStartDate}",
      "@springBegins": {
        "description": "The first day of spring",
        "placeholders": {
          "springStartDate": {
            "type": "DateTime",
            "format": "MMMd"
          }
        }
      }
    }''',
              'ja': '''
    {
      "@@locale": "ja",
      "springBegins": "春が始まるのは{springStartDate}",
      "@springBegins": {
        "description": "The first day of spring",
        "placeholders": {
          "springStartDate": {
            "type": "String"
          }
        }
      }
    }''',
            });
          },
          throwsA(
            isA<L10nException>().having(
              (L10nException e) => e.message,
              'message',
              allOf(
                contains('placeholder "springStartDate"'),
                contains('locale "ja"'),
                contains(
                  '"type" resource attribute set to the type "String" in locale "ja", but it is "DateTime" in the template placeholder.',
                ),
              ),
            ),
          ),
        );
      });

      test(
        'handle date with multiple locale when non-template placeholder does not specify type',
        () {
          expect(
            () {
              setupLocalizations(<String, String>{
                'en': '''
    {
      "@@locale": "en",
      "springBegins": "Spring begins on {springStartDate}",
      "@springBegins": {
        "description": "The first day of spring",
        "placeholders": {
          "springStartDate": {
            "type": "DateTime",
            "format": "MMMd"
          }
        }
      }
    }''',
                'ja': '''
    {
      "@@locale": "ja",
      "springBegins": "春が始まるのは{springStartDate}",
      "@springBegins": {
        "description": "The first day of spring",
        "placeholders": {
          "springStartDate": {
            "format": "MMMMd"
          }
        }
      }
    }''',
              });
            },
            throwsA(
              isA<L10nException>().having(
                (L10nException e) => e.message,
                'message',
                allOf(
                  contains('placeholder "springStartDate"'),
                  contains('locale "ja"'),
                  contains(
                    'has its "type" resource attribute set to the type "Object" in locale "ja", but it is "DateTime" in the template placeholder.',
                  ),
                ),
              ),
            ),
          );
        },
      );

      test('handle ordinary formatted date and arbitrary formatted date', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "@@locale": "en",
  "springBegins": "Spring begins on {springStartDate}",
  "@springBegins": {
    "description": "The first day of spring",
    "placeholders": {
      "springStartDate": {
        "type": "DateTime",
        "format": "MMMd"
      }
    }
  }
}''',
          'ja': '''
{
  "@@locale": "ja",
  "springBegins": "春が始まるのは{springStartDate}",
  "@springBegins": {
    "placeholders": {
      "springStartDate": {
        "type": "DateTime",
        "format": "立春",
        "isCustomDateFormat": "true"
      }
    }
  }
}''',
        });

        expect(getGeneratedFileContent(locale: 'en'), contains('intl.DateFormat.MMMd(localeName)'));
        expect(getGeneratedFileContent(locale: 'ja'), contains(r"DateFormat('立春', localeName)"));
        expect(
          getGeneratedFileContent(locale: 'en'),
          contains('String springBegins(DateTime springStartDate)'),
        );
        expect(
          getGeneratedFileContent(locale: 'ja'),
          contains('String springBegins(DateTime springStartDate)'),
        );
      });

      test('handle arbitrary formatted date with multiple locale', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "@@locale": "en",
  "springBegins": "Spring begins on {springStartDate}",
  "@springBegins": {
    "description": "The first day of spring",
    "placeholders": {
      "springStartDate": {
        "type": "DateTime",
        "format": "asdf o'clock",
        "isCustomDateFormat": "true"
      }
    }
  }
}''',
          'ja': '''
{
  "@@locale": "ja",
  "springBegins": "春が始まるのは{springStartDate}",
  "@springBegins": {
    "placeholders": {
      "springStartDate": {
        "type": "DateTime",
        "format": "立春",
        "isCustomDateFormat": "true"
      }
    }
  }
}''',
        });

        expect(
          getGeneratedFileContent(locale: 'en'),
          contains(r"DateFormat('asdf o\'clock', localeName)"),
        );
        expect(getGeneratedFileContent(locale: 'ja'), contains(r"DateFormat('立春', localeName)"));
        expect(
          getGeneratedFileContent(locale: 'en'),
          contains('String springBegins(DateTime springStartDate)'),
        );
        expect(
          getGeneratedFileContent(locale: 'ja'),
          contains('String springBegins(DateTime springStartDate)'),
        );
      });
    });

    group('NumberFormat tests', () {
      test('imports package:intl', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "courseCompletion": "You have completed {progress} of the course.",
  "@courseCompletion": {
    "description": "The amount of progress the student has made in their class.",
    "placeholders": {
      "progress": {
        "type": "double",
        "format": "percentPattern"
      }
    }
  }
}''',
        });
        final String content = getGeneratedFileContent(locale: 'en');
        expect(content, contains(intlImportDartCode));
      });

      test('throws an exception when improperly formatted number is passed in', () {
        expect(
          () {
            setupLocalizations(<String, String>{
              'en': '''
{
  "courseCompletion": "You have completed {progress} of the course.",
  "@courseCompletion": {
    "description": "The amount of progress the student has made in their class.",
    "placeholders": {
      "progress": {
        "type": "double",
        "format": "asdf"
      }
    }
  }
}''',
            });
          },
          throwsA(
            isA<L10nException>().having(
              (L10nException e) => e.message,
              'message',
              allOf(
                contains('message "courseCompletion"'),
                contains('locale "en"'),
                contains('asdf'),
                contains('progress'),
                contains('does not have a corresponding NumberFormat'),
              ),
            ),
          ),
        );
      });
    });

    group('plural messages', () {
      test(
        'intl package import should be omitted in subclass files when no plurals are included',
        () {
          setupLocalizations(<String, String>{
            'en': singleMessageArbFileString,
            'es': singleEsMessageArbFileString,
          });
          expect(getGeneratedFileContent(locale: 'es'), contains(intlImportDartCode));
        },
      );

      test('warnings are generated when plural parts are repeated', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "helloWorlds": "{count,plural, =0{Hello}zero{hello} other{hi}}",
  "@helloWorlds": {
    "description": "Properly formatted but has redundant zero cases."
  }
}''',
        });
        expect(logger.hadWarningOutput, isTrue);
        expect(
          logger.warningText,
          contains('''
[app_en.arb:helloWorlds] ICU Syntax Warning: The plural part specified below is overridden by a later plural part.
    {count,plural, =0{Hello}zero{hello} other{hi}}
                   ^'''),
        );
      });

      test('undefined plural cases throws syntax error', () {
        try {
          setupLocalizations(<String, String>{
            'en': '''
{
  "count": "{count,plural, =0{None} =1{One} =2{Two} =3{Undefined Behavior!} other{Hmm...}}"
}''',
          });
        } on L10nException catch (error) {
          expect(error.message, contains('Found syntax errors.'));
          expect(logger.hadErrorOutput, isTrue);
          expect(
            logger.errorText,
            contains('''
[app_en.arb:count] The plural cases must be one of "=0", "=1", "=2", "zero", "one", "two", "few", "many", or "other.
    3 is not a valid plural case.
    {count,plural, =0{None} =1{One} =2{Two} =3{Undefined Behavior!} other{Hmm...}}
                                            ^'''),
          );
        }
      });

      test('explicit plural values are mapped to plural categories by default', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "itemCount": "{count,plural, =0{none} =1{exactly one} other{many}}"
}''',
        });
        final String content = getGeneratedFileContent(locale: 'en');
        expect(content, contains("zero: 'none',"));
        expect(content, contains("one: 'exactly one',"));
        expect(content, isNot(contains('count == ')));
      });

      test('explicit plural values generate exact-match checks before intl.Intl.pluralLogic', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "itemCount": "{count,plural, =0{none} =1{exactly one} one{{count} item} other{{count} items}}"
}''',
        }, useExplicitPluralValues: true);
        expect(logger.hadWarningOutput, isFalse);
        expect(
          getGeneratedFileContent(locale: 'en'),
          contains(r'''
    String _temp0 = count == 0
        ? 'none'
        : count == 1
        ? 'exactly one'
        : intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count items',
      one: '$count item',
    );'''),
        );
      });

      test('explicit plural values are not passed as plural categories', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "itemCount": "{count,plural, =0{none} =1{exactly one} =2{exactly two} other{many}}"
}''',
        }, useExplicitPluralValues: true);
        final String content = getGeneratedFileContent(locale: 'en');
        expect(content, contains("count == 0\n        ? 'none'"));
        expect(content, contains("count == 1\n        ? 'exactly one'"));
        expect(content, contains("count == 2\n        ? 'exactly two'"));
        expect(content, isNot(contains('zero:')));
        expect(content, isNot(contains('one:')));
        expect(content, isNot(contains('two:')));
        expect(content, contains("other: 'many',"));
      });

      test('explicit plural values without categories only emit other', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "itemCount": "{count,plural, =5{five} other{many}}"
}''',
        }, useExplicitPluralValues: true);
        expect(
          getGeneratedFileContent(locale: 'en'),
          contains(r'''
    String _temp0 = count == 5
        ? 'five'
        : intl.Intl.pluralLogic('''),
        );
      });

      test('plural messages without explicit values are unchanged by the option', () {
        const arb = '''
{
  "itemCount": "{count,plural, zero{none} one{one} other{many}}"
}''';
        setupLocalizations(<String, String>{'en': arb});
        final String withoutOption = getGeneratedFileContent(locale: 'en');
        setupLocalizations(<String, String>{'en': arb}, useExplicitPluralValues: true);
        expect(getGeneratedFileContent(locale: 'en'), withoutOption);
      });

      test('explicit plural values and plural categories coexist without warnings', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "itemCount": "{count,plural, =0{none} zero{zero category} =1{exactly one} one{one category} =2{exactly two} two{two category} other{many}}"
}''',
        }, useExplicitPluralValues: true);
        expect(logger.hadWarningOutput, isFalse);
        final String content = getGeneratedFileContent(locale: 'en');
        expect(content, contains("'none'"));
        expect(content, contains("'exactly one'"));
        expect(content, contains("'exactly two'"));
        expect(content, contains("zero: 'zero category',"));
        expect(content, contains("one: 'one category',"));
        expect(content, contains("two: 'two category',"));
      });

      test('arbitrary explicit plural values are accepted when enabled', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "itemCount": "{count,plural, =3{three} =10{ten} =007{seven} other{many}}"
}''',
        }, useExplicitPluralValues: true);
        final String content = getGeneratedFileContent(locale: 'en');
        expect(content, contains("count == 3\n        ? 'three'"));
        expect(content, contains("count == 10\n        ? 'ten'"));
        expect(content, contains("count == 7\n        ? 'seven'"));
      });

      test('explicit plural values support placeholders and nested messages', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "itemCount": "{count,plural, =1{one {name}} other{{name} has {count} items}}"
}''',
        }, useExplicitPluralValues: true);
        final String content = getGeneratedFileContent(locale: 'en');
        expect(content, contains("count == 1\n        ? 'one \$name'"));
        expect(content, contains(r"other: '$name has $count items',"));
      });

      test('explicit plural values do not substitute template placeholders in messages', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "itemCount": "{count,plural, =1{Costs @(count)} =2{@(pluralLogicArgs)} other{@(explicitPluralCases)}}"
}''',
        }, useExplicitPluralValues: true);
        final String content = getGeneratedFileContent(locale: 'en');
        expect(content, contains("'Costs @(count)'"));
        expect(content, contains("'@(pluralLogicArgs)'"));
        expect(content, contains("other: '@(explicitPluralCases)',"));
        expect(content, contains('count == 1'));
        expect(content, contains('count == 2'));
      });

      test('explicit plural values too large for an integer throw when enabled', () {
        expect(
          () => setupLocalizations(<String, String>{
            'en': '''
{
  "count": "{count,plural, =99999999999999999999{Huge} other{Hmm...}}"
}''',
          }, useExplicitPluralValues: true),
          throwsA(
            isA<L10nException>().having(
              (L10nException e) => e.message,
              'message',
              contains('Found syntax errors.'),
            ),
          ),
        );
        expect(logger.errorText, contains('The plural case "=99999999999999999999" is too large'));
      });

      test('repeated explicit plural values warn when enabled', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "helloWorlds": "{count,plural, =1{Hello} =01{hello} other{hi}}"
}''',
        }, useExplicitPluralValues: true);
        expect(logger.hadWarningOutput, isTrue);
        expect(
          logger.warningText,
          contains('''
[app_en.arb:helloWorlds] ICU Syntax Warning: The plural part specified below is overridden by a later plural part.
    {count,plural, =1{Hello} =01{hello} other{hi}}
                   ^'''),
        );
        final String content = getGeneratedFileContent(locale: 'en');
        expect(content, contains("count == 1\n        ? 'hello'"));
        expect(content, isNot(contains("'Hello'")));
      });

      test('repeated explicit plural values do not warn when warnings are suppressed', () {
        setupLocalizations(
          <String, String>{
            'en': '''
{
  "helloWorlds": "{count,plural, =1{Hello} =1{hello} other{hi}}"
}''',
          },
          useExplicitPluralValues: true,
          suppressWarnings: true,
        );
        expect(logger.hadWarningOutput, isFalse);
      });

      test('repeated plural categories warn when explicit values are enabled', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "helloWorlds": "{count,plural, one{Hello} one{hello} other{hi}}"
}''',
        }, useExplicitPluralValues: true);
        expect(logger.hadWarningOutput, isTrue);
        expect(
          logger.warningText,
          contains('''
[app_en.arb:helloWorlds] ICU Syntax Warning: The plural part specified below is overridden by a later plural part.
    {count,plural, one{Hello} one{hello} other{hi}}
                   ^'''),
        );
      });

      test('should automatically infer plural placeholders that are not explicitly defined', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "helloWorlds": "{count,plural, =0{Hello}=1{Hello World}=2{Hello two worlds}few{Hello {count} worlds}many{Hello all {count} worlds}other{Hello other {count} worlds}}",
  "@helloWorlds": {
    "description": "Improperly formatted since it has no placeholder attribute."
  }
}''',
        });
        expect(getGeneratedFileContent(locale: 'en'), contains('String helloWorlds(num count) {'));
      });

      test('should throw attempting to generate a plural message with incorrect format for placeholders', () {
        expect(
          () {
            setupLocalizations(<String, String>{
              'en': '''
{
  "helloWorlds": "{count,plural, =0{Hello}=1{Hello World}=2{Hello two worlds}few{Hello {count} worlds}many{Hello all {count} worlds}other{Hello other {count} worlds}}",
  "@helloWorlds": {
    "placeholders": "Incorrectly a string, should be a map."
  }
}''',
            });
          },
          throwsA(
            isA<L10nException>().having(
              (L10nException e) => e.message,
              'message',
              allOf(
                contains('message "helloWorlds"'),
                contains('is not properly formatted'),
                contains('Ensure that it is a map with string valued keys'),
              ),
            ),
          ),
        );
      });
    });

    group('select messages', () {
      test('should automatically infer select placeholders that are not explicitly defined', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "genderSelect": "{gender, select, female {She} male {He} other {they} }",
  "@genderSelect": {
    "description": "Improperly formatted since it has no placeholder attribute."
  }
}''',
        });
        expect(
          getGeneratedFileContent(locale: 'en'),
          contains('String genderSelect(String gender) {'),
        );
      });

      test('should throw attempting to generate a select message with incorrect format for placeholders', () {
        expect(
          () {
            setupLocalizations(<String, String>{
              'en': '''
{
  "genderSelect": "{gender, select, female {She} male {He} other {they} }",
  "@genderSelect": {
    "placeholders": "Incorrectly a string, should be a map."
  }
}''',
            });
          },
          throwsA(
            isA<L10nException>().having(
              (L10nException e) => e.message,
              'message',
              allOf(
                contains('message "genderSelect"'),
                contains('is not properly formatted'),
                contains('Ensure that it is a map with string valued keys'),
              ),
            ),
          ),
        );
      });

      test('should throw attempting to generate a select message with an incorrect message', () {
        try {
          setupLocalizations(<String, String>{
            'en': '''
{
  "genderSelect": "{gender, select,}",
  "@genderSelect": {
    "placeholders": {
      "gender": {}
    }
  }
}''',
          });
        } on L10nException {
          expect(
            logger.errorText,
            contains('''
[app_en.arb:genderSelect] ICU Syntax Error: Select expressions must have an "other" case.
    {gender, select,}
                    ^'''),
          );
        }
      });
    });

    group('argument messages', () {
      test('should generate proper calls to intl.DateFormat', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "datetime": "{today, date, ::yMd}"
}''',
        });
        expect(
          getGeneratedFileContent(locale: 'en'),
          contains('intl.DateFormat.yMd(localeName).format(today)'),
        );
      });

      test('should generate proper calls to intl.DateFormat when using time', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "datetime": "{current, time, ::jms}"
}''',
        });
        expect(
          getGeneratedFileContent(locale: 'en'),
          contains('intl.DateFormat.jms(localeName).format(current)'),
        );
      });

      test('should not complain when placeholders are explicitly typed to DateTime', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "datetime": "{today, date, ::yMd}",
  "@datetime": {
    "placeholders": {
      "today": { "type": "DateTime" }
    }
  }
}''',
        });
        expect(
          getGeneratedFileContent(locale: 'en'),
          contains('String datetime(DateTime today) {'),
        );
      });

      test('should automatically infer date time placeholders that are not explicitly defined', () {
        setupLocalizations(<String, String>{
          'en': '''
{
  "datetime": "{today, date, ::yMd}"
}''',
        });
        expect(
          getGeneratedFileContent(locale: 'en'),
          contains('String datetime(DateTime today) {'),
        );
      });

      test('should throw on invalid DateFormat', () {
        try {
          setupLocalizations(<String, String>{
            'en': '''
{
  "datetime": "{today, date, ::yMMMMMd}"
}''',
          });
          assert(false);
        } on L10nException {
          expect(
            logger.errorText,
            allOf(
              contains('message "datetime"'),
              contains('locale "en"'),
              contains(
                'date format "yMMMMMd" for placeholder today does not have a corresponding DateFormat constructor',
              ),
            ),
          );
        }
      });
    });

    // All error handling for messages should collect errors on a per-error
    // basis and log them out individually. Then, it will throw an L10nException.
    group('error handling tests', () {
      test('syntax/code-gen errors properly logs errors per message', () {
        // TODO(thkim1011): Fix error handling so that long indents don't get truncated.
        // See https://github.com/flutter/flutter/issues/120490.
        try {
          setupLocalizations(<String, String>{
            'en': '''
{
  "hello": "Hello { name",
  "plural": "This is an incorrectly formatted plural: { count, plural, zero{No frog} one{One frog} other{{count} frogs}",
  "explanationWithLexingError": "The 'string above is incorrect as it forgets to close the brace",
  "pluralWithInvalidCase": "{ count, plural, woohoo{huh?} other{lol} }"
}''',
          }, useEscaping: true);
        } on L10nException {
          expect(
            logger.errorText,
            contains('''
[app_en.arb:hello] ICU Syntax Error: Expected "}" but found no tokens.
    Hello { name
                 ^
[app_en.arb:plural] ICU Syntax Error: Expected "}" but found no tokens.
    This is an incorrectly formatted plural: { count, plural, zero{No frog} one{One frog} other{{count} frogs}
                                                                                          ^
[app_en.arb:explanationWithLexingError] ICU Lexing Error: Unmatched single quotes.
    The 'string above is incorrect as it forgets to close the brace
        ^
[app_en.arb:pluralWithInvalidCase] ICU Syntax Error: Plural expressions case must be one of "zero", "one", "two", "few", "many", or "other".
    { count, plural, woohoo{huh?} other{lol} }
                     ^'''),
          );
        }
      });

      test('errors thrown in multiple languages are all shown', () {
        try {
          setupLocalizations(<String, String>{
            'en': '{ "hello": "Hello { name" }',
            'es': '{ "hello": "Hola { name" }',
          });
        } on L10nException {
          expect(
            logger.errorText,
            contains('''
[app_en.arb:hello] ICU Syntax Error: Expected "}" but found no tokens.
    Hello { name
                 ^
[app_es.arb:hello] ICU Syntax Error: Expected "}" but found no tokens.
    Hola { name
                ^'''),
          );
        }
      });
    });

    test('intl package import should be kept in subclass files when plurals are included', () {
      const pluralMessageArb = '''
{
  "helloWorlds": "{count,plural, =0{Hello} =1{Hello World} =2{Hello two worlds} few{Hello {count} worlds} many{Hello all {count} worlds} other{Hello other {count} worlds}}",
  "@helloWorlds": {
    "description": "A plural message",
    "placeholders": {
      "count": {}
    }
  }
}
''';
      const pluralMessageEsArb = '''
{
  "helloWorlds": "{count,plural, =0{ES - Hello} =1{ES - Hello World} =2{ES - Hello two worlds} few{ES - Hello {count} worlds} many{ES - Hello all {count} worlds} other{ES - Hello other {count} worlds}}"
}
''';
      setupLocalizations(<String, String>{'en': pluralMessageArb, 'es': pluralMessageEsArb});
      expect(getGeneratedFileContent(locale: 'en'), contains(intlImportDartCode));
      expect(getGeneratedFileContent(locale: 'es'), contains(intlImportDartCode));
    });

    test('intl package import should be kept in subclass files when select is included', () {
      const selectMessageArb = '''
{
  "genderSelect": "{gender, select, female {She} male {He} other {they} }",
  "@genderSelect": {
    "description": "A select message",
    "placeholders": {
      "gender": {}
    }
  }
}
''';
      const selectMessageEsArb = '''
{
  "genderSelect": "{gender, select, female {ES - She} male {ES - He} other {ES - they} }"
}
''';
      setupLocalizations(<String, String>{'en': selectMessageArb, 'es': selectMessageEsArb});
      expect(getGeneratedFileContent(locale: 'en'), contains(intlImportDartCode));
      expect(getGeneratedFileContent(locale: 'es'), contains(intlImportDartCode));
    });

    test('check indentation on generated files', () {
      setupLocalizations(<String, String>{
        'en': singleMessageArbFileString,
        'es': singleEsMessageArbFileString,
      });
      // Tests a few of the lines in the generated code.
      // Localizations lookup code
      final String localizationsFile = getGeneratedFileContent();
      expect(localizationsFile.contains('  switch (locale.languageCode) {'), true);
      expect(localizationsFile.contains("    case 'en': return AppLocalizationsEn();"), true);
      expect(localizationsFile.contains("    case 'es': return AppLocalizationsEs();"), true);
      expect(localizationsFile.contains('  }'), true);

      // Supported locales list
      expect(
        localizationsFile.contains('  static const List<Locale> supportedLocales = <Locale>['),
        true,
      );
      expect(localizationsFile.contains("    Locale('en'),"), true);
      expect(localizationsFile.contains("    Locale('es')"), true);
      expect(localizationsFile.contains('  ];'), true);
    });

    test(
      'foundation package import should be omitted from file template when deferred loading = true',
      () {
        setupLocalizations(<String, String>{
          'en': singleMessageArbFileString,
          'es': singleEsMessageArbFileString,
        }, useDeferredLoading: true);
        expect(getGeneratedFileContent(), isNot(contains(foundationImportDartCode)));
      },
    );

    test(
      'foundation package import should be kept in file template when deferred loading = false',
      () {
        setupLocalizations(<String, String>{
          'en': singleMessageArbFileString,
          'es': singleEsMessageArbFileString,
        });
        expect(getGeneratedFileContent(), contains(foundationImportDartCode));
      },
    );

    test('check for string interpolation rules', () {
      const enArbCheckList = '''
{
  "one": "The number of {one} elapsed is: 44",
  "@one": {
    "description": "test one",
    "placeholders": {
      "one": {
        "type": "String"
      }
    }
  },
  "two": "哈{two}哈",
  "@two": {
    "description": "test two",
    "placeholders": {
      "two": {
        "type": "String"
      }
    }
  },
  "three": "m{three}m",
  "@three": {
    "description": "test three",
    "placeholders": {
      "three": {
        "type": "String"
      }
    }
  },
  "four": "I have to work _{four}_ sometimes.",
  "@four": {
    "description": "test four",
    "placeholders": {
      "four": {
        "type": "String"
      }
    }
  },
  "five": "{five} elapsed.",
  "@five": {
    "description": "test five",
    "placeholders": {
      "five": {
        "type": "String"
      }
    }
  },
  "six": "{six}m",
  "@six": {
    "description": "test six",
    "placeholders": {
      "six": {
        "type": "String"
      }
    }
  },
  "seven": "hours elapsed: {seven}",
  "@seven": {
    "description": "test seven",
    "placeholders": {
      "seven": {
        "type": "String"
      }
    }
  },
  "eight": " {eight}",
  "@eight": {
    "description": "test eight",
    "placeholders": {
      "eight": {
        "type": "String"
      }
    }
  },
  "nine": "m{nine}",
  "@nine": {
    "description": "test nine",
    "placeholders": {
      "nine": {
        "type": "String"
      }
    }
  }
}
''';

      // It's fine that the arb is identical -- Just checking
      // generated code for use of '${variable}' vs '$variable'
      const esArbCheckList = '''
{
  "one": "The number of {one} elapsed is: 44",
  "two": "哈{two}哈",
  "three": "m{three}m",
  "four": "I have to work _{four}_ sometimes.",
  "five": "{five} elapsed.",
  "six": "{six}m",
  "seven": "hours elapsed: {seven}",
  "eight": " {eight}",
  "nine": "m{nine}"
}
''';
      setupLocalizations(<String, String>{'en': enArbCheckList, 'es': esArbCheckList});
      final String localizationsFile = getGeneratedFileContent(locale: 'es');
      expect(localizationsFile, contains(r'$one'));
      expect(localizationsFile, contains(r'$two'));
      expect(localizationsFile, contains(r'${three}'));
      expect(localizationsFile, contains(r'${four}'));
      expect(localizationsFile, contains(r'$five'));
      expect(localizationsFile, contains(r'${six}m'));
      expect(localizationsFile, contains(r'$seven'));
      expect(localizationsFile, contains(r'$eight'));
      expect(localizationsFile, contains(r'$nine'));
    });

    test('check for string interpolation rules - plurals', () {
      const enArbCheckList = '''
{
  "first": "{count,plural, =0{test {count} test} =1{哈{count}哈} =2{m{count}m} few{_{count}_} many{{count} test} other{{count}m}}",
  "@first": {
    "description": "First set of plural messages to test.",
    "placeholders": {
      "count": {}
    }
  },
  "second": "{count,plural, =0{test {count}} other{ {count}}}",
  "@second": {
    "description": "Second set of plural messages to test.",
    "placeholders": {
      "count": {}
    }
  },
  "third": "{total,plural, =0{test {total}} other{ {total}}}",
  "@third": {
    "description": "Third set of plural messages to test, for number.",
    "placeholders": {
      "total": {
        "type": "int",
        "format": "compactLong"
      }
    }
  }
}
''';

      // It's fine that the arb is identical -- Just checking
      // generated code for use of '${variable}' vs '$variable'
      const esArbCheckList = '''
{
  "first": "{count,plural, =0{test {count} test} =1{哈{count}哈} =2{m{count}m} few{_{count}_} many{{count} test} other{{count}m}}",
  "second": "{count,plural, =0{test {count}} other{ {count}}}"
}
''';
      setupLocalizations(<String, String>{'en': enArbCheckList, 'es': esArbCheckList});
      final String localizationsFile = getGeneratedFileContent(locale: 'es');
      expect(localizationsFile, contains(r'test $count test'));
      expect(localizationsFile, contains(r'哈$count哈'));
      expect(localizationsFile, contains(r'm${count}m'));
      expect(localizationsFile, contains(r'_${count}_'));
      expect(localizationsFile, contains(r'$count test'));
      expect(localizationsFile, contains(r'${count}m'));
      expect(localizationsFile, contains(r'test $count'));
      expect(localizationsFile, contains(r' $count'));
      expect(localizationsFile, contains(r'String totalString = totalNumberFormat'));
      expect(localizationsFile, contains(r'totalString'));
      expect(localizationsFile, contains(r'totalString'));
    });

    test('should throw with descriptive error message when failing to parse the '
        'arb file', () {
      const arbFileWithTrailingComma = '''
{
  "title": "Stocks",
  "@title": {
    "description": "Title for the Stocks application"
  },
}''';
      expect(
        () {
          setupLocalizations(<String, String>{'en': arbFileWithTrailingComma});
        },
        throwsA(
          isA<L10nException>().having(
            (L10nException e) => e.message,
            'message',
            allOf(
              contains('app_en.arb'),
              contains('FormatException'),
              contains('Unexpected character'),
            ),
          ),
        ),
      );
    });

    test('should throw when resource is missing resource attribute (isResourceAttributeRequired = true)', () {
      const arbFileWithMissingResourceAttribute = '''
{
  "title": "Stocks"
}''';
      expect(
        () {
          setupLocalizations(<String, String>{
            'en': arbFileWithMissingResourceAttribute,
          }, areResourceAttributeRequired: true);
        },
        throwsA(
          isA<L10nException>().having(
            (L10nException e) => e.message,
            'message',
            contains('Resource attribute "@title" was not found'),
          ),
        ),
      );
    });

    group('checks for method/getter formatting', () {
      test('cannot contain non-alphanumeric symbols', () {
        const nonAlphaNumericArbFile = '''
{
  "title!!": "Stocks",
  "@title!!": {
    "description": "Title for the Stocks application"
  }
}''';
        expect(
          () => setupLocalizations(<String, String>{'en': nonAlphaNumericArbFile}),
          throwsA(
            isA<L10nException>().having(
              (L10nException e) => e.message,
              'message',
              contains('Invalid ARB resource name'),
            ),
          ),
        );
      });

      test('must start with lowercase character', () {
        const nonAlphaNumericArbFile = '''
{
  "Title": "Stocks",
  "@Title": {
    "description": "Title for the Stocks application"
  }
}''';
        expect(
          () => setupLocalizations(<String, String>{'en': nonAlphaNumericArbFile}),
          throwsA(
            isA<L10nException>().having(
              (L10nException e) => e.message,
              'message',
              contains('Invalid ARB resource name'),
            ),
          ),
        );
      });

      test('cannot start with a number', () {
        const nonAlphaNumericArbFile = '''
{
  "123title": "Stocks",
  "@123title": {
    "description": "Title for the Stocks application"
  }
}''';
        expect(
          () => setupLocalizations(<String, String>{'en': nonAlphaNumericArbFile}),
          throwsA(
            isA<L10nException>().having(
              (L10nException e) => e.message,
              'message',
              contains('Invalid ARB resource name'),
            ),
          ),
        );
      });

      test('can start with and contain a dollar sign', () {
        const dollarArbFile = r'''
{
  "$title$": "Stocks",
  "@$title$": {
    "description": "Title for the application"
  }
}''';
        setupLocalizations(<String, String>{'en': dollarArbFile});
      });
    });

    test('throws when the language code is not supported', () {
      const arbFileWithInvalidCode = '''
{
  "@@locale": "invalid",
  "title": "invalid"
}''';

      final Directory l10nDirectory =
          fs.currentDirectory.childDirectory('lib').childDirectory('l10n')
            ..createSync(recursive: true);
      l10nDirectory.childFile('app_invalid.arb').writeAsStringSync(arbFileWithInvalidCode);

      expect(
        () {
          LocalizationsGenerator(
              fileSystem: fs,
              inputPathString: defaultL10nPath,
              outputPathString: defaultL10nPath,
              templateArbFileName: 'app_invalid.arb',
              outputFileString: defaultOutputFileString,
              classNameString: defaultClassNameString,
              logger: logger,
              projectPathString: fs.currentDirectory.path,
            )
            ..loadResources()
            ..writeOutputFiles();
        },
        throwsA(
          isA<L10nException>().having(
            (L10nException e) => e.message,
            'message',
            contains('"invalid" is not a supported language code.'),
          ),
        ),
      );
    });

    test('supports language codes added to the IANA subtag registry since 2020', () {
      const arbFileEn = '''
{
  "@@locale": "en",
  "title": "Hello"
}''';
      const arbFileTok = '''
{
  "@@locale": "tok",
  "title": "toki"
}''';

      setupLocalizations(<String, String>{'en': arbFileEn, 'tok': arbFileTok});
      final String generated = getGeneratedFileContent(locale: 'tok');
      expect(generated, contains('/// The translations for Toki Pona (`tok`).'));
      expect(generated, contains("String get title => 'toki';"));
    });

    test('handle number with multiple locale', () {
      setupLocalizations(<String, String>{
        'en': '''
{
"@@locale": "en",
"money": "Sum {number}",
"@money": {
  "placeholders": {
    "number": {
      "type": "int",
      "format": "currency"
    }
  }
}
}''',
        'ja': '''
{
"@@locale": "ja",
"money": "合計 {number}",
"@money": {
  "placeholders": {
    "number": {
      "type": "int",
      "format": "decimalPatternDigits",
      "optionalParameters": {
        "decimalDigits": 3
      }
    }
  }
}
}''',
      });

      expect(getGeneratedFileContent(locale: 'en'), contains('String money(int number)'));
      expect(getGeneratedFileContent(locale: 'ja'), contains('String money(int number)'));
      expect(getGeneratedFileContent(locale: 'en'), contains('intl.NumberFormat.currency('));
      expect(
        getGeneratedFileContent(locale: 'ja'),
        contains('intl.NumberFormat.decimalPatternDigits('),
      );
      expect(getGeneratedFileContent(locale: 'ja'), contains('decimalDigits: 3'));
    });

    test('handle number with multiple locale specifying a format only in template', () {
      setupLocalizations(<String, String>{
        'en': '''
{
"@@locale": "en",
"money": "Sum {number}",
"@money": {
  "placeholders": {
    "number": {
      "type": "int",
      "format": "decimalPatternDigits",
      "optionalParameters": {
        "decimalDigits": 3
      }
    }
  }
}
}''',
        'ja': '''
{
"@@locale": "ja",
"money": "合計 {number}",
"@money": {
  "placeholders": {
    "number": {
      "type": "int"
    }
  }
}
}''',
      });

      expect(getGeneratedFileContent(locale: 'en'), contains('String money(int number)'));
      expect(getGeneratedFileContent(locale: 'ja'), contains('String money(int number)'));
      expect(
        getGeneratedFileContent(locale: 'en'),
        contains('intl.NumberFormat.decimalPatternDigits('),
      );
      expect(getGeneratedFileContent(locale: 'en'), contains('decimalDigits: 3'));
      expect(getGeneratedFileContent(locale: 'en'), contains(r"return 'Sum $numberString'"));
      expect(getGeneratedFileContent(locale: 'ja'), isNot(contains('intl.NumberFormat')));
      expect(getGeneratedFileContent(locale: 'ja'), contains(r"return '合計 $number'"));
    });

    test('handle number with multiple locale specifying a format only in non-template', () {
      setupLocalizations(<String, String>{
        'en': '''
{
"@@locale": "en",
"money": "Sum {number}",
"@money": {
  "placeholders": {
    "number": {
      "type": "int"
    }
  }
}
}''',
        'ja': '''
{
"@@locale": "ja",
"money": "合計 {number}",
"@money": {
  "placeholders": {
    "number": {
      "type": "int",
      "format": "decimalPatternDigits",
      "optionalParameters": {
        "decimalDigits": 3
      }
    }
  }
}
}''',
      });

      expect(getGeneratedFileContent(locale: 'en'), contains('String money(int number)'));
      expect(getGeneratedFileContent(locale: 'ja'), contains('String money(int number)'));
      expect(getGeneratedFileContent(locale: 'en'), isNot(contains('intl.NumberFormat')));
      expect(getGeneratedFileContent(locale: 'en'), contains(r"return 'Sum $number'"));
      expect(
        getGeneratedFileContent(locale: 'ja'),
        contains('intl.NumberFormat.decimalPatternDigits('),
      );
      expect(getGeneratedFileContent(locale: 'ja'), contains('decimalDigits: 3'));
      expect(getGeneratedFileContent(locale: 'ja'), contains(r"return '合計 $numberString'"));
    });
  });

  test('can use type: int without specifying a format', () {
    const arbFile = '''
{
  "orderNumber": "This is order #{number}.",
  "@orderNumber": {
    "description": "The title for an order with a given number.",
    "placeholders": {
      "number": {
        "type": "int"
      }
    }
  }
}''';
    setupLocalizations(<String, String>{'en': arbFile});
    expect(
      getGeneratedFileContent(locale: 'en'),
      containsIgnoringWhitespace(r'''
String orderNumber(int number) {
  return 'This is order #$number.';
}
'''),
    );
    expect(getGeneratedFileContent(locale: 'en'), contains(intlImportDartCode));
  });

  test('app localizations lookup is a public method', () {
    setupLocalizations(<String, String>{'en': singleMessageArbFileString});
    expect(
      getGeneratedFileContent(),
      containsIgnoringWhitespace(r'''
AppLocalizations lookupAppLocalizations(Locale locale) {
'''),
    );
  });

  test('escaping with single quotes', () {
    const arbFile = '''
{
  "singleQuote": "Flutter''s amazing!",
  "@singleQuote": {
    "description": "A message with a single quote."
  }
}''';
    setupLocalizations(<String, String>{'en': arbFile}, useEscaping: true);
    expect(getGeneratedFileContent(locale: 'en'), contains(r"Flutter\'s amazing"));
  });

  test('suppress warnings flag actually suppresses warnings', () {
    const pluralMessageWithOverriddenParts = '''
{
  "helloWorlds": "{count,plural, =0{Hello}zero{hello} other{hi}}",
  "@helloWorlds": {
    "description": "Properly formatted but has redundant zero cases.",
    "placeholders": {
      "count": {}
    }
  }
}''';
    setupLocalizations(<String, String>{
      'en': pluralMessageWithOverriddenParts,
    }, suppressWarnings: true);
    expect(logger.hadWarningOutput, isFalse);
  });

  test('can use decimalPatternDigits with decimalDigits optional parameter', () {
    const arbFile = '''
{
  "treeHeight": "Tree height is {height}m.",
  "@treeHeight": {
    "placeholders": {
      "height": {
        "type": "double",
        "format": "decimalPatternDigits",
        "optionalParameters": {
          "decimalDigits": 3
        }
      }
    }
  }
}''';
    setupLocalizations(<String, String>{'en': arbFile});
    final String localizationsFile = getGeneratedFileContent(locale: 'en');
    expect(
      localizationsFile,
      containsIgnoringWhitespace(r'''
String treeHeight(double height) {
'''),
    );
    expect(
      localizationsFile,
      containsIgnoringWhitespace(r'''
NumberFormat.decimalPatternDigits(
  locale: localeName,
  decimalDigits: 3
);
'''),
    );
  });

  // Regression test for https://github.com/flutter/flutter/issues/125461.
  test('dollar signs are escaped properly when there is a select clause', () {
    const dollarSignWithSelect = r'''
{
  "dollarSignWithSelect": "$nice_bug\nHello Bug! Manifestation #1 {selectPlaceholder, select, case{message} other{messageOther}}"
}''';
    setupLocalizations(<String, String>{'en': dollarSignWithSelect});
    expect(
      getGeneratedFileContent(locale: 'en'),
      contains(r'\$nice_bug\nHello Bug! Manifestation #1 $_temp0'),
    );
  });

  test('can generate method with named parameter', () {
    const arbFile = '''
{
  "helloName": "Hello {name}!",
  "@helloName": {
    "description": "A more personal greeting",
    "placeholders": {
      "name": {
        "type": "String",
        "description": "The name of the person to greet"
      }
    }
  },
  "helloNameAndAge": "Hello {name}! You are {age} years old.",
  "@helloNameAndAge": {
    "description": "A more personal greeting",
    "placeholders": {
      "name": {
        "type": "String",
        "description": "The name of the person to greet"
      },
      "age": {
        "type": "int",
        "description": "The age of the person to greet"
      }
    }
  }
}
    ''';
    setupLocalizations(<String, String>{'en': arbFile}, useNamedParameters: true);
    final String localizationsFile = getGeneratedFileContent(locale: 'en');
    expect(
      localizationsFile,
      containsIgnoringWhitespace(r'''
String helloName({required String name}) {
  '''),
    );
    expect(
      localizationsFile,
      containsIgnoringWhitespace(r'''
String helloNameAndAge({required String name, required int age}) {
  '''),
    );
  });

  // Regression test for https://github.com/flutter/flutter/issues/165794.
  test('handles missing placeholders gracefully', () async {
    const en = r'''
    {
      "test": "No placeholder in here"
    }''';

    const da = r'''
    {
      "test": "Placeholder in here {value}",
      "@test": {
        "placeholders": {
          "value": {
            "type": "String"
          }
        }
      }
    }''';

    setupLocalizations(<String, String>{'en': en, 'da': da});

    final String localizationsFile = getGeneratedFileContent(locale: 'en');
    expect(
      localizationsFile,
      containsIgnoringWhitespace(r'''String get test => 'No placeholder in here'''),
    );
  });

  // Regression test for https://github.com/flutter/flutter/issues/192130.
  test('throws an exception when placeholder type is invalid', () {
    const maliciousArb = r'''
{
  "greeting": "Hello {user}",
  "@greeting": {
    "placeholders": {
      "user": {
        "type": "Object user) { print('bad'); return 'x'; } String injected("
      }
    }
  }
}''';
    expect(
      () => setupLocalizations(<String, String>{'en': maliciousArb}),
      throwsA(
        isA<L10nException>().having(
          (L10nException e) => e.message,
          'message',
          contains('Invalid placeholder type'),
        ),
      ),
    );

    const genericInjectionArb = r'''
{
  "greeting": "Hello {user}",
  "@greeting": {
    "placeholders": {
      "user": {
        "type": "dynamic> foo) { print('bad'); } void bar<dynamic>"
      }
    }
  }
}''';
    expect(
      () => setupLocalizations(<String, String>{'en': genericInjectionArb}),
      throwsA(
        isA<L10nException>().having(
          (L10nException e) => e.message,
          'message',
          contains('Invalid placeholder type'),
        ),
      ),
    );
  });

  // Regression tests for https://github.com/flutter/flutter/issues/191072.
  group('standalone UI packages', () {
    test('defaults to flutter_localizations and GlobalMaterialLocalizations.delegates', () {
      setupLocalizations(<String, String>{'en': singleMessageArbFileString});

      final String localizationsFile = getGeneratedFileContent();
      expect(
        localizationsFile,
        contains("import 'package:flutter_localizations/flutter_localizations.dart';"),
      );
      expect(
        localizationsFile,
        containsIgnoringWhitespace('''
    delegate,
    ...GlobalMaterialLocalizations.delegates,
  ];
'''),
      );
    });

    test('uses package:material_ui/material_ui.dart when material_ui is in dependencies', () {
      fs.file('pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
name: test_app
dependencies:
  flutter:
    sdk: flutter
  material_ui: ^1.0.0
flutter:
  generate: true
''');
      setupLocalizations(<String, String>{'en': singleMessageArbFileString});

      final String localizationsFile = getGeneratedFileContent();
      expect(
        localizationsFile,
        contains("import 'package:material_ui/material_ui.dart' show GlobalMaterialLocalizations;"),
      );
      expect(
        localizationsFile,
        isNot(contains("import 'package:flutter_localizations/flutter_localizations.dart';")),
      );
      expect(
        localizationsFile,
        containsIgnoringWhitespace('''
    delegate,
    ...GlobalMaterialLocalizations.delegates,
  ];
'''),
      );
    });

    test('uses package:cupertino_ui/cupertino_ui.dart and GlobalCupertinoLocalizations.delegates when only cupertino_ui is in dependencies', () {
      fs.file('pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
name: test_app
dependencies:
  flutter:
    sdk: flutter
  cupertino_ui: ^1.0.0
flutter:
  generate: true
''');
      setupLocalizations(<String, String>{'en': singleMessageArbFileString});

      final String localizationsFile = getGeneratedFileContent();
      expect(
        localizationsFile,
        contains(
          "import 'package:cupertino_ui/cupertino_ui.dart' show GlobalCupertinoLocalizations;",
        ),
      );
      expect(
        localizationsFile,
        isNot(contains("import 'package:flutter_localizations/flutter_localizations.dart';")),
      );
      expect(
        localizationsFile,
        containsIgnoringWhitespace('''
    delegate,
    ...GlobalCupertinoLocalizations.delegates,
  ];
'''),
      );
    });

    test('uses package:material_ui/material_ui.dart when both material_ui and cupertino_ui are in dependencies', () {
      fs.file('pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
name: test_app
dependencies:
  flutter:
    sdk: flutter
  material_ui: ^1.0.0
  cupertino_ui: ^1.0.0
flutter:
  generate: true
''');
      setupLocalizations(<String, String>{'en': singleMessageArbFileString});

      final String localizationsFile = getGeneratedFileContent();
      expect(
        localizationsFile,
        contains("import 'package:material_ui/material_ui.dart' show GlobalMaterialLocalizations;"),
      );
      expect(localizationsFile, isNot(contains('package:cupertino_ui/cupertino_ui.dart')));
      expect(
        localizationsFile,
        isNot(contains('package:flutter_localizations/flutter_localizations.dart')),
      );
      expect(
        localizationsFile,
        containsIgnoringWhitespace('''
    delegate,
    ...GlobalMaterialLocalizations.delegates,
  ];
'''),
      );
    });
  });

  // Regression tests for https://github.com/flutter/flutter/issues/195904.
  group('invalid identifier validation', () {
    const cases = <({String description, String arb, String expectedMessage})>[
      (
        description: 'numeric template placeholder name',
        arb: '{"handsPlayed": "Hands played: {count}", "@handsPlayed": {"placeholders": {"count": {"type": "int"}, "1": {"type": "String"}}}}',
        expectedMessage: 'Invalid placeholder name "1" in message "handsPlayed".',
      ),
      (
        description: 'empty template placeholder name',
        arb: '{"greeting": "Hello", "@greeting": {"placeholders": {"": {"type": "String"}}}}',
        expectedMessage: 'Invalid placeholder name "" in message "greeting".',
      ),
      (
        description: 'wildcard template placeholder name',
        arb: '{"greeting": "Hello", "@greeting": {"placeholders": {"_": {"type": "String"}}}}',
        expectedMessage: 'Invalid placeholder name "_" in message "greeting".',
      ),
      (
        description: 'punctuation in template placeholder name',
        arb: '{"greeting": "Hello", "@greeting": {"placeholders": {"user-name": {"type": "String"}}}}',
        expectedMessage: 'Invalid placeholder name "user-name" in message "greeting".',
      ),
      (
        description: 'reserved-word template placeholder name',
        arb:
            '{"greeting": "Hello", "@greeting": {"placeholders": {"default": {"type": "String"}}}}',
        expectedMessage: 'Invalid placeholder name "default" in message "greeting".',
      ),
      (
        description: 'inferred undeclared invalid placeholder name',
        arb: '{"greeting": "Hello {a|b}"}',
        expectedMessage: 'Invalid placeholder name "a|b" in message "greeting".',
      ),
      (
        description: 'reserved-word ARB resource ID',
        arb: '{"continue": "Continue"}',
        expectedMessage: 'Invalid ARB resource name "continue"',
      ),
    ];

    for (final (:String description, :String arb, :String expectedMessage) in cases) {
      test('throws L10nException on $description', () {
        expect(
          () => setupLocalizations(<String, String>{'en': arb}),
          throwsA(
            isA<L10nException>().having(
              (L10nException e) => e.message,
              'message',
              contains(expectedMessage),
            ),
          ),
        );
        expect(
          fs.file(fs.path.join(defaultL10nPath, defaultOutputFileString)).existsSync(),
          isFalse,
        );
      });
    }

    test('ignores unused invalid placeholder keys in non-template ARB metadata', () {
      setupLocalizations(<String, String>{
        'en': '{"greeting": "Hello {user}", "@greeting": {"placeholders": {"user": {"type": "String"}}}}',
        'es': '{"greeting": "Hola {user}", "@greeting": {"placeholders": {"user": {"type": "String"}, "1": {"type": "String"}}}}',
      });
      expect(getGeneratedFileContent(locale: 'es'), contains('String greeting(String user)'));
    });
  });

  group('useIntl4x', () {
    test('generates package:intl4x imports and locale initialization', () {
      setupLocalizations(<String, String>{
        'en': '{"helloWorld": "Hello World"}',
        'en_US': '{"helloWorld": "Hello US"}',
      }, useIntl4x: true);

      final String baseContent = getGeneratedFileContent();
      expect(baseContent, contains("import 'package:intl4x/locale.dart' as intl_locale;"));
      expect(baseContent, isNot(contains("import 'package:intl/intl.dart'")));
      expect(baseContent, contains('final intl_locale.Locale intlLocale;'));
      expect(baseContent, contains("intl_locale.Locale.parse(locale.replaceAll('_', '-'))"));
      expect(baseContent, contains("localeName = intlLocale.toLanguageTag().replaceAll('-', '_')"));

      final String enContent = getGeneratedFileContent(locale: 'en');
      expect(enContent, contains("import 'package:intl4x/datetime_format.dart' as intl_datetime;"));
      expect(enContent, contains("import 'package:intl4x/number_format.dart' as intl_number;"));
      expect(enContent, contains("import 'package:intl4x/plural_rules.dart' as intl_plural;"));
      expect(enContent, isNot(contains("import 'package:intl/intl.dart'")));
    });

    test('caches PluralRules per class and keeps package:intl plural semantics by default', () {
      const arb = '''
{
  "itemCount": "{count, plural, =0{no items} =1{one item} other{{count} items}}",
  "@itemCount": {
    "placeholders": {
      "count": {}
    }
  },
  "dayCount": "{count, plural, zero{no days} other{{count} days}}",
  "@dayCount": {
    "placeholders": {
      "count": {}
    }
  }
}''';
      setupLocalizations(<String, String>{
        'en': arb,
        'en_US': '{"itemCount": "{count, plural, =1{one item} other{{count} items}}"}',
      }, useIntl4x: true);

      final String content = getGeneratedFileContent(locale: 'en');
      expect(
        content,
        contains(
          'late final intl_plural.PluralRules _cardinalRules = '
          'intl_plural.PluralRules(locale: intlLocale);',
        ),
      );
      expect('_cardinalRules ='.allMatches(content), hasLength(1));
      expect(content, isNot(contains('intl_plural.PluralRules(locale: intlLocale).select(')));
      expect(content, isNot(contains('intl.Intl.pluralLogic')));

      // As with Intl.pluralLogic, =0 and =1 map to the zero and one categories,
      // and those categories also match the exact numbers 0, 1 and 2 first.
      expect(
        content,
        contains(
          'String _temp0 = count == 0\n'
          "        ? 'no items'\n"
          '        : count == 1\n'
          "        ? 'one item'\n"
          '        : _cardinalRules.select(',
        ),
      );
      expect(content, contains("zero: 'no items',"));
      expect(content, contains("one: 'one item',"));
      expect(content, contains(r"other: '$count items',"));

      // The zero keyword also matches 0 in English, where CLDR has no zero category.
      expect(
        content,
        contains(
          'String _temp0 = count == 0\n'
          "        ? 'no days'\n"
          '        : _cardinalRules.select(',
        ),
      );
    });

    test('emits exact checks for =N cases with use-explicit-plural-values', () {
      const arb = '''
{
  "itemCount": "{count, plural, =1{exactly one} =5{exactly five} one{{count} item} other{{count} items}}",
  "@itemCount": {
    "placeholders": {
      "count": {}
    }
  }
}''';
      setupLocalizations(
        <String, String>{'en': arb},
        useIntl4x: true,
        useExplicitPluralValues: true,
      );

      final String content = getGeneratedFileContent(locale: 'en');
      expect(
        content,
        contains(
          'String _temp0 = count == 1\n'
          "        ? 'exactly one'\n"
          '        : count == 5\n'
          "        ? 'exactly five'\n"
          '        : _cardinalRules.select(',
        ),
      );
      expect(content, contains(r"one: '$count item',"));
      expect(content, contains(r"other: '$count items',"));
      expect('count == 1'.allMatches(content), hasLength(1));
    });

    test('leaves category cases to CLDR with use-explicit-plural-values', () {
      const arb = '''
{
  "itemCount": "{count, plural, zero{No items} one{1 item} other{{count} items}}",
  "@itemCount": {
    "placeholders": {
      "count": {}
    }
  },
  "fileCount": "{count, plural, one{{count} file} few{{count} files (few)} other{{count} files}}",
  "@fileCount": {
    "placeholders": {
      "count": {}
    }
  }
}''';
      setupLocalizations(
        <String, String>{'en': arb},
        useIntl4x: true,
        useExplicitPluralValues: true,
      );

      final String content = getGeneratedFileContent(locale: 'en');
      expect(content, isNot(contains('count == ')));
      expect(content, isNot(contains('two:')));
      expect(content, contains("zero: 'No items',"));
      expect(content, contains(r"few: '$count files (few)',"));
      expect('_cardinalRules.select('.allMatches(content), hasLength(2));
    });

    test('falls back from a missing two case to the few case like Intl.pluralLogic', () {
      const arb = '''
{
  "fileCount": "{count, plural, one{{count} file} few{{count} files (few)} other{{count} files}}",
  "@fileCount": {
    "placeholders": {
      "count": {}
    }
  }
}''';
      setupLocalizations(<String, String>{'en': arb}, useIntl4x: true);

      final String content = getGeneratedFileContent(locale: 'en');
      expect(content, contains(r"two: '$count files (few)',"));
      expect(content, contains(r"few: '$count files (few)',"));
      expect(content, isNot(contains('count == 2')));
    });

    test('does not add PluralRules cache to package:intl output', () {
      setupLocalizations(<String, String>{
        'en': '{"itemCount": "{count, plural, =1{one item} other{{count} items}}"}',
      });
      final String content = getGeneratedFileContent(locale: 'en');
      expect(content, isNot(contains('_cardinalRules')));
      expect(content, contains('intl.Intl.pluralLogic('));
    });

    test('generates Dart switch expression for select messages', () {
      const arb = '''
{
  "pronoun": "{gender, select, male{he} female{she} other{they}}",
  "@pronoun": {
    "placeholders": {
      "gender": {
        "type": "String"
      }
    }
  }
}''';
      setupLocalizations(<String, String>{'en': arb}, useIntl4x: true);

      final String content = getGeneratedFileContent(locale: 'en');
      expect(content, contains('String _temp0 = switch (gender) {'));
      expect(content, contains("'male' => 'he',"));
      expect(content, contains("'female' => 'she',"));
      expect(content, contains("_ => 'they',"));
      expect(content, isNot(contains('intl.Intl.selectLogic')));
    });

    test('generates DateTimeFormat for supported date, time, and combined skeletons', () {
      const arb = '''
{
  "shortDate": "Date: {d}",
  "@shortDate": {
    "placeholders": {
      "d": { "type": "DateTime", "format": "yMd" }
    }
  },
  "monthOnly": "Month: {m}",
  "@monthOnly": {
    "placeholders": {
      "m": { "type": "DateTime", "format": "MMMM" }
    }
  },
  "abbrWeekday": "Day: {w}",
  "@abbrWeekday": {
    "placeholders": {
      "w": { "type": "DateTime", "format": "E" }
    }
  },
  "time24": "Time: {t}",
  "@time24": {
    "placeholders": {
      "t": { "type": "DateTime", "format": "Hm" }
    }
  },
  "dateAndTime": "At: {dt}",
  "@dateAndTime": {
    "placeholders": {
      "dt": { "type": "DateTime", "format": "yMMMd+jm" }
    }
  },
  "inlineDate": "Inline: {dt, date, ::yMd}",
  "@inlineDate": {
    "placeholders": {
      "dt": { "type": "DateTime" }
    }
  }
}''';
      setupLocalizations(<String, String>{'en': arb}, useIntl4x: true);

      final String content = getGeneratedFileContent(locale: 'en');
      expect(
        content,
        contains(
          'final intl_datetime.DateTimeFormatter dDateFormat = '
          'intl_datetime.DateTimeFormat.yearMonthDay(locale: intlLocale, length: intl_datetime.DateTimeLength.short);',
        ),
      );
      expect(
        content,
        contains(
          'final intl_datetime.DateTimeFormatterStandalone mDateFormat = '
          'intl_datetime.DateTimeFormat.month(locale: intlLocale, length: intl_datetime.DateTimeLength.long);',
        ),
      );
      expect(
        content,
        contains(
          'final intl_datetime.DateTimeFormatter wDateFormat = '
          'intl_datetime.DateTimeFormat.weekday(locale: intlLocale, length: intl_datetime.DateTimeLength.medium);',
        ),
      );
      expect(
        content,
        contains(
          'intl_datetime.DateTimeFormat.time('
          'locale: intlLocale.withClockStyle(intl_datetime.ClockStyle.zeroToTwentyThree), '
          'timePrecision: intl_datetime.TimePrecision.minute)',
        ),
      );
      expect(
        content,
        contains(
          'intl_datetime.DateTimeFormat.yearMonthDayTime('
          'locale: intlLocale, length: intl_datetime.DateTimeLength.medium, '
          'timePrecision: intl_datetime.TimePrecision.minute)',
        ),
      );
      expect(
        content,
        contains(
          'String _temp0 = '
          'intl_datetime.DateTimeFormat.yearMonthDay(locale: intlLocale, '
          'length: intl_datetime.DateTimeLength.short).format(dt);',
        ),
      );
    });

    test('generates NumberFormat for supported formats and optional parameters', () {
      const arb = '''
{
  "decimal": "{n}",
  "@decimal": {
    "placeholders": {
      "n": { "type": "int", "format": "decimalPattern" }
    }
  },
  "decimalDigits": "{n}",
  "@decimalDigits": {
    "placeholders": {
      "n": {
        "type": "double",
        "format": "decimalPatternDigits",
        "optionalParameters": { "decimalDigits": 2 }
      }
    }
  },
  "percent": "{n}",
  "@percent": {
    "placeholders": {
      "n": { "type": "double", "format": "percentPattern" }
    }
  },
  "compact": "{n}",
  "@compact": {
    "placeholders": {
      "n": {
        "type": "int",
        "format": "compact",
        "optionalParameters": { "explicitSign": true }
      }
    }
  },
  "compactLong": "{n}",
  "@compactLong": {
    "placeholders": {
      "n": { "type": "int", "format": "compactLong" }
    }
  },
  "price": "{n}",
  "@price": {
    "placeholders": {
      "n": {
        "type": "double",
        "format": "currency",
        "optionalParameters": { "name": "EUR", "decimalDigits": 2 }
      }
    }
  },
  "compactPrice": "{n}",
  "@compactPrice": {
    "placeholders": {
      "n": {
        "type": "double",
        "format": "compactSimpleCurrency",
        "optionalParameters": { "name": "USD" }
      }
    }
  }
}''';
      setupLocalizations(<String, String>{'en': arb}, useIntl4x: true);

      final String content = getGeneratedFileContent(locale: 'en');
      expect(content, contains('intl_number.NumberFormat(locale: intlLocale);'));
      expect(
        content,
        contains(
          'intl_number.NumberFormat(locale: intlLocale, '
          'digits: const intl_number.Digits.withFractionDigits(minimum: 2, maximum: 2));',
        ),
      );
      expect(content, contains('intl_number.NumberFormat.percent(locale: intlLocale);'));
      expect(
        content,
        contains(
          'intl_number.NumberFormat.compact(locale: intlLocale, '
          'signDisplay: intl_number.SignDisplay.always);',
        ),
      );
      expect(
        content,
        contains(
          'intl_number.NumberFormat.compact(locale: intlLocale, '
          'compactDisplay: intl_number.CompactDisplay.long);',
        ),
      );
      expect(
        content,
        contains(
          "intl_number.NumberFormat.currency(locale: intlLocale, currency: 'EUR', "
          'digits: const intl_number.Digits.withFractionDigits(minimum: 2, maximum: 2));',
        ),
      );
      expect(
        content,
        contains(
          "intl_number.NumberFormat.currency(locale: intlLocale, currency: 'USD', "
          'currencyDisplay: intl_number.CurrencyDisplay.narrowSymbol, '
          'notation: intl_number.CompactNotation());',
        ),
      );
    });

    test('throws L10nException on isCustomDateFormat: true', () {
      const arb = '''
{
  "customDate": "Date: {d}",
  "@customDate": {
    "placeholders": {
      "d": {
        "type": "DateTime",
        "format": "yyyy-MM-dd",
        "isCustomDateFormat": "true"
      }
    }
  }
}''';
      expect(
        () => setupLocalizations(<String, String>{'en': arb}, useIntl4x: true),
        throwsA(
          isA<L10nException>().having(
            (L10nException e) => e.message,
            'message',
            allOf(contains('custom date format "yyyy-MM-dd"'), contains('use-intl4x')),
          ),
        ),
      );
    });

    test('throws L10nException on unsupported date skeleton', () {
      const arb = '''
{
  "quarter": "Quarter: {d}",
  "@quarter": {
    "placeholders": {
      "d": { "type": "DateTime", "format": "yQQQ" }
    }
  }
}''';
      expect(
        () => setupLocalizations(<String, String>{'en': arb}, useIntl4x: true),
        throwsA(
          isA<L10nException>().having(
            (L10nException e) => e.message,
            'message',
            allOf(contains('yQQQ'), contains('use-intl4x')),
          ),
        ),
      );
    });

    test('reports parser error on unsupported inline date skeleton', () {
      const arb = '''
{
  "quarter": "Quarter: {d, date, ::yQQQ}",
  "@quarter": {
    "placeholders": {
      "d": { "type": "DateTime" }
    }
  }
}''';
      expect(
        () => setupLocalizations(<String, String>{'en': arb}, useIntl4x: true),
        throwsA(
          isA<L10nException>().having(
            (L10nException e) => e.message,
            'message',
            contains('Found syntax errors.'),
          ),
        ),
      );
      expect(logger.errorText, contains('use-intl4x'));
    });

    test('throws L10nException on NumberFormat customPattern', () {
      const arb = '''
{
  "customNumber": "{n}",
  "@customNumber": {
    "placeholders": {
      "n": {
        "type": "double",
        "format": "currency",
        "optionalParameters": { "name": "USD", "customPattern": "#,##0.00" }
      }
    }
  }
}''';
      expect(
        () => setupLocalizations(<String, String>{'en': arb}, useIntl4x: true),
        throwsA(
          isA<L10nException>().having(
            (L10nException e) => e.message,
            'message',
            allOf(contains('customPattern'), contains('use-intl4x')),
          ),
        ),
      );
    });

    test('throws L10nException on NumberFormat symbol override', () {
      const arb = r'''
{
  "customSymbol": "{n}",
  "@customSymbol": {
    "placeholders": {
      "n": {
        "type": "double",
        "format": "currency",
        "optionalParameters": { "name": "USD", "symbol": "$" }
      }
    }
  }
}''';
      expect(
        () => setupLocalizations(<String, String>{'en': arb}, useIntl4x: true),
        throwsA(
          isA<L10nException>().having(
            (L10nException e) => e.message,
            'message',
            allOf(contains('"symbol"'), contains('use-intl4x')),
          ),
        ),
      );
    });

    test('throws L10nException on currency format without explicit currency code', () {
      const arb = '''
{
  "price": "{n}",
  "@price": {
    "placeholders": {
      "n": {
        "type": "double",
        "format": "simpleCurrency"
      }
    }
  }
}''';
      expect(
        () => setupLocalizations(<String, String>{'en': arb}, useIntl4x: true),
        throwsA(
          isA<L10nException>().having(
            (L10nException e) => e.message,
            'message',
            allOf(contains('ISO 4217'), contains('use-intl4x')),
          ),
        ),
      );
    });

    test('throws L10nException on unsupported NumberFormat scientificPattern', () {
      const arb = '''
{
  "scientific": "{n}",
  "@scientific": {
    "placeholders": {
      "n": { "type": "double", "format": "scientificPattern" }
    }
  }
}''';
      expect(
        () => setupLocalizations(<String, String>{'en': arb}, useIntl4x: true),
        throwsA(
          isA<L10nException>().having(
            (L10nException e) => e.message,
            'message',
            allOf(contains('"scientificPattern"'), contains('use-intl4x')),
          ),
        ),
      );
    });
  });
}
