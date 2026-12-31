// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert' show jsonEncode;
import 'dart:io' as io show Directory, File, Platform, ProcessSignal, stderr;

import 'package:clang_tidy/clang_tidy.dart';
import 'package:clang_tidy/src/command.dart';
import 'package:clang_tidy/src/lint_target.dart';
import 'package:clang_tidy/src/options.dart';
import 'package:engine_repo_tools/engine_repo_tools.dart';
import 'package:path/path.dart' as path;
import 'package:process/process.dart';
import 'package:process_fakes/process_fakes.dart';
import 'package:process_runner/process_runner.dart';
import 'package:test/test.dart';

/// A test fixture for the `clang-tidy` tool.
final class Fixture {
  /// Simulates running the tool with the given [args].
  factory Fixture.fromCommandLine(
    List<String> args, {
    ProcessManager? processManager,
    Engine? engine,
  }) {
    processManager ??= FakeProcessManager();
    final outBuffer = StringBuffer();
    final errBuffer = StringBuffer();
    return Fixture._(
      ClangTidy.fromCommandLine(
        args,
        outSink: outBuffer,
        errSink: errBuffer,
        processManager: processManager,
        engine: engine,
      ),
      errBuffer,
    );
  }

  /// Simulates running the tool with the given [options].
  factory Fixture.fromOptions(Options options, {ProcessManager? processManager}) {
    processManager ??= FakeProcessManager();
    final outBuffer = StringBuffer();
    final errBuffer = StringBuffer();
    return Fixture._(
      ClangTidy(
        buildCommandsPath: options.buildCommandsPath,
        lintTarget: options.lintTarget,
        fix: options.fix,
        outSink: outBuffer,
        errSink: errBuffer,
        processManager: processManager,
      ),
      errBuffer,
    );
  }

  Fixture._(this.tool, this.errBuffer);

  /// The `clang-tidy` tool.
  final ClangTidy tool;

  /// Captured `stderr` from the tool.
  final StringBuffer errBuffer;
}

// Recorded locally from clang-tidy.
const String _tidyOutput = '''
/runtime.dart_isolate.o" in /Users/aaclarke/dev/engine/src/out/host_debug exited with code 1
3467 warnings generated.
/Users/aaclarke/dev/engine/src/flutter/runtime/dart_isolate.cc:167:32: error: std::move of the const variable 'dart_entrypoint_args' has no effect; remove std::move() or make the variable non-const [performance-move-const-arg,-warnings-as-errors]
                               std::move(dart_entrypoint_args))) {
                               ^~~~~~~~~~                    ~
Suppressed 3474 warnings (3466 in non-user code, 8 NOLINT).
Use -header-filter=.* to display errors from all non-system headers. Use -system-headers to display errors from system headers as well.
1 warning treated as error
:
3467 warnings generated.
Suppressed 3474 warnings (3466 in non-user code, 8 NOLINT).
Use -header-filter=.* to display errors from all non-system headers. Use -system-headers to display errors from system headers as well.
1 warning treated as error



''';

const String _tidyTrimmedOutput = '''
/Users/aaclarke/dev/engine/src/flutter/runtime/dart_isolate.cc:167:32: error: std::move of the const variable 'dart_entrypoint_args' has no effect; remove std::move() or make the variable non-const [performance-move-const-arg,-warnings-as-errors]
                               std::move(dart_entrypoint_args))) {
                               ^~~~~~~~~~                    ~
Suppressed 3474 warnings (3466 in non-user code, 8 NOLINT).
Use -header-filter=.* to display errors from all non-system headers. Use -system-headers to display errors from system headers as well.
1 warning treated as error''';

void _withTempFile(String prefix, void Function(String path) func) {
  final String filePath = path.join(io.Directory.systemTemp.path, '$prefix-temp-file');
  final file = io.File(filePath);
  file.createSync();
  try {
    func(file.path);
  } finally {
    file.deleteSync();
  }
}

final _engineRoot = Engine.findWithin();

void main() {
  // This test requires a compile_commands.json file to exist.
  //
  // We can provide exactly which build to use, i.e.:
  //    COMPILE_COMMANDS_PATH=/path/to/compile_commands.json dart test
  //
  // Or, we can fall back to the latest build output if one isn't provided.
  final String buildCommands;
  if (io.Platform.environment['COMPILE_COMMANDS_PATH'] case final String compileCommandsPath) {
    buildCommands = compileCommandsPath;
  } else {
    final String? inferredPath = _engineRoot.latestOutput()?.compileCommandsJson.path;
    io.stderr.writeln('No COMPILE_COMMANDS_PATH found in environment.');
    if (inferredPath != null) {
      io.stderr.writeln('Inferring the last build output: $inferredPath');
      buildCommands = inferredPath;
    } else {
      fail('No outputs or build commands found.');
    }
  }

  test('--help gives help, and uses host_debug by default outside of an engine root', () async {
    final io.Directory rootDir = io.Directory.systemTemp.createTempSync('clang_tidy_test');
    try {
      final fixture = Fixture.fromCommandLine(<String>[
        '--help',
      ], engine: TestEngine.createTemp(rootDir: rootDir));
      final int result = await fixture.tool.run();

      expect(fixture.tool.options.help, isTrue);
      expect(result, equals(0));

      final errors = fixture.errBuffer.toString();
      expect(errors, contains('Usage: '));
      expect(errors, contains('defaults to "host_debug"'));
    } finally {
      rootDir.deleteSync(recursive: true);
    }
  });

  test(
    '--help gives help, and uses the latest build by default outside in an engine root',
    () async {
      final io.Directory rootDir = io.Directory.systemTemp.createTempSync('clang_tidy_test');
      final buildDir = io.Directory(path.join(rootDir.path, 'out', 'host_debug_unopt_arm64'))
        ..createSync(recursive: true);
      try {
        final fixture = Fixture.fromCommandLine(
          <String>['--help'],
          engine: TestEngine.createTemp(
            rootDir: rootDir,
            outputs: <TestOutput>[TestOutput(buildDir)],
          ),
        );
        final int result = await fixture.tool.run();

        expect(fixture.tool.options.help, isTrue);
        expect(result, equals(0));

        final errors = fixture.errBuffer.toString();
        expect(errors, contains('Usage: '));
        expect(errors, contains('defaults to "host_debug_unopt_arm64"'));
      } finally {
        rootDir.deleteSync(recursive: true);
      }
    },
  );

  test('trimmed clang-tidy output', () {
    expect(_tidyTrimmedOutput, equals(ClangTidy.trimOutput(_tidyOutput)));
  });

  test('Error when --compile-commands and --target-variant are used together', () async {
    final fixture = Fixture.fromCommandLine(<String>[
      '--compile-commands',
      '/unused',
      '--target-variant',
      'unused',
    ]);

    final int result = await fixture.tool.run();

    expect(result, equals(1));
    expect(
      fixture.errBuffer.toString(),
      contains('ERROR: --compile-commands option cannot be used with --target-variant.'),
    );
  });

  test('Error when --compile-commands and --src-dir are used together', () async {
    final fixture = Fixture.fromCommandLine(<String>[
      '--compile-commands',
      '/unused',
      '--src-dir',
      '/unused',
    ]);
    final int result = await fixture.tool.run();

    expect(result, equals(1));
    expect(
      fixture.errBuffer.toString(),
      contains('ERROR: --compile-commands option cannot be used with --src-dir.'),
    );
  });

  test('shard-id valid', () async {
    _withTempFile('shard-id-valid', (String path) {
      final options = Options.fromCommandLine(<String>[
        '--compile-commands=$path',
        '--shard-variants=variant',
        '--shard-id=1',
      ]);
      expect(options.errorMessage, isNull);
      expect(options.shardId, equals(1));
    });
  });

  test('clang-tidy specified', () async {
    _withTempFile('shard-id-valid', (String path) {
      final options = Options.fromCommandLine(<String>[
        '--compile-commands=$path',
        '--clang-tidy=foo/bar',
      ]);
      expect(options.clangTidyPath, isNotNull);
      expect(options.clangTidyPath!.path, equals('foo/bar'));
    });
  });

  test('clang-tidy unspecified', () async {
    _withTempFile('shard-id-valid', (String path) {
      final options = Options.fromCommandLine(<String>[]);
      expect(options.clangTidyPath, isNull);
    });
  });

  test('shard-id invalid', () async {
    _withTempFile('shard-id-valid', (String path) {
      final errBuffer = StringBuffer();
      final options = Options.fromCommandLine(<String>[
        '--compile-commands=$path',
        '--shard-variants=variant',
        '--shard-id=2',
      ], errSink: errBuffer);
      expect(options.errorMessage, isNotNull);
      expect(options.shardId, isNull);
      expect(options.errorMessage, contains('Invalid shard-id value'));
    });
  });

  test('Error when --compile-commands path does not exist', () async {
    final fixture = Fixture.fromCommandLine(<String>['--compile-commands', '/does/not/exist']);
    final int result = await fixture.tool.run();

    expect(result, equals(1));
    expect(
      fixture.errBuffer.toString().split('\n')[0],
      matches(r"ERROR: Build commands path .*/does/not/exist doesn't exist."),
    );
  });

  test('Error when --src-dir path does not exist, uses target variant in path', () async {
    final fixture = Fixture.fromCommandLine(<String>[
      '--src-dir',
      '/does/not/exist',
      '--target-variant',
      'ios_debug_unopt',
    ]);
    final int result = await fixture.tool.run();

    expect(result, equals(1));
    expect(
      fixture.errBuffer.toString().split('\n')[0],
      matches(
        r'ERROR: Build commands path .*/does/not/exist'
        r'[/\\]out[/\\]ios_debug_unopt[/\\]compile_commands.json'
        r" doesn't exist.",
      ),
    );
  });

  test('Error when --lint-all and --lint-head are used together', () async {
    final fixture = Fixture.fromCommandLine(<String>[
      '--compile-commands',
      '/unused',
      '--lint-all',
      '--lint-head',
    ]);
    final int result = await fixture.tool.run();

    expect(result, equals(1));
    expect(
      fixture.errBuffer.toString(),
      contains('ERROR: At most one of --lint-all, --lint-head, --lint-regex can be passed.'),
    );
  });

  test('Error when --lint-all and --lint-regex are used together', () async {
    final fixture = Fixture.fromCommandLine(<String>[
      '--compile-commands',
      '/unused',
      '--lint-all',
      '--lint-regex=".*"',
    ]);
    final int result = await fixture.tool.run();

    expect(result, equals(1));
    expect(
      fixture.errBuffer.toString(),
      contains('ERROR: At most one of --lint-all, --lint-head, --lint-regex can be passed.'),
    );
  });

  test('lintAll fails when no compile command names a file of the repository', () async {
    // A database of another tree: --lint-all over it would lint nothing and
    // pass, which on a bot would hide a database that does not describe the
    // checkout.
    final io.Directory tmp = io.Directory.systemTemp.createTempSync('clang_tidy_elsewhere');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final elsewhere = io.File(path.join(tmp.path, 'compile_commands.json'))
      ..writeAsStringSync(
        jsonEncode(<Object?>[
          <String, Object?>{
            'directory': tmp.path,
            'command': '/usr/bin/clang/bin/clang++ -c elsewhere.cc',
            'file': 'elsewhere.cc',
          },
        ]),
      );
    final fixture = Fixture.fromOptions(
      Options(buildCommandsPath: elsewhere, lintTarget: const LintAll()),
    );
    final int result = await fixture.tool.run();
    expect(result, equals(1));
    expect(fixture.errBuffer.toString(), contains('names a file of'));
  });

  // A database of one compile command, for [file] (relative to
  // [directory], or absolute), in a temporary directory of its own.
  io.File databaseOf(String directory, String file) {
    final io.Directory tmp = io.Directory.systemTemp.createTempSync('clang_tidy_database');
    addTearDown(() => tmp.deleteSync(recursive: true));
    return io.File(path.join(tmp.path, 'compile_commands.json'))..writeAsStringSync(
      jsonEncode(<Object?>[
        <String, Object?>{
          'directory': directory,
          'command': '/usr/bin/clang/bin/clang++ -c $file',
          'file': file,
        },
      ]),
    );
  }

  // A lint of the files that match a name no file has: nothing to lint,
  // whatever the database.
  const nothing = LintRegex(r'/no file of the repository has this name\.cc$');

  test(
    'a lint of some files fails when no compile command names a file of the repository',
    () async {
      // The database of another tree again. A lint of some files finds none
      // of them in it either, and would pass as "no changed files".
      final io.Directory elsewhere = io.Directory.systemTemp.createTempSync('clang_tidy_elsewhere');
      addTearDown(() => elsewhere.deleteSync(recursive: true));
      final fixture = Fixture.fromOptions(
        Options(buildCommandsPath: databaseOf(elsewhere.path, 'elsewhere.cc'), lintTarget: nothing),
      );
      final int result = await fixture.tool.run();
      expect(result, equals(1));
      expect(fixture.errBuffer.toString(), contains('names a file of'));
    },
  );

  test(
    'a lint of some files fails when the compile commands name third_party files alone',
    () async {
      // What a database is left with when the repository's own files are
      // spelled otherwise: the files under third_party, which no lint takes.
      final String repository = Options(
        buildCommandsPath: io.File('unused'),
        lintTarget: nothing,
      ).repoPath.path;
      final fixture = Fixture.fromOptions(
        Options(
          buildCommandsPath: databaseOf(repository, 'third_party/elsewhere/elsewhere.cc'),
          lintTarget: nothing,
        ),
      );
      final int result = await fixture.tool.run();
      expect(result, equals(1));
      expect(fixture.errBuffer.toString(), contains('names a file of'));
    },
  );

  test(
    "a lint of some files passes with nothing to lint when the database is the repository's",
    () async {
      // A database that names a file of the repository, and a lint that asks
      // for other files: nothing to lint, as when a change touches no source.
      final String repository = Options(
        buildCommandsPath: io.File('unused'),
        lintTarget: nothing,
      ).repoPath.path;
      final fixture = Fixture.fromOptions(
        Options(buildCommandsPath: databaseOf(repository, 'fml/elsewhere.cc'), lintTarget: nothing),
      );
      final int result = await fixture.tool.run();
      expect(result, equals(0));
      expect(fixture.errBuffer.toString(), isEmpty);
    },
  );

  test('lintAll=true checks all files', () async {
    final fixture = Fixture.fromOptions(
      Options(buildCommandsPath: io.File(buildCommands), lintTarget: const LintAll()),
    );
    final List<io.File> fileList = await fixture.tool.computeFilesOfInterest();
    expect(fileList.length, greaterThan(1000));
  });

  test('lintAll=false does not check all files', () async {
    final fixture = Fixture.fromOptions(
      Options(
        buildCommandsPath: io.File(buildCommands),
        // Intentional:
        // ignore: avoid_redundant_argument_values
        lintTarget: const LintChanged(),
      ),
      processManager: FakeProcessManager(
        onStart: (FakeCommandLogEntry entry) {
          if (entry.command.first == 'git') {
            // This just allows git to not actually be called.
            return FakeProcess();
          }
          return FakeProcessManager.unhandledStart(entry);
        },
      ),
    );
    final List<io.File> fileList = await fixture.tool.computeFilesOfInterest();
    expect(fileList.length, lessThan(300));
  });

  test('lintAll=pattern checks based on a RegEx', () async {
    final fixture = Fixture.fromOptions(
      Options(
        buildCommandsPath: io.File(buildCommands),
        lintTarget: const LintRegex(r'.*test.*\.cc$'),
      ),
      processManager: FakeProcessManager(
        onStart: (FakeCommandLogEntry entry) {
          if (entry.command.first == 'git') {
            // This just allows git to not actually be called.
            return FakeProcess();
          }
          return FakeProcessManager.unhandledStart(entry);
        },
      ),
    );
    final List<io.File> fileList = await fixture.tool.computeFilesOfInterest();
    expect(fileList.length, lessThan(2000));
  });

  test('Sharding', () async {
    final fixture = Fixture.fromOptions(
      Options(buildCommandsPath: io.File(buildCommands), lintTarget: const LintAll()),
      processManager: FakeProcessManager(
        onStart: (FakeCommandLogEntry entry) {
          if (entry.command.first == 'git') {
            // This just allows git to not actually be called.
            return FakeProcess();
          }
          return FakeProcessManager.unhandledStart(entry);
        },
      ),
    );

    Map<String, String> makeBuildCommandEntry(String filePath) {
      return <String, String>{
        'directory': '/unused',
        'command': '../../buildtools/mac-x64/clang/bin/clang $filePath',
        'file': filePath,
      };
    }

    final filePaths = <String>[for (int i = 0; i < 10; ++i) '/path/to/a/source_file_$i.cc'];
    final List<Map<String, String>> buildCommandsData = filePaths
        .map((String e) => makeBuildCommandEntry(e))
        .toList();
    final List<Map<String, String>> shardBuildCommandsData = filePaths
        .sublist(6)
        .map((String e) => makeBuildCommandEntry(e))
        .toList();

    {
      final List<Command> commands = await fixture.tool.getLintCommandsForFiles(
        buildCommandsData,
        filePaths.map((String e) => io.File(e)).toList(),
        <List<dynamic>>[shardBuildCommandsData],
        0,
      );
      final Iterable<String> commandFilePaths = commands.map((Command e) => e.filePath);
      expect(commands.length, equals(8));
      expect(commandFilePaths.contains('/path/to/a/source_file_0.cc'), true);
      expect(commandFilePaths.contains('/path/to/a/source_file_1.cc'), true);
      expect(commandFilePaths.contains('/path/to/a/source_file_2.cc'), true);
      expect(commandFilePaths.contains('/path/to/a/source_file_3.cc'), true);
      expect(commandFilePaths.contains('/path/to/a/source_file_4.cc'), true);
      expect(commandFilePaths.contains('/path/to/a/source_file_5.cc'), true);
      expect(commandFilePaths.contains('/path/to/a/source_file_6.cc'), true);
      expect(commandFilePaths.contains('/path/to/a/source_file_7.cc'), false);
      expect(commandFilePaths.contains('/path/to/a/source_file_8.cc'), true);
      expect(commandFilePaths.contains('/path/to/a/source_file_9.cc'), false);
    }
    {
      final List<Command> commands = await fixture.tool.getLintCommandsForFiles(
        buildCommandsData,
        filePaths.map((String e) => io.File(e)).toList(),
        <List<Map<String, String>>>[shardBuildCommandsData],
        1,
      );

      final Iterable<String> commandFilePaths = commands.map((Command e) => e.filePath);
      expect(commands.length, equals(8));
      expect(commandFilePaths.contains('/path/to/a/source_file_0.cc'), true);
      expect(commandFilePaths.contains('/path/to/a/source_file_1.cc'), true);
      expect(commandFilePaths.contains('/path/to/a/source_file_2.cc'), true);
      expect(commandFilePaths.contains('/path/to/a/source_file_3.cc'), true);
      expect(commandFilePaths.contains('/path/to/a/source_file_4.cc'), true);
      expect(commandFilePaths.contains('/path/to/a/source_file_5.cc'), true);
      expect(commandFilePaths.contains('/path/to/a/source_file_6.cc'), false);
      expect(commandFilePaths.contains('/path/to/a/source_file_7.cc'), true);
      expect(commandFilePaths.contains('/path/to/a/source_file_8.cc'), false);
      expect(commandFilePaths.contains('/path/to/a/source_file_9.cc'), true);
    }
  });

  test('No Commands are produced when no files changed', () async {
    final fixture = Fixture.fromOptions(
      Options(buildCommandsPath: io.File(buildCommands), lintTarget: const LintAll()),
    );

    const filePath = '/path/to/a/source_file.cc';
    final List<dynamic> buildCommandsData = <Map<String, dynamic>>[
      <String, dynamic>{
        'directory': '/unused',
        'command': '../../buildtools/mac-x64/clang/bin/clang $filePath',
        'file': filePath,
      },
    ];
    final List<Command> commands = await fixture.tool.getLintCommandsForFiles(
      buildCommandsData,
      <io.File>[],
      <List<dynamic>>[],
      null,
    );

    expect(commands, isEmpty);
  });

  test('A Command is produced when a file is changed', () async {
    final fixture = Fixture.fromOptions(
      Options(buildCommandsPath: io.File(buildCommands), lintTarget: const LintAll()),
    );

    // This file needs to exist, and be UTF8 line-parsable.
    final String filePath = path.join(
      _engineRoot.flutterDir.path,
      'tools',
      'clang_tidy',
      'test',
      'clang_tidy_test.dart',
    );
    final List<dynamic> buildCommandsData = <Map<String, dynamic>>[
      <String, dynamic>{
        'directory': '/unused',
        'command': '../../buildtools/mac-x64/clang/bin/clang $filePath',
        'file': filePath,
      },
    ];
    final List<Command> commands = await fixture.tool.getLintCommandsForFiles(
      buildCommandsData,
      <io.File>[io.File(filePath)],
      <List<dynamic>>[],
      null,
    );

    expect(commands, isNotEmpty);
    final Command command = commands.first;
    expect(command.tidyPath, contains('clang/bin/clang-tidy'));
    final noFixOptions = Options(buildCommandsPath: io.File('.'));
    expect(noFixOptions.fix, isFalse);
    final WorkerJob jobNoFix = command.createLintJob(noFixOptions);
    expect(jobNoFix.command[0], endsWith('../../buildtools/mac-x64/clang/bin/clang-tidy'));
    expect(jobNoFix.command[1], endsWith(filePath.replaceAll('/', io.Platform.pathSeparator)));
    expect(jobNoFix.command[2], '--warnings-as-errors=*');
    expect(jobNoFix.command[3], '--');
    expect(jobNoFix.command[4], '');
    expect(jobNoFix.command[5], endsWith(filePath));

    final fixOptions = Options(buildCommandsPath: io.File('.'), fix: true);
    final WorkerJob jobWithFix = command.createLintJob(fixOptions);
    expect(jobWithFix.command[0], endsWith('../../buildtools/mac-x64/clang/bin/clang-tidy'));
    expect(jobWithFix.command[1], endsWith(filePath.replaceAll('/', io.Platform.pathSeparator)));
    expect(jobWithFix.command[2], '--warnings-as-errors=*');
    expect(jobWithFix.command[3], '--fix');
    expect(jobWithFix.command[4], '--format-style=file');
    expect(jobWithFix.command[5], '--');
    expect(jobWithFix.command[6], '');
    expect(jobWithFix.command[7], endsWith(filePath));
  });

  test('Command getLintAction flags third_party files', () async {
    final LintAction lintAction = await Command.getLintAction(
      '/some/file/in/a/third_party/dependency',
    );

    expect(lintAction, equals(LintAction.skipThirdParty));
  });

  test('Command getLintAction flags missing files', () async {
    final LintAction lintAction = await Command.getLintAction('/does/not/exist');

    expect(lintAction, equals(LintAction.skipMissing));
  });

  test('Command getLintAction handles non-UTF8 files without throwing', () async {
    final io.Directory tempDir = io.Directory.systemTemp.createTempSync('clang_tidy_test_');
    final tempFile = io.File(path.join(tempDir.path, 'non_utf8_file.cc'));
    tempFile.writeAsBytesSync(<int>[0x80, 0x81, 0xFE, 0xFF, 0x0A]);
    try {
      final LintAction lintAction = await Command.getLintAction(tempFile.path);
      expect(lintAction, equals(LintAction.lint));
    } finally {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('Command getLintActionFromContents flags FLUTTER_NOLINT', () async {
    final LintAction lintAction = await Command.lintActionFromContents(
      Stream<String>.fromIterable(<String>[
        '// Copyright 2013 The Flutter Authors. All rights reserved.\n',
        '// Use of this source code is governed by a BSD-style license that can be\n',
        '// found in the LICENSE file.\n',
        '\n',
        '// FLUTTER_NOLINT: https://github.com/flutter/flutter/issues/68332\n',
        '\n',
        '#include "flutter/shell/version/version.h"\n',
      ]),
    );

    expect(lintAction, equals(LintAction.skipNoLint));
  });

  test('Command getLintActionFromContents flags malformed FLUTTER_NOLINT', () async {
    final LintAction lintAction = await Command.lintActionFromContents(
      Stream<String>.fromIterable(<String>[
        '// Copyright 2013 The Flutter Authors. All rights reserved.\n',
        '// Use of this source code is governed by a BSD-style license that can be\n',
        '// found in the LICENSE file.\n',
        '\n',
        '// FLUTTER_NOLINT: https://gir/flutter/issues/68332\n',
        '\n',
        '#include "flutter/shell/version/version.h"\n',
      ]),
    );

    expect(lintAction, equals(LintAction.failMalformedNoLint));
  });

  test('Command getLintActionFromContents flags that we should lint', () async {
    final LintAction lintAction = await Command.lintActionFromContents(
      Stream<String>.fromIterable(<String>[
        '// Copyright 2013 The Flutter Authors. All rights reserved.\n',
        '// Use of this source code is governed by a BSD-style license that can be\n',
        '// found in the LICENSE file.\n',
        '\n',
        '#include "flutter/shell/version/version.h"\n',
      ]),
    );

    expect(lintAction, equals(LintAction.lint));
  });

  test('Command filters out sed command after a compile command', () {
    final command = Command.fromMap(<String, String>{
      'directory': '/unused',
      'command':
          '../../buildtools/mac-x64/clang/bin/clang filename '
          "&& sed -i 's@/b/f/w@../..@g' filename",
      'file': 'unused',
    });
    expect(command.tidyArgs.trim(), 'filename');
  });

  test('Command filters out the -MF flag', () {
    final command = Command.fromMap(<String, String>{
      'directory': '/unused',
      'command': '../../buildtools/mac-x64/clang/bin/clang -MF stuff filename ',
      'file': 'unused',
    });
    expect(command.tidyArgs.trim(), 'filename');
  });

  test('Command filters out rewrapper command before a compile command', () {
    final command = Command.fromMap(<String, String>{
      'directory': '/unused',
      'command':
          'flutter/engine/src/buildtools/mac-arm64/reclient/rewrapper '
          '--cfg=flutter/engine/src/flutter/build/rbe/rewrapper-mac-arm64.cfg '
          '--exec_root=flutter/engine/src/ '
          '--labels=type=compile,compiler=clang,lang=cpp '
          '../../buildtools/mac-x64/clang/bin/clang++ filename ',
      'file': 'unused',
    });
    expect(command.tidyArgs.trim(), 'filename');
  });

  test('Command reads an arguments list as it is: no splitting, no unquoting', () {
    // As compile_commands.py writes a Bazel build's entry: `arguments` as the
    // action runs them, `command` as their shell quoting.
    const compiler = '/path/to/buildtools/linux-x64/clang/bin/clang++';
    final command = Command.fromMap(<String, Object?>{
      'directory': '/unused',
      'arguments': <String>[
        '/path/to/reclient/rewrapper',
        '--cfg=/path/to/rewrapper-linux.cfg',
        '--exec_root=/path/to/',
        compiler,
        '-MD',
        '-MF',
        'x.d',
        '-DDART_LEGACY_API=[[deprecated]]',
        '-Iengine/src',
        '-c',
        'engine/src/flutter/fml/x.cc',
        '-o',
        'x.o',
      ],
      'command':
          '/path/to/reclient/rewrapper --cfg=/path/to/rewrapper-linux.cfg '
          '--exec_root=/path/to/ $compiler -MD -MF x.d '
          "'-DDART_LEGACY_API=[[deprecated]]' -Iengine/src -c engine/src/flutter/fml/x.cc -o x.o",
      'file': 'engine/src/flutter/fml/x.cc',
    });
    expect(command.tidyArguments, <String>[
      '-MD',
      '-DDART_LEGACY_API=[[deprecated]]',
      '-Iengine/src',
      '-c',
      'engine/src/flutter/fml/x.cc',
      '-o',
      'x.o',
    ]);
    expect(command.tidyPath, '/path/to/buildtools/linux-x64/clang/bin/clang-tidy');

    final WorkerJob job = command.createLintJob(Options(buildCommandsPath: io.File('.')));
    expect(job.command[0], command.tidyPath);
    expect(job.command.sublist(job.command.indexOf('--') + 1), command.tidyArguments);
  });

  test('Command reads an entry that has an arguments list and no command', () {
    final command = Command.fromMap(<String, Object?>{
      'directory': '/unused',
      'arguments': <String>['../../buildtools/mac-x64/clang/bin/clang', '-MF', 'stuff', 'filename'],
      'file': 'unused',
    });
    expect(command.tidyArguments, <String>['filename']);
    expect(command.tidyPath, '../../buildtools/mac-x64/clang/bin/clang-tidy');
  });

  test('Command filters out a command appended to an arguments list', () {
    final command = Command.fromMap(<String, Object?>{
      'directory': '/unused',
      'arguments': <String>[
        '../../buildtools/mac-x64/clang/bin/clang',
        'filename',
        '&&',
        'sed',
        '-i',
        's@/b/f/w@../..@g',
        'filename',
      ],
      'file': 'unused',
    });
    expect(command.tidyArguments, <String>['filename']);
  });

  test('Command splits a command string on spaces when there is no arguments list', () {
    final command = Command.fromMap(<String, String>{
      'directory': '/unused',
      'command': '../../buildtools/mac-x64/clang/bin/clang -MF stuff filename',
      'file': 'unused',
    });
    expect(command.arguments, isNull);
    expect(command.tidyArguments, command.tidyArgs.split(' '));
    expect(command.tidyArguments, <String>['', 'filename']);
  });

  test('Files that cause clang-tidy to segfault are skipped', () async {
    final fileListFixture = Fixture.fromOptions(
      Options(buildCommandsPath: io.File(buildCommands), lintTarget: const LintAll()),
    );
    final String firstFilePath = (await fileListFixture.tool.computeFilesOfInterest()).first.path;

    final fakeProcessManager = FakeProcessManager(
      onStart: (FakeCommandLogEntry entry) {
        if (entry.command.first.endsWith('clang-tidy')) {
          return FakeProcess(exitCode: -io.ProcessSignal.sigsegv.signalNumber);
        }
        return FakeProcessManager.unhandledStart(entry);
      },
    );

    final List<dynamic> commandsData = <Map<String, dynamic>>[
      <String, dynamic>{
        'file': firstFilePath,
        'directory': '/unused',
        'command': 'clang/bin/clang $firstFilePath',
      },
    ];

    final commands = io.File(path.join(io.Directory.systemTemp.path, 'test_compile_commands.json'));
    int result;
    try {
      commands.writeAsStringSync(jsonEncode(commandsData));
      final fixture = Fixture.fromOptions(
        Options(buildCommandsPath: commands, lintTarget: const LintAll()),
        processManager: fakeProcessManager,
      );
      result = await fixture.tool.run();
    } finally {
      commands.deleteSync();
    }

    expect(result, 0);
  });
}
