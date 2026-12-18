// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:engine_repo_tools/engine_repo_tools.dart';
import 'package:path/path.dart' as p;
import 'package:process_fakes/process_fakes.dart';
import 'package:skia_gold_client/skia_gold_client.dart';
import 'package:skia_gold_client/src/release_version.dart';
import 'package:test/test.dart';

void main() {
  /// A mock commit hash that is used to simulate a successful git call.
  const mockCommitHash = '1234567890abcdef';

  /// Simulating what a presubmit environment would look like.
  const presubmitEnv = <String, String>{
    'GIT_BRANCH': 'master',
    'GOLDCTL': 'python tools/goldctl.py',
    'GOLD_TRYJOB': 'flutter/flutter/1234567890',
    'LOGDOG_STREAM_PREFIX': 'buildbucket/cr-buildbucket.appspot.com/1234567890/+/logdog',
    'LUCI_CONTEXT': '{}',
  };

  /// Simulating what a postsubmit environment would look like.
  const postsubmitEnv = <String, String>{
    'GIT_BRANCH': 'master',
    'GOLDCTL': 'python tools/goldctl.py',
    'LOGDOG_STREAM_PREFIX': 'buildbucket/cr-buildbucket.appspot.com/1234567890/+/logdog',
    'LUCI_CONTEXT': '{}',
  };

  /// Simulating what a local environment would look like.
  const localEnv = <String, String>{};

  /// Creates a [SkiaGoldClient] with the given [dimensions] and [verbose] flag.
  ///
  /// Optionally, the [onRun] function can be provided to handle the execution
  /// of the command-line tool. If not provided, it throws an
  /// [UnsupportedError] by default.
  ///
  /// Side-effects of the client can be observed through the test fixture.
  SkiaGoldClient createClient(
    _TestFixture fixture, {
    required Map<String, String> environment,
    ReleaseVersion? engineVersion,
    Map<String, String>? dimensions,
    String? prefix,
    bool verbose = false,
    GoldctlTimeoutPolicy? goldctlTimeoutPolicy,
    io.ProcessResult Function(FakeCommandLogEntry entry) onRun = _runUnhandled,
    io.Process Function(FakeCommandLogEntry entry) onStart = _startUnhandled,
  }) {
    return SkiaGoldClient.forTesting(
      fixture.workDirectory,
      dimensions: dimensions,
      engineRoot: Engine.fromSrcPath(fixture.engineSrcDir.path),
      httpClient: fixture.httpClient,
      processManager: FakeProcessManager(onRun: onRun, onStart: onStart),
      verbose: verbose,
      stderr: fixture.outputSink,
      environment: environment,
      prefix: prefix,
      goldctlTimeoutPolicy: goldctlTimeoutPolicy,
    );
  }

  /// Creates a `temp/auth_opt.json` file in the working directory.
  ///
  /// This simulates what the goldctl tool does when it runs.
  void createAuthOptDotJson(String workDirectory) {
    final authOptDotJson = io.File(p.join(workDirectory, 'temp', 'auth_opt.json'));
    authOptDotJson.createSync(recursive: true);
    authOptDotJson.writeAsStringSync('{"GSUtil": false}');
  }

  test('fails if GOLDCTL is not set', () async {
    final fixture = _TestFixture();
    try {
      final SkiaGoldClient client = createClient(fixture, environment: localEnv);
      try {
        await client.auth();
        fail('auth should fail if GOLDCTL is not set');
      } on StateError catch (error) {
        expect('$error', contains('GOLDCTL is not set'));
      }
    } finally {
      fixture.dispose();
    }
  });

  test('prints a warning and skips when the git branch is not master or main', () async {
    final fixture = _TestFixture();
    try {
      final SkiaGoldClient client = createClient(
        fixture,
        environment: {...presubmitEnv, 'GIT_BRANCH': 'merge-queue-foo'},
        onRun: (FakeCommandLogEntry entry) {
          expect(entry.command, <String>[
            'python tools/goldctl.py',
            'auth',
            '--work-dir',
            p.join(fixture.workDirectory.path, 'temp'),
            '--luci',
          ]);
          createAuthOptDotJson(fixture.workDirectory.path);
          return io.ProcessResult(0, 0, '', '');
        },
      );

      // In case we change our mind, auth is still expected to work.
      await client.auth();

      expect(
        fixture.outputSink.toString(),
        stringContainsInOrder([
          'Current git branch',
          'merge-queue-foo',
          'is not "main" or "master"',
        ]),
      );
    } finally {
      fixture.dispose();
    }
  });

  test('always a success when the git branch is not master or main', () async {
    final fixture = _TestFixture();
    try {
      final SkiaGoldClient client = createClient(
        fixture,
        environment: {...presubmitEnv, 'GIT_BRANCH': 'merge-queue-foo'},
        onRun: (FakeCommandLogEntry entry) {
          expect(entry.command, <String>[
            'python tools/goldctl.py',
            'auth',
            '--work-dir',
            p.join(fixture.workDirectory.path, 'temp'),
            '--luci',
          ]);
          createAuthOptDotJson(fixture.workDirectory.path);
          return io.ProcessResult(0, 0, '', '');
        },
      );

      // In case we change our mind, auth is still expected to work.
      await client.auth();

      // Always completes OK.
      await client.addImg(
        'test-name.foo',
        io.File(p.join(fixture.workDirectory.path, 'temp', 'golden.png')),
        screenshotSize: 1000,
      );
    } finally {
      fixture.dispose();
    }
  });

  test('auth executes successfully', () async {
    final fixture = _TestFixture();
    try {
      final SkiaGoldClient client = createClient(
        fixture,
        environment: presubmitEnv,
        onRun: (FakeCommandLogEntry entry) {
          expect(entry.command, <String>[
            'python tools/goldctl.py',
            'auth',
            '--work-dir',
            p.join(fixture.workDirectory.path, 'temp'),
            '--luci',
          ]);
          createAuthOptDotJson(fixture.workDirectory.path);
          return io.ProcessResult(0, 0, '', '');
        },
      );
      await client.auth();
    } finally {
      fixture.dispose();
    }
  });

  test('auth is only invoked once per instance', () async {
    final fixture = _TestFixture();
    try {
      var callsToGoldctl = 0;
      final SkiaGoldClient client = createClient(
        fixture,
        environment: presubmitEnv,
        onRun: (FakeCommandLogEntry entry) {
          callsToGoldctl++;
          expect(entry.command, <String>[
            'python tools/goldctl.py',
            'auth',
            '--work-dir',
            p.join(fixture.workDirectory.path, 'temp'),
            '--luci',
          ]);
          createAuthOptDotJson(fixture.workDirectory.path);
          return io.ProcessResult(0, 0, '', '');
        },
      );

      await client.auth();
      await client.auth();
      expect(callsToGoldctl, 1);
    } finally {
      fixture.dispose();
    }
  });

  test('auth executes successfully with verbose logging', () async {
    final fixture = _TestFixture();
    try {
      final SkiaGoldClient client = createClient(
        fixture,
        environment: presubmitEnv,
        verbose: true,
        onRun: (FakeCommandLogEntry entry) {
          expect(entry.command, <String>[
            'python tools/goldctl.py',
            'auth',
            '--verbose',
            '--work-dir',
            p.join(fixture.workDirectory.path, 'temp'),
            '--luci',
          ]);
          return io.ProcessResult(0, 0, 'stdout', 'stderr');
        },
      );

      await client.auth();
      expect(fixture.outputSink.toString(), contains('stdout:\nstdout'));
      expect(fixture.outputSink.toString(), contains('stderr:\nstderr'));
    } finally {
      fixture.dispose();
    }
  });

  test('auth fails', () async {
    final fixture = _TestFixture();
    try {
      final SkiaGoldClient client = createClient(
        fixture,
        environment: presubmitEnv,
        onRun: (FakeCommandLogEntry entry) {
          return io.ProcessResult(1, 0, 'stdout-text', 'stderr-text');
        },
      );

      try {
        await client.auth();
      } on SkiaGoldProcessError catch (error) {
        expect(error.command, contains('auth'));
        expect(error.stdout, 'stdout-text');
        expect(error.stderr, 'stderr-text');
        expect(error.message, contains('Skia Gold authorization failed'));
      }
    } finally {
      fixture.dispose();
    }
  });

  test('addImg [pre-submit] executes successfully', () async {
    final fixture = _TestFixture();
    try {
      final SkiaGoldClient client = createClient(
        fixture,
        environment: presubmitEnv,
        onRun: (FakeCommandLogEntry entry) {
          if (entry.command case ['git', ...]) {
            return io.ProcessResult(0, 0, mockCommitHash, '');
          }
          if (entry.command case ['python tools/goldctl.py', 'imgtest', 'init', ...]) {
            return io.ProcessResult(0, 0, '', '');
          }
          expect(entry.command, <String>[
            'python tools/goldctl.py',
            'imgtest',
            'add',
            '--work-dir',
            p.join(fixture.workDirectory.path, 'temp'),
            '--test-name',
            'test-name',
            '--png-file',
            p.join(fixture.workDirectory.path, 'temp', 'golden.png'),
            '--add-test-optional-key',
            'image_matching_algorithm:fuzzy',
            '--add-test-optional-key',
            'fuzzy_max_different_pixels:10',
            '--add-test-optional-key',
            'fuzzy_pixel_delta_threshold:0',
          ]);
          return io.ProcessResult(0, 0, '', '');
        },
      );

      await client.addImg(
        'test-name.foo',
        io.File(p.join(fixture.workDirectory.path, 'temp', 'golden.png')),
        screenshotSize: 1000,
      );
    } finally {
      fixture.dispose();
    }
  });

  test('addImg uses prefix, if specified', () async {
    final fixture = _TestFixture();
    try {
      final SkiaGoldClient client = createClient(
        fixture,
        environment: presubmitEnv,
        prefix: 'engine.',
        onRun: (FakeCommandLogEntry entry) {
          if (entry.command case ['git', ...]) {
            return io.ProcessResult(0, 0, mockCommitHash, '');
          }
          if (entry.command case ['python tools/goldctl.py', 'imgtest', 'init', ...]) {
            return io.ProcessResult(0, 0, '', '');
          }
          expect(entry.command, <String>[
            'python tools/goldctl.py',
            'imgtest',
            'add',
            '--work-dir',
            p.join(fixture.workDirectory.path, 'temp'),
            '--test-name',
            'engine.test-name',
            '--png-file',
            p.join(fixture.workDirectory.path, 'temp', 'golden.png'),
            '--add-test-optional-key',
            'image_matching_algorithm:fuzzy',
            '--add-test-optional-key',
            'fuzzy_max_different_pixels:10',
            '--add-test-optional-key',
            'fuzzy_pixel_delta_threshold:0',
          ]);
          return io.ProcessResult(0, 0, '', '');
        },
      );

      await client.addImg(
        'test-name.foo',
        io.File(p.join(fixture.workDirectory.path, 'temp', 'golden.png')),
        screenshotSize: 1000,
      );
    } finally {
      fixture.dispose();
    }
  });

  test('addImg [pre-submit] executes successfully with a release version', () async {
    // Adds a suffix of "_Release_3_21" to the test name.
    final fixture = _TestFixture(
      // Creates a file called "engine/src/fluter/.engine-release.version" with the contents "3.21".
      engineVersion: ReleaseVersion(major: 3, minor: 21),
    );
    try {
      final SkiaGoldClient client = createClient(
        fixture,
        environment: presubmitEnv,
        onRun: (FakeCommandLogEntry entry) {
          if (entry.command case ['git', ...]) {
            return io.ProcessResult(0, 0, mockCommitHash, '');
          }
          if (entry.command case ['python tools/goldctl.py', 'imgtest', 'init', ...]) {
            return io.ProcessResult(0, 0, '', '');
          }
          expect(entry.command, <String>[
            'python tools/goldctl.py',
            'imgtest',
            'add',
            '--work-dir',
            p.join(fixture.workDirectory.path, 'temp'),
            '--test-name',
            // This is the significant change.
            'test-name_Release_3_21',
            '--png-file',
            p.join(fixture.workDirectory.path, 'temp', 'golden.png'),
            '--add-test-optional-key',
            'image_matching_algorithm:fuzzy',
            '--add-test-optional-key',
            'fuzzy_max_different_pixels:10',
            '--add-test-optional-key',
            'fuzzy_pixel_delta_threshold:0',
          ]);
          return io.ProcessResult(0, 0, '', '');
        },
      );

      await client.addImg(
        'test-name.foo',
        io.File(p.join(fixture.workDirectory.path, 'temp', 'golden.png')),
        screenshotSize: 1000,
      );
    } finally {
      fixture.dispose();
    }
  });

  test('addImg [pre-submit] executes successfully with verbose logging', () async {
    final fixture = _TestFixture();
    try {
      final SkiaGoldClient client = createClient(
        fixture,
        environment: presubmitEnv,
        verbose: true,
        onRun: (FakeCommandLogEntry entry) {
          if (entry.command case ['git', ...]) {
            return io.ProcessResult(0, 0, mockCommitHash, '');
          }
          if (entry.command case ['python tools/goldctl.py', 'imgtest', 'init', ...]) {
            return io.ProcessResult(0, 0, '', '');
          }
          expect(entry.command, <String>[
            'python tools/goldctl.py',
            'imgtest',
            'add',
            '--verbose',
            '--work-dir',
            p.join(fixture.workDirectory.path, 'temp'),
            '--test-name',
            'test-name',
            '--png-file',
            p.join(fixture.workDirectory.path, 'temp', 'golden.png'),
            '--add-test-optional-key',
            'image_matching_algorithm:fuzzy',
            '--add-test-optional-key',
            'fuzzy_max_different_pixels:10',
            '--add-test-optional-key',
            'fuzzy_pixel_delta_threshold:0',
          ]);
          return io.ProcessResult(0, 0, 'stdout', 'stderr');
        },
      );

      await client.addImg(
        'test-name.foo',
        io.File(p.join(fixture.workDirectory.path, 'temp', 'golden.png')),
        screenshotSize: 1000,
      );

      expect(fixture.outputSink.toString(), contains('stdout:\nstdout'));
      expect(fixture.outputSink.toString(), contains('stderr:\nstderr'));
    } finally {
      fixture.dispose();
    }
  });

  // A success case (exit code 0) with a message of "Untriaged" is OK.
  test('addImg [pre-submit] succeeds but has an untriaged image', () async {
    final fixture = _TestFixture();
    try {
      final SkiaGoldClient client = createClient(
        fixture,
        environment: presubmitEnv,
        onRun: (FakeCommandLogEntry entry) {
          if (entry.command case ['git', ...]) {
            return io.ProcessResult(0, 0, mockCommitHash, '');
          }
          if (entry.command case ['python tools/goldctl.py', 'imgtest', 'init', ...]) {
            return io.ProcessResult(0, 0, '', '');
          }
          expect(entry.command, <String>[
            'python tools/goldctl.py',
            'imgtest',
            'add',
            '--work-dir',
            p.join(fixture.workDirectory.path, 'temp'),
            '--test-name',
            'test-name',
            '--png-file',
            p.join(fixture.workDirectory.path, 'temp', 'golden.png'),
            '--add-test-optional-key',
            'image_matching_algorithm:fuzzy',
            '--add-test-optional-key',
            'fuzzy_max_different_pixels:10',
            '--add-test-optional-key',
            'fuzzy_pixel_delta_threshold:0',
          ]);
          // Intentionally returning a non-zero exit code.
          return io.ProcessResult(0, 1, 'Untriaged', '');
        },
      );

      await client.addImg(
        'test-name.foo',
        io.File(p.join(fixture.workDirectory.path, 'temp', 'golden.png')),
        screenshotSize: 1000,
      );

      // Expect a stderr log message.
      final log = fixture.outputSink.toString();
      expect(log, contains('Untriaged image detected'));
    } finally {
      fixture.dispose();
    }
  });

  test('addImg [pre-submit] fails due to an unexpected error', () async {
    final fixture = _TestFixture();
    try {
      final SkiaGoldClient client = createClient(
        fixture,
        environment: presubmitEnv,
        onRun: (FakeCommandLogEntry entry) {
          if (entry.command case ['git', ...]) {
            return io.ProcessResult(0, 0, mockCommitHash, '');
          }
          if (entry.command case ['python tools/goldctl.py', 'imgtest', 'init', ...]) {
            return io.ProcessResult(0, 0, '', '');
          }
          return io.ProcessResult(1, 0, 'stdout-text', 'stderr-text');
        },
      );

      try {
        await client.addImg(
          'test-name.foo',
          io.File(p.join(fixture.workDirectory.path, 'temp', 'golden.png')),
          screenshotSize: 1000,
        );
      } on SkiaGoldProcessError catch (error) {
        expect(error.message, contains('Skia Gold image test failed.'));
        expect(error.stdout, 'stdout-text');
        expect(error.stderr, 'stderr-text');
        expect(error.command, contains('imgtest add'));
      }
    } finally {
      fixture.dispose();
    }
  });

  test('addImg [pre-submit] reads the tryjob ID from a LogDog prefix with a suffix', () async {
    final fixture = _TestFixture();
    try {
      List<String>? initCommand;
      final SkiaGoldClient client = createClient(
        fixture,
        environment: {
          ...presubmitEnv,
          'LOGDOG_STREAM_PREFIX':
              'buildbucket/cr-buildbucket/1234567890/eb4bcd82f92d0185bef62ae80ef74f95',
        },
        onRun: (FakeCommandLogEntry entry) {
          if (entry.command case ['git', ...]) {
            return io.ProcessResult(0, 0, mockCommitHash, '');
          }
          if (entry.command case ['python tools/goldctl.py', 'imgtest', 'init', ...]) {
            initCommand = entry.command;
          }
          return io.ProcessResult(0, 0, '', '');
        },
      );

      await client.addImg(
        'test-name.foo',
        io.File(p.join(fixture.workDirectory.path, 'temp', 'golden.png')),
        screenshotSize: 1000,
      );

      final List<String> ciArguments = initCommand!.sublist(initCommand!.indexOf('--changelist'));
      expect(ciArguments, <String>[
        '--changelist',
        'flutter',
        '--cis',
        'buildbucket',
        '--jobid',
        '1234567890',
      ]);
    } finally {
      fixture.dispose();
    }
  });

  test('addImg [pre-submit] fails if the LogDog prefix has no Buildbucket build ID', () async {
    final fixture = _TestFixture();
    try {
      final SkiaGoldClient client = createClient(
        fixture,
        environment: {
          ...presubmitEnv,
          'LOGDOG_STREAM_PREFIX': 'buildbucket/cr-buildbucket/eb4bcd82f92d0185bef62ae80ef74f95',
        },
        onRun: (FakeCommandLogEntry entry) {
          if (entry.command case ['git', ...]) {
            return io.ProcessResult(0, 0, mockCommitHash, '');
          }
          fail('goldctl should not run without a Buildbucket build ID');
        },
      );

      await expectLater(
        client.addImg(
          'test-name.foo',
          io.File(p.join(fixture.workDirectory.path, 'temp', 'golden.png')),
          screenshotSize: 1000,
        ),
        throwsA(
          isA<StateError>().having(
            (StateError error) => error.message,
            'message',
            contains('Could not find the Buildbucket build ID'),
          ),
        ),
      );
    } finally {
      fixture.dispose();
    }
  });

  test('addImg [post-submit] executes successfully', () async {
    final fixture = _TestFixture();
    try {
      final SkiaGoldClient client = createClient(
        fixture,
        environment: postsubmitEnv,
        onRun: (FakeCommandLogEntry entry) {
          if (entry.command case ['git', ...]) {
            return io.ProcessResult(0, 0, mockCommitHash, '');
          }
          if (entry.command case ['python tools/goldctl.py', 'imgtest', 'init', ...]) {
            return io.ProcessResult(0, 0, '', '');
          }
          expect(entry.command, <String>[
            'python tools/goldctl.py',
            'imgtest',
            'add',
            '--work-dir',
            p.join(fixture.workDirectory.path, 'temp'),
            '--test-name',
            'test-name',
            '--png-file',
            p.join(fixture.workDirectory.path, 'temp', 'golden.png'),
            '--passfail',
            '--add-test-optional-key',
            'image_matching_algorithm:fuzzy',
            '--add-test-optional-key',
            'fuzzy_max_different_pixels:10',
            '--add-test-optional-key',
            'fuzzy_pixel_delta_threshold:0',
          ]);
          return io.ProcessResult(0, 0, '', '');
        },
      );

      await client.addImg(
        'test-name.foo',
        io.File(p.join(fixture.workDirectory.path, 'temp', 'golden.png')),
        screenshotSize: 1000,
      );
    } finally {
      fixture.dispose();
    }
  });

  test('addImg [post-submit] executes successfully with verbose logging', () async {
    final fixture = _TestFixture();
    try {
      final SkiaGoldClient client = createClient(
        fixture,
        environment: postsubmitEnv,
        verbose: true,
        onRun: (FakeCommandLogEntry entry) {
          if (entry.command case ['git', ...]) {
            return io.ProcessResult(0, 0, mockCommitHash, '');
          }
          if (entry.command case ['python tools/goldctl.py', 'imgtest', 'init', ...]) {
            return io.ProcessResult(0, 0, '', '');
          }
          expect(entry.command, <String>[
            'python tools/goldctl.py',
            'imgtest',
            'add',
            '--verbose',
            '--work-dir',
            p.join(fixture.workDirectory.path, 'temp'),
            '--test-name',
            'test-name',
            '--png-file',
            p.join(fixture.workDirectory.path, 'temp', 'golden.png'),
            '--passfail',
            '--add-test-optional-key',
            'image_matching_algorithm:fuzzy',
            '--add-test-optional-key',
            'fuzzy_max_different_pixels:10',
            '--add-test-optional-key',
            'fuzzy_pixel_delta_threshold:0',
          ]);
          return io.ProcessResult(0, 0, 'stdout', 'stderr');
        },
      );

      await client.addImg(
        'test-name.foo',
        io.File(p.join(fixture.workDirectory.path, 'temp', 'golden.png')),
        screenshotSize: 1000,
      );

      expect(fixture.outputSink.toString(), contains('stdout:\nstdout'));
      expect(fixture.outputSink.toString(), contains('stderr:\nstderr'));
    } finally {
      fixture.dispose();
    }
  });

  test('addImg [post-submit] fails due to an unapproved image', () async {
    final fixture = _TestFixture();
    try {
      final SkiaGoldClient client = createClient(
        fixture,
        environment: postsubmitEnv,
        onRun: (FakeCommandLogEntry entry) {
          if (entry.command case ['git', ...]) {
            return io.ProcessResult(0, 0, mockCommitHash, '');
          }
          if (entry.command case ['python tools/goldctl.py', 'imgtest', 'init', ...]) {
            return io.ProcessResult(0, 0, '', '');
          }
          return io.ProcessResult(1, 0, 'stdout-text', 'stderr-text');
        },
      );

      try {
        await client.addImg(
          'test-name.foo',
          io.File(p.join(fixture.workDirectory.path, 'temp', 'golden.png')),
          screenshotSize: 1000,
        );
      } on SkiaGoldProcessError catch (error) {
        expect(error.message, contains('Skia Gold image test failed.'));
        expect(error.stdout, 'stdout-text');
        expect(error.stderr, 'stderr-text');
        expect(error.command, contains('imgtest add'));
      }
    } finally {
      fixture.dispose();
    }
  });

  group('with goldctlTimeoutPolicy', () {
    const GoldctlTimeoutPolicy timeoutPolicy = (
      timeout: Duration(milliseconds: 50),
      maxAttempts: 2,
    );

    io.ProcessResult runGit(FakeCommandLogEntry entry) {
      if (entry.command case ['git', ...]) {
        return io.ProcessResult(0, 0, mockCommitHash, '');
      }
      return _runUnhandled(entry);
    }

    test('addImg [post-submit] kills and retries goldctl when it times out', () async {
      final fixture = _TestFixture();
      try {
        final hangingProcess = _HangingProcess();
        var imgtestAddCount = 0;
        final SkiaGoldClient client = createClient(
          fixture,
          environment: postsubmitEnv,
          goldctlTimeoutPolicy: timeoutPolicy,
          onRun: runGit,
          onStart: (FakeCommandLogEntry entry) {
            if (entry.command case ['python tools/goldctl.py', 'imgtest', 'init', ...]) {
              return FakeProcess();
            }
            if (entry.command case ['python tools/goldctl.py', 'imgtest', 'add', ...]) {
              imgtestAddCount++;
              return imgtestAddCount == 1 ? hangingProcess : FakeProcess();
            }
            return _startUnhandled(entry);
          },
        );

        await client.addImg(
          'test-name.foo',
          io.File(p.join(fixture.workDirectory.path, 'temp', 'golden.png')),
          screenshotSize: 1000,
        );

        expect(imgtestAddCount, 2);
        expect(hangingProcess.killSignals, <io.ProcessSignal>[io.ProcessSignal.sigkill]);
        expect(
          fixture.outputSink.toString(),
          contains('goldctl did not finish within 50ms (attempt 1 of 2)'),
        );
      } finally {
        fixture.dispose();
      }
    });

    test('addImg [post-submit] fails when every goldctl attempt times out', () async {
      final fixture = _TestFixture();
      try {
        final hangingProcesses = <_HangingProcess>[];
        final SkiaGoldClient client = createClient(
          fixture,
          environment: postsubmitEnv,
          goldctlTimeoutPolicy: timeoutPolicy,
          onRun: runGit,
          onStart: (FakeCommandLogEntry entry) {
            if (entry.command case ['python tools/goldctl.py', 'imgtest', 'init', ...]) {
              return FakeProcess();
            }
            if (entry.command case ['python tools/goldctl.py', 'imgtest', 'add', ...]) {
              final process = _HangingProcess(stdout: 'stalled-stdout', stderr: 'stalled-stderr');
              hangingProcesses.add(process);
              return process;
            }
            return _startUnhandled(entry);
          },
        );

        await expectLater(
          client.addImg(
            'test-name.foo',
            io.File(p.join(fixture.workDirectory.path, 'temp', 'golden.png')),
            screenshotSize: 1000,
          ),
          throwsA(
            isA<SkiaGoldProcessError>()
                .having(
                  (e) => e.message,
                  'message',
                  contains('goldctl did not finish within 50ms in any of 2 attempts'),
                )
                .having((e) => e.stdout, 'stdout', 'stalled-stdout')
                .having((e) => e.stderr, 'stderr', 'stalled-stderr')
                .having(
                  (e) => e.command,
                  'command',
                  containsAllInOrder(<String>['imgtest', 'add']),
                ),
          ),
        );
        expect(hangingProcesses, hasLength(2));
        for (final process in hangingProcesses) {
          expect(process.killSignals, <io.ProcessSignal>[io.ProcessSignal.sigkill]);
        }
      } finally {
        fixture.dispose();
      }
    });

    test('addImg [post-submit] does not retry when goldctl fails', () async {
      final fixture = _TestFixture();
      try {
        var imgtestAddCount = 0;
        final SkiaGoldClient client = createClient(
          fixture,
          environment: postsubmitEnv,
          goldctlTimeoutPolicy: timeoutPolicy,
          onRun: runGit,
          onStart: (FakeCommandLogEntry entry) {
            if (entry.command case ['python tools/goldctl.py', 'imgtest', 'init', ...]) {
              return FakeProcess();
            }
            if (entry.command case ['python tools/goldctl.py', 'imgtest', 'add', ...]) {
              imgtestAddCount++;
              return FakeProcess(exitCode: 1, stdout: 'stdout-text', stderr: 'stderr-text');
            }
            return _startUnhandled(entry);
          },
        );

        await expectLater(
          client.addImg(
            'test-name.foo',
            io.File(p.join(fixture.workDirectory.path, 'temp', 'golden.png')),
            screenshotSize: 1000,
          ),
          throwsA(
            isA<SkiaGoldProcessError>()
                .having((e) => e.stdout, 'stdout', 'stdout-text')
                .having((e) => e.stderr, 'stderr', 'stderr-text'),
          ),
        );
        expect(imgtestAddCount, 1);
      } finally {
        fixture.dispose();
      }
    });

    test(
      'addImg [post-submit] tolerates truncated UTF-8 when a timed-out process is killed',
      () async {
        final fixture = _TestFixture();
        try {
          final hangingProcesses = <_HangingProcess>[];
          final SkiaGoldClient client = createClient(
            fixture,
            environment: postsubmitEnv,
            goldctlTimeoutPolicy: timeoutPolicy,
            onRun: runGit,
            onStart: (FakeCommandLogEntry entry) {
              if (entry.command case ['python tools/goldctl.py', 'imgtest', 'init', ...]) {
                return FakeProcess();
              }
              if (entry.command case ['python tools/goldctl.py', 'imgtest', 'add', ...]) {
                final process = _HangingProcess.withBytes(
                  stdout: <int>[...utf8.encode('partial-out'), 0xE2, 0x82],
                  stderr: <int>[...utf8.encode('partial-err'), 0xF0, 0x9F],
                );
                hangingProcesses.add(process);
                return process;
              }
              return _startUnhandled(entry);
            },
          );

          await expectLater(
            client.addImg(
              'test-name.foo',
              io.File(p.join(fixture.workDirectory.path, 'temp', 'golden.png')),
              screenshotSize: 1000,
            ),
            throwsA(
              isA<SkiaGoldProcessError>()
                  .having((e) => e.stdout, 'stdout', 'partial-out\uFFFD')
                  .having((e) => e.stderr, 'stderr', 'partial-err\uFFFD'),
            ),
          );
          expect(hangingProcesses, hasLength(2));
        } finally {
          fixture.dispose();
        }
      },
    );

    test(
      'addImg [post-submit] does not hang when killed process leaves stdout/stderr pipes open',
      () async {
        final fixture = _TestFixture();
        try {
          final hangingProcess = _HangingProcess.withUnclosedPipes(
            stdout: 'grandchild-stdout',
            stderr: 'grandchild-stderr',
          );
          var imgtestAddCount = 0;
          final SkiaGoldClient client = createClient(
            fixture,
            environment: postsubmitEnv,
            goldctlTimeoutPolicy: timeoutPolicy,
            onRun: runGit,
            onStart: (FakeCommandLogEntry entry) {
              if (entry.command case ['python tools/goldctl.py', 'imgtest', 'init', ...]) {
                return FakeProcess();
              }
              if (entry.command case ['python tools/goldctl.py', 'imgtest', 'add', ...]) {
                imgtestAddCount++;
                return imgtestAddCount == 1 ? hangingProcess : FakeProcess();
              }
              return _startUnhandled(entry);
            },
          );

          await client.addImg(
            'test-name.foo',
            io.File(p.join(fixture.workDirectory.path, 'temp', 'golden.png')),
            screenshotSize: 1000,
          );

          expect(imgtestAddCount, 2);
          expect(hangingProcess.killSignals, <io.ProcessSignal>[io.ProcessSignal.sigkill]);
          expect(hangingProcess.stdoutCancelled, isTrue);
          expect(hangingProcess.stderrCancelled, isTrue);
        } finally {
          fixture.dispose();
        }
      },
    );

    test(
      'addImg [post-submit] does not hang when exited process leaves stdout/stderr pipes open',
      () async {
        final fixture = _TestFixture();
        try {
          final exitedProcess = _UnclosedPipesProcess(
            stdout: 'exited-stdout',
            stderr: 'exited-stderr',
          );
          var imgtestAddCount = 0;
          final SkiaGoldClient client = createClient(
            fixture,
            environment: postsubmitEnv,
            verbose: true,
            goldctlTimeoutPolicy: timeoutPolicy,
            onRun: runGit,
            onStart: (FakeCommandLogEntry entry) {
              if (entry.command case ['python tools/goldctl.py', 'imgtest', 'init', ...]) {
                return FakeProcess();
              }
              if (entry.command case ['python tools/goldctl.py', 'imgtest', 'add', ...]) {
                imgtestAddCount++;
                return exitedProcess;
              }
              return _startUnhandled(entry);
            },
          );

          await client.addImg(
            'test-name.foo',
            io.File(p.join(fixture.workDirectory.path, 'temp', 'golden.png')),
            screenshotSize: 1000,
          );

          expect(imgtestAddCount, 1);
          expect(exitedProcess.killSignals, isEmpty);
          expect(exitedProcess.stdoutCancelled, isTrue);
          expect(exitedProcess.stderrCancelled, isTrue);
          expect(fixture.outputSink.toString(), contains('exited-stdout'));
          expect(fixture.outputSink.toString(), contains('exited-stderr'));
        } finally {
          fixture.dispose();
        }
      },
    );

    test('auth kills and retries goldctl when it times out', () async {
      final fixture = _TestFixture();
      try {
        final hangingProcess = _HangingProcess();
        var authCount = 0;
        final SkiaGoldClient client = createClient(
          fixture,
          environment: presubmitEnv,
          goldctlTimeoutPolicy: timeoutPolicy,
          onStart: (FakeCommandLogEntry entry) {
            if (entry.command case ['python tools/goldctl.py', 'auth', ...]) {
              authCount++;
              if (authCount == 1) {
                return hangingProcess;
              }
              createAuthOptDotJson(fixture.workDirectory.path);
              return FakeProcess();
            }
            return _startUnhandled(entry);
          },
        );

        await client.auth();

        expect(authCount, 2);
        expect(hangingProcess.killSignals, <io.ProcessSignal>[io.ProcessSignal.sigkill]);
        expect(
          fixture.outputSink.toString(),
          contains('goldctl did not finish within 50ms (attempt 1 of 2)'),
        );
      } finally {
        fixture.dispose();
      }
    });

    test('addImg [post-submit] kills and retries imgtest init when it times out', () async {
      final fixture = _TestFixture();
      try {
        final hangingProcess = _HangingProcess();
        var imgtestInitCount = 0;
        var imgtestAddCount = 0;
        final SkiaGoldClient client = createClient(
          fixture,
          environment: postsubmitEnv,
          goldctlTimeoutPolicy: timeoutPolicy,
          onRun: runGit,
          onStart: (FakeCommandLogEntry entry) {
            if (entry.command case ['python tools/goldctl.py', 'imgtest', 'init', ...]) {
              imgtestInitCount++;
              return imgtestInitCount == 1 ? hangingProcess : FakeProcess();
            }
            if (entry.command case ['python tools/goldctl.py', 'imgtest', 'add', ...]) {
              imgtestAddCount++;
              return FakeProcess();
            }
            return _startUnhandled(entry);
          },
        );

        await client.addImg(
          'test-name.foo',
          io.File(p.join(fixture.workDirectory.path, 'temp', 'golden.png')),
          screenshotSize: 1000,
        );

        expect(imgtestInitCount, 2);
        expect(imgtestAddCount, 1);
        expect(hangingProcess.killSignals, <io.ProcessSignal>[io.ProcessSignal.sigkill]);
      } finally {
        fixture.dispose();
      }
    });

    test('addImg [pre-submit] kills and retries goldctl when it times out', () async {
      final fixture = _TestFixture();
      try {
        final hangingProcess = _HangingProcess();
        var tryjobInitCount = 0;
        var tryjobAddCount = 0;
        final SkiaGoldClient client = createClient(
          fixture,
          environment: presubmitEnv,
          goldctlTimeoutPolicy: timeoutPolicy,
          onRun: runGit,
          onStart: (FakeCommandLogEntry entry) {
            if (entry.command case ['python tools/goldctl.py', 'imgtest', 'init', ...]) {
              tryjobInitCount++;
              return FakeProcess();
            }
            if (entry.command case ['python tools/goldctl.py', 'imgtest', 'add', ...]) {
              tryjobAddCount++;
              return tryjobAddCount == 1 ? hangingProcess : FakeProcess();
            }
            return _startUnhandled(entry);
          },
        );

        await client.addImg(
          'test-name.foo',
          io.File(p.join(fixture.workDirectory.path, 'temp', 'golden.png')),
          screenshotSize: 1000,
        );

        expect(tryjobInitCount, 1);
        expect(tryjobAddCount, 2);
        expect(hangingProcess.killSignals, <io.ProcessSignal>[io.ProcessSignal.sigkill]);
      } finally {
        fixture.dispose();
      }
    });

    test('throws AssertionError for invalid goldctlTimeoutPolicy', () {
      final fixture = _TestFixture();
      try {
        for (final invalidPolicy in <GoldctlTimeoutPolicy>[
          (timeout: Duration.zero, maxAttempts: 1),
          (timeout: const Duration(milliseconds: -1), maxAttempts: 1),
          (timeout: const Duration(milliseconds: 50), maxAttempts: 0),
          (timeout: const Duration(milliseconds: 50), maxAttempts: -1),
        ]) {
          expect(
            () => createClient(
              fixture,
              environment: postsubmitEnv,
              goldctlTimeoutPolicy: invalidPolicy,
            ),
            throwsA(isA<AssertionError>()),
          );
        }
      } finally {
        fixture.dispose();
      }
    });
  });

  test('getExpectationsForTest returns the latest positive digest', () async {
    final fixture = _TestFixture();
    try {
      final SkiaGoldClient client = createClient(
        fixture,
        environment: presubmitEnv,
        onRun: (FakeCommandLogEntry entry) {
          expect(entry.command, <String>[
            'python tools/goldctl.py',
            'imgtest',
            'get',
            '--work-dir',
            p.join(fixture.workDirectory.path, 'temp'),
            '--test-name',
            'test-name',
          ]);
          return io.ProcessResult(0, 0, '{"digest":"digest"}', '');
        },
      );

      final String hash = client.getTraceID('test-name');
      fixture.httpClient.setJsonResponse(
        Uri.parse('https://flutter-gold.skia.org/json/v2/latestpositivedigest/$hash'),
        <String, Object?>{'digest': 'digest'},
      );

      final String? digest = await client.getExpectationForTest('test-name');
      expect(digest, 'digest');
    } finally {
      fixture.dispose();
    }
  });

  test('getExpectationForTest returns null when test expectation is not found (404)', () async {
    final fixture = _TestFixture();
    try {
      final SkiaGoldClient client = createClient(fixture, environment: presubmitEnv);

      final String hash = client.getTraceID('nonexistent-test');
      fixture.httpClient.setNotFoundResponse(
        Uri.parse('https://flutter-gold.skia.org/json/v2/latestpositivedigest/$hash'),
      );

      final String? digest = await client.getExpectationForTest('nonexistent-test');
      expect(digest, isNull);
    } finally {
      fixture.dispose();
    }
  });

  test('getExpectationForTest throws HttpException on non-200 error', () async {
    final fixture = _TestFixture();
    try {
      final SkiaGoldClient client = createClient(fixture, environment: presubmitEnv);

      final String hash = client.getTraceID('error-test');
      fixture.httpClient.setErrorResponse(
        Uri.parse('https://flutter-gold.skia.org/json/v2/latestpositivedigest/$hash'),
        500,
      );

      expect(() => client.getExpectationForTest('error-test'), throwsA(isA<io.HttpException>()));
    } finally {
      fixture.dispose();
    }
  });

  test('getImageBytes returns raw image bytes from Skia Gold', () async {
    final fixture = _TestFixture();
    try {
      final SkiaGoldClient client = createClient(fixture, environment: presubmitEnv);

      final expectedBytes = Uint8List.fromList([1, 2, 3, 4, 5]);
      fixture.httpClient.setBytesResponse(
        Uri.parse('https://flutter-gold.skia.org/img/images/test_digest.png'),
        expectedBytes,
      );

      final List<int> bytes = await client.getImageBytes('test_digest');
      expect(bytes, expectedBytes);
    } finally {
      fixture.dispose();
    }
  });

  test('getImageBytes throws HttpException on non-200 error', () async {
    final fixture = _TestFixture();
    try {
      final SkiaGoldClient client = createClient(fixture, environment: presubmitEnv);

      fixture.httpClient.setErrorResponse(
        Uri.parse('https://flutter-gold.skia.org/img/images/error_digest.png'),
        500,
      );

      expect(() => client.getImageBytes('error_digest'), throwsA(isA<io.HttpException>()));
    } finally {
      fixture.dispose();
    }
  });
}

final class _TestFixture {
  _TestFixture({ReleaseVersion? engineVersion}) {
    workDirectory = rootDirectory.createTempSync('working');

    // Create the engine/src directory.
    engineSrcDir = io.Directory(p.join(rootDirectory.path, 'engine', 'src'));
    engineSrcDir.createSync(recursive: true);

    // Create a .engine-release.version file in the engine root.
    final flutterDir = io.Directory(p.join(engineSrcDir.path, 'flutter'));
    flutterDir.createSync(recursive: true);

    final String version = engineVersion?.toString() ?? 'none';
    io.File(p.join(flutterDir.path, '.engine-release.version')).writeAsStringSync(version);
  }

  final io.Directory rootDirectory = io.Directory.systemTemp.createTempSync(
    'skia_gold_client_test',
  );
  late final io.Directory workDirectory;
  late final io.Directory engineSrcDir;

  final _FakeHttpClient httpClient = _FakeHttpClient();
  final StringSink outputSink = StringBuffer();

  void dispose() {
    rootDirectory.deleteSync(recursive: true);
  }
}

io.ProcessResult _runUnhandled(FakeCommandLogEntry entry) {
  throw UnimplementedError('Unhandled run: ${entry.command.join(' ')}');
}

io.Process _startUnhandled(FakeCommandLogEntry entry) {
  throw UnimplementedError('Unhandled start: ${entry.command.join(' ')}');
}

/// A fake [io.Process] that never exits until it is killed.
final class _HangingProcess implements io.Process {
  _HangingProcess({String stdout = '', String stderr = ''})
    : this.withBytes(
        stdout: io.systemEncoding.encode(stdout),
        stderr: io.systemEncoding.encode(stderr),
      );

  _HangingProcess.withBytes({
    required List<int> stdout,
    required List<int> stderr,
    bool closeStreamsOnKill = true,
  }) : _closeStreamsOnKill = closeStreamsOnKill {
    _stdout.add(stdout);
    _stderr.add(stderr);
  }

  _HangingProcess.withUnclosedPipes({required String stdout, required String stderr})
    : this.withBytes(
        stdout: io.systemEncoding.encode(stdout),
        stderr: io.systemEncoding.encode(stderr),
        closeStreamsOnKill: false,
      );

  final bool _closeStreamsOnKill;
  final Completer<int> _exitCode = Completer<int>();
  late final StreamController<List<int>> _stdout = StreamController<List<int>>(
    onCancel: () {
      stdoutCancelled = true;
    },
  );
  late final StreamController<List<int>> _stderr = StreamController<List<int>>(
    onCancel: () {
      stderrCancelled = true;
    },
  );

  /// The signals passed to [kill], in order.
  final List<io.ProcessSignal> killSignals = <io.ProcessSignal>[];

  /// Whether the [stdout] stream subscription was cancelled.
  bool stdoutCancelled = false;

  /// Whether the [stderr] stream subscription was cancelled.
  bool stderrCancelled = false;

  @override
  Future<int> get exitCode => _exitCode.future;

  @override
  bool kill([io.ProcessSignal signal = io.ProcessSignal.sigterm]) {
    killSignals.add(signal);
    if (!_exitCode.isCompleted) {
      if (_closeStreamsOnKill) {
        _stdout.close();
        _stderr.close();
      }
      _exitCode.complete(-9);
    }
    return true;
  }

  @override
  int get pid => 0;

  @override
  Stream<List<int>> get stdout => _stdout.stream;

  @override
  Stream<List<int>> get stderr => _stderr.stream;

  @override
  io.IOSink get stdin => throw UnimplementedError();
}

/// A fake [io.Process] that exits immediately while leaving stdout/stderr open.
final class _UnclosedPipesProcess implements io.Process {
  _UnclosedPipesProcess({required String stdout, required String stderr}) {
    _stdout.add(io.systemEncoding.encode(stdout));
    _stderr.add(io.systemEncoding.encode(stderr));
  }

  late final StreamController<List<int>> _stdout = StreamController<List<int>>(
    onCancel: () {
      stdoutCancelled = true;
    },
  );
  late final StreamController<List<int>> _stderr = StreamController<List<int>>(
    onCancel: () {
      stderrCancelled = true;
    },
  );

  /// The signals passed to [kill], in order.
  final List<io.ProcessSignal> killSignals = <io.ProcessSignal>[];

  /// Whether the [stdout] stream subscription was cancelled.
  bool stdoutCancelled = false;

  /// Whether the [stderr] stream subscription was cancelled.
  bool stderrCancelled = false;

  @override
  Future<int> get exitCode => Future<int>.value(0);

  @override
  bool kill([io.ProcessSignal signal = io.ProcessSignal.sigterm]) {
    killSignals.add(signal);
    return false;
  }

  @override
  int get pid => 0;

  @override
  Stream<List<int>> get stdout => _stdout.stream;

  @override
  Stream<List<int>> get stderr => _stderr.stream;

  @override
  io.IOSink get stdin => throw UnimplementedError();
}

/// An  in-memory fake of [io.HttpClient] that allows [getUrl] to be mocked.
///
/// This class is used to simulate a response from the server.
///
/// Any other methods called on this class will throw a [NoSuchMethodError].
final class _FakeHttpClient implements io.HttpClient {
  final Map<Uri, Object?> _expectedResponses = <Uri, Object?>{};

  /// Sets an expected response for the given [request] to [jsonEncodableValue].
  ///
  /// This method is used to simulate a response from the server.
  void setJsonResponse(Uri request, Object? jsonEncodableValue) {
    _expectedResponses[request] = jsonEncodableValue;
  }

  /// Sets an expected response for the given [request] to [bytes].
  void setBytesResponse(Uri request, Uint8List bytes) {
    _expectedResponses[request] = bytes;
  }

  /// Sets an expected 404 Not Found response for the given [request].
  void setNotFoundResponse(Uri request) {
    _expectedResponses[request] = 404;
  }

  /// Sets an expected error response with the given [statusCode] for [request].
  void setErrorResponse(Uri request, int statusCode) {
    _expectedResponses[request] = statusCode;
  }

  @override
  Future<io.HttpClientRequest> getUrl(Uri url) async {
    final Object? response = _expectedResponses[url];
    if (response == null) {
      throw StateError('No request expected for $url');
    }
    if (response is int) {
      return _FakeHttpClientRequest._(_FakeHttpClientResponse(Uint8List(0), statusCode: response));
    }
    if (response is Uint8List) {
      return _FakeHttpClientRequest.withBytes(response);
    }
    return _FakeHttpClientRequest.withJsonResponse(response);
  }

  @override
  Object? noSuchMethod(Invocation invocation) {
    return super.noSuchMethod(invocation);
  }
}

final class _FakeHttpClientRequest implements io.HttpClientRequest {
  factory _FakeHttpClientRequest.withJsonResponse(Object? jsonResponse) {
    final Uint8List bytes = utf8.encoder.convert(jsonEncode(jsonResponse));
    return _FakeHttpClientRequest._(_FakeHttpClientResponse(bytes));
  }

  factory _FakeHttpClientRequest.withBytes(Uint8List bytes) {
    return _FakeHttpClientRequest._(_FakeHttpClientResponse(bytes));
  }

  _FakeHttpClientRequest._(this._response);

  final io.HttpClientResponse _response;

  @override
  Future<io.HttpClientResponse> close() async {
    return _response;
  }

  @override
  Object? noSuchMethod(Invocation invocation) {
    return super.noSuchMethod(invocation);
  }
}

final class _FakeHttpClientResponse extends Stream<List<int>> implements io.HttpClientResponse {
  _FakeHttpClientResponse(this._bytes, {this.statusCode = 200});

  final Uint8List _bytes;

  @override
  final int statusCode;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.fromIterable(<List<int>>[_bytes])
        .listen(onData, onError: onError, onDone: onDone, cancelOnError: cancelOnError);
  }

  @override
  Object? noSuchMethod(Invocation invocation) {
    return super.noSuchMethod(invocation);
  }
}
