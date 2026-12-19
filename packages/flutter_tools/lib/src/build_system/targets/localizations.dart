// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import '../../base/file_system.dart';
import '../../convert.dart';
import '../../localizations/gen_l10n.dart';
import '../../localizations/gen_l10n_types.dart';
import '../../localizations/localizations_utils.dart';
import '../build_system.dart';
import '../depfile.dart';

const _kDependenciesFileName = 'gen_l10n_inputs_and_outputs.json';
const _kArbDirectoryFileName = 'gen_localizations_arb_directory.txt';

/// A build step that runs the generate localizations script from
/// dev/tool/localizations.
class GenerateLocalizationsTarget extends Target {
  const GenerateLocalizationsTarget();

  @override
  List<Target> get dependencies => <Target>[];

  @override
  List<Source> get inputs => <Source>[
    // This is added as a convenience for developing the tool.
    const Source.pattern(
      '{FLUTTER_ROOT}/packages/flutter_tools/lib/src/build_system/targets/localizations.dart',
    ),
    const Source.pattern('{PROJECT_DIR}/pubspec.yaml', optional: true),
  ];

  @override
  String get name => 'gen_localizations';

  @override
  List<Source> get outputs => const <Source>[Source.pattern('{BUILD_DIR}/$_kArbDirectoryFileName')];

  @override
  List<String> get depfiles => <String>['gen_localizations.d'];

  @override
  ResolvedFiles resolveInputs(Environment environment) {
    final ResolvedFiles inputs = super.resolveInputs(environment);
    final File arbDirectoryFile = environment.buildDir.childFile(_kArbDirectoryFileName);
    if (!arbDirectoryFile.existsSync()) {
      return inputs;
    }

    // The depfile tracks only the ARBs that were present during generation.
    // Look for new files in the last configured ARB directory without
    // reparsing l10n.yaml on every hot reload. Keep old depfile inputs so
    // that removed files still invalidate the target.
    final FileSystem fileSystem = environment.fileSystem;
    final unrecorded = <File>[];
    try {
      final String arbDirectoryPath = arbDirectoryFile.readAsStringSync();
      // An empty or relative path cannot be a recorded ARB directory. Do not
      // trim it, since whitespace may be part of a legitimate directory name.
      if (!fileSystem.path.isAbsolute(arbDirectoryPath)) {
        return _IncompleteArbInputs(inputs.sources);
      }
      final Directory arbDirectory = fileSystem.directory(arbDirectoryPath);
      if (!arbDirectory.existsSync()) {
        return _IncompleteArbInputs(inputs.sources);
      }
      // Compare canonical paths without changing the recorded dependency paths.
      final paths = <String>{
        for (final File file in inputs.sources) fileSystem.path.canonicalize(file.path),
      };
      for (final File file in AppResourceBundleCollection.arbFilesIn(arbDirectory)) {
        if (paths.add(fileSystem.path.canonicalize(file.path))) {
          unrecorded.add(fileSystem.file(fileSystem.path.normalize(file.absolute.path)));
        }
      }
    } on FileSystemException {
      // Regenerate stale metadata and leave any input diagnostics to the generator.
      return _IncompleteArbInputs(inputs.sources);
    }
    // Regenerate the depfile when it omits an ARB, even if the file's
    // timestamp or hash was already cached (e.g. the file was added while
    // the previous generation was formatting its outputs).
    return unrecorded.isEmpty
        ? inputs
        : _IncompleteArbInputs(<File>[...inputs.sources, ...unrecorded]);
  }

  @override
  Future<bool> canSkip(Environment environment) async {
    final File configFile = environment.projectDir.childFile('l10n.yaml');
    return !configFile.existsSync();
  }

  @override
  Future<void> build(Environment environment) async {
    final File configFile = environment.projectDir.childFile('l10n.yaml');
    assert(configFile.existsSync());

    // Keep in mind that this is also defined in the following locations:
    // 1. flutter_tools/lib/src/commands/generate_localizations.dart
    // 2. flutter_tools/test/general.shard/build_system/targets/localizations_test.dart
    // Keep the value consistent in all three locations to ensure behavior is the
    // same across "flutter gen-l10n" and "flutter run".
    final String defaultArbDir = environment.fileSystem.path.join('lib', 'l10n');

    final LocalizationOptions options = parseLocalizationsOptionsFromYAML(
      file: configFile,
      logger: environment.logger,
      fileSystem: environment.fileSystem,
      defaultArbDir: defaultArbDir,
    );
    final LocalizationsGenerator generator = await generateLocalizations(
      logger: environment.logger,
      options: options,
      projectDir: environment.projectDir,
      dependenciesDir: environment.buildDir,
      fileSystem: environment.fileSystem,
      artifacts: environment.artifacts,
      processManager: environment.processManager,
    );

    final dependencies = json.decode(
      environment.buildDir.childFile(_kDependenciesFileName).readAsStringSync(),
    ) as Map<String, Object?>;
    final inputs = dependencies['inputs'] as List<Object?>?;
    final outputs = dependencies['outputs'] as List<Object?>?;
    final depfile = Depfile(
      <File>[
        configFile,
        if (inputs != null)
          for (final Object inputFile in inputs.whereType<Object>())
            environment.fileSystem.file(inputFile),
      ],
      <File>[
        if (outputs != null)
          for (final Object outputFile in outputs.whereType<Object>())
            environment.fileSystem.file(outputFile),
      ],
    );
    environment.depFileService.writeToFile(
      depfile,
      environment.buildDir.childFile('gen_localizations.d'),
    );
    environment.buildDir
        .childFile(_kArbDirectoryFileName)
        .writeAsStringSync(
          environment.fileSystem.path.normalize(generator.inputDirectory.absolute.path),
        );
  }
}

class _IncompleteArbInputs implements ResolvedFiles {
  const _IncompleteArbInputs(this.sources);

  @override
  final List<File> sources;

  @override
  bool get containsNewDepfile => true;
}
