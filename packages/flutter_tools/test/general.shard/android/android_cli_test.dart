// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/memory.dart';
import 'package:flutter_tools/src/android/android_cli.dart';
import 'package:flutter_tools/src/base/common.dart';
import 'package:flutter_tools/src/base/error_handling_io.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:test/fake.dart';

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';
import '../../src/throwing_file_system.dart';

void main() {
  late MemoryFileSystem fs;
  late BufferLogger logger;
  late FakeProcessManager processManager;
  late FakePlatform linux;
  late FakePlatform windows;

  setUp(() {
    fs = MemoryFileSystem.test();
    logger = BufferLogger.test();
    processManager = FakeProcessManager.empty();
    linux = FakePlatform();
    windows = FakePlatform(operatingSystem: 'windows', environment: <String, String>{});
  });

  test('executableName returns android on POSIX and android.exe on Windows', () {
    expect(AndroidCli.executableName(linux), 'android');
    expect(AndroidCli.executableName(FakePlatform(operatingSystem: 'macos')), 'android');
    expect(AndroidCli.executableName(windows), 'android.exe');
  });

  group('path normalization helpers', () {
    test('tryNormalizeExistingSdkRoot handles relative, dot, dotdot, and trailing slash', () {
      fs.directory('/work/sub').createSync(recursive: true);
      fs.directory('/work/sdk').createSync(recursive: true);
      fs.currentDirectory = '/work/sub';

      expect(
        AndroidCli.tryNormalizeExistingSdkRoot(fs.directory('../sdk/'), logger: logger),
        '/work/sdk',
      );
      expect(
        AndroidCli.tryNormalizeExistingSdkRoot(fs.directory('/work/./sdk/'), logger: logger),
        '/work/sdk',
      );
      expect(
        AndroidCli.tryNormalizeExistingSdkRoot(fs.directory('/work/sdk'), logger: logger),
        '/work/sdk',
      );
    });

    test('tryNormalizeExistingSdkRoot preserves OS semantics for symlink/..', () {
      fs.directory('/real/nested').createSync(recursive: true);
      fs.directory('/alias').createSync(recursive: true);
      fs.link('/alias/link').createSync('/real/nested');

      expect(
        AndroidCli.tryNormalizeExistingSdkRoot(fs.directory('/alias/link/..'), logger: logger),
        '/real',
      );
    });

    test('tryNormalizeExistingSdkRoot does not dereference benign symlink without ..', () {
      fs.directory('/private/var/sdk').createSync(recursive: true);
      fs.link('/var').createSync('/private/var');

      expect(
        AndroidCli.tryNormalizeExistingSdkRoot(fs.directory('/var/sdk'), logger: logger),
        '/var/sdk',
      );
    });

    test('tryNormalizeExistingSdkRoot returns null on unresolvable ..', () {
      fs.directory('/alias').createSync(recursive: true);
      fs.link('/alias/broken').createSync('/does/not/exist');

      expect(
        AndroidCli.tryNormalizeExistingSdkRoot(fs.directory('/alias/broken/..'), logger: logger),
        isNull,
      );
      expect(
        AndroidCli.tryNormalizeExistingSdkRoot(fs.directory('/missing/dir/..'), logger: logger),
        isNull,
      );
      expect(logger.traceText, contains('Unable to resolve Android SDK directory'));
    });

    test('normalizeSdkRootForSetup lexically normalizes nonexistent paths', () {
      fs.directory('/work/sub').createSync(recursive: true);
      fs.currentDirectory = '/work/sub';

      expect(
        AndroidCli.normalizeSdkRootForSetup(fs.directory('../new-sdk/./nested/..')),
        '/work/new-sdk',
      );
    });

    test('tryAbsoluteLauncherPath preserves final symlink and resolves parent ..', () {
      fs.directory('/real/nested/bin').createSync(recursive: true);
      fs.file('/real/android-target').createSync();
      fs.link('/real/bin-link').createSync('/real/nested/bin');
      fs.link('/real/nested/bin/android').createSync('/real/android-target');
      fs.directory('/work').createSync();
      fs.currentDirectory = '/work';

      // Relative parent with `..`: resolved while preserving final symlink basename.
      expect(
        AndroidCli.tryAbsoluteLauncherPath(fs.file('../real/nested/bin/android'), logger: logger),
        '/real/nested/bin/android',
      );
      // Symlinked parent followed by `..` resolves OS parent while keeping final basename.
      fs.link('/real/nested/android-shim').createSync('/real/android-target');
      expect(
        AndroidCli.tryAbsoluteLauncherPath(
          fs.file('/real/bin-link/../android-shim'),
          logger: logger,
        ),
        '/real/nested/android-shim',
      );
      // Direct symlink without `..`: preserved.
      fs.link('/work/android-shim').createSync('/real/android-target');
      expect(
        AndroidCli.tryAbsoluteLauncherPath(fs.file('android-shim'), logger: logger),
        '/work/android-shim',
      );
      // Unresolvable parent `..`: returns null.
      fs.link('/work/broken-dir').createSync('/nope');
      expect(
        AndroidCli.tryAbsoluteLauncherPath(fs.file('/work/broken-dir/../android'), logger: logger),
        isNull,
      );
    });
  });

  group('locateStandalone', () {
    test('returns first runnable PATH match with absolute path preserving final symlink', () {
      final File target = fs.file('/opt/android-cli/bin/android')..createSync(recursive: true);
      fs.directory('/usr/local/bin').createSync(recursive: true);
      final Link shim = fs.link('/usr/local/bin/android')..createSync(target.path);
      fs.currentDirectory = '/usr/local';
      final os = _FakeWhichOsUtils(results: <File>[fs.file('bin/android')]);

      final AndroidCli? cli = AndroidCli.locateStandalone(
        toolContext: FakeToolContext(
          fs: fs,
          logger: logger,
          os: os,
          platform: linux,
          processManager: processManager,
        ),
      );

      expect(os.queried, <String>['android']);
      expect(cli?.executablePath, shim.path);
    });

    test('skips missing, broken symlink, and non-runnable candidates', () {
      final File missing = fs.file('/missing/android');
      fs.directory('/broken').createSync();
      fs.link('/broken/android').createSync('/nowhere');
      final File nonRunnable = fs.file('/noexec/android')..createSync(recursive: true);
      final File good = fs.file('/good/android')..createSync(recursive: true);
      processManager.excludedExecutables.add(nonRunnable.path);

      final AndroidCli? cli = AndroidCli.locateStandalone(
        toolContext: FakeToolContext(
          fs: fs,
          logger: logger,
          os: _FakeWhichOsUtils(
            results: <File>[missing, fs.file('/broken/android'), nonRunnable, good],
          ),
          platform: linux,
          processManager: processManager,
        ),
      );

      expect(cli?.executablePath, good.path);
      expect(
        logger.traceText,
        contains('Skipping missing Android CLI candidate: /missing/android'),
      );
      expect(logger.traceText, contains('Skipping missing Android CLI candidate: /broken/android'));
      expect(logger.traceText, contains('Skipping non-runnable executable'));
    });

    test('skips unreadable candidate and resolveSymbolicLinksSync failures without ToolExit', () {
      fs.file('/race-broken/android').createSync(recursive: true);
      final wrappedFs = ThrowingFileSystem(
        fs,
        throwOnExists: <String>{'/unreadable/android'},
        throwOnResolveLinks: <String>{'/race-broken/android'},
      );
      final File good = wrappedFs.file('/good/android')..createSync(recursive: true);
      final os = _FakeWhichOsUtils(
        results: <File>[
          wrappedFs.file('/unreadable/android'),
          wrappedFs.file('/race-broken/android'),
          good,
        ],
      );

      final AndroidCli? cli = AndroidCli.locateStandalone(
        toolContext: FakeToolContext(
          fs: wrappedFs,
          logger: logger,
          os: os,
          platform: linux,
          processManager: processManager,
        ),
      );

      expect(cli?.executablePath, good.path);
      expect(logger.traceText, contains('Skipping unreadable Android CLI candidate'));
      expect(logger.traceText, contains('Skipping Android CLI candidate with broken symlink'));
    });

    for (final marker in const <String>[
      'source.properties',
      'package.xml',
      'bin/sdkmanager',
      'lib/sdkmanager.jar',
    ]) {
      test('POSIX skips legacy tools/android (and symlink to it) with marker $marker', () {
        final File legacy = fs.file('/sdk/tools/android')..createSync(recursive: true);
        fs.file('/sdk/tools/$marker').createSync(recursive: true);
        fs.directory('/usr/bin').createSync(recursive: true);
        fs.link('/usr/bin/android').createSync(legacy.path);
        final File good = fs.file('/opt/bin/android')..createSync(recursive: true);

        final AndroidCli? cli = AndroidCli.locateStandalone(
          toolContext: FakeToolContext(
            fs: fs,
            logger: logger,
            os: _FakeWhichOsUtils(results: <File>[legacy, fs.file('/usr/bin/android'), good]),
            platform: linux,
            processManager: processManager,
          ),
        );

        expect(cli?.executablePath, good.path);
      });
    }

    test('POSIX accepts ~/tools/android without legacy markers and ~/tools/bin/android', () {
      final File markerless = fs.file('/home/me/tools/android')..createSync(recursive: true);
      final File nested = fs.file('/home/me/tools/bin/android')..createSync(recursive: true);
      fs.file('/home/me/tools/source.properties').createSync();

      expect(
        AndroidCli.locateStandalone(
          toolContext: FakeToolContext(
            fs: fs,
            logger: logger,
            os: _FakeWhichOsUtils(results: <File>[nested]),
            platform: linux,
            processManager: processManager,
          ),
        )?.executablePath,
        nested.path,
      );

      fs.file('/home/me/tools/source.properties').deleteSync();
      expect(
        AndroidCli.locateStandalone(
          toolContext: FakeToolContext(
            fs: fs,
            logger: logger,
            os: _FakeWhichOsUtils(results: <File>[markerless]),
            platform: linux,
            processManager: processManager,
          ),
        )?.executablePath,
        markerless.path,
      );
    });

    test('Windows accepts Path matches (case-insensitive, quoted) and rejects CWD-only', () {
      final winFs = MemoryFileSystem.test(style: FileSystemStyle.windows);
      final File cwdExe = winFs.file(r'C:\repo\android.exe')..createSync(recursive: true);
      final File toolsExe = winFs.file(r'C:\My Tools\android.exe')..createSync(recursive: true);
      winFs.currentDirectory = r'C:\repo';
      final winPlatform = FakePlatform(
        operatingSystem: 'windows',
        environment: <String, String>{'Path': r';.;.\;"C:\my tools\";'},
      );

      final AndroidCli? cli = AndroidCli.locateStandalone(
        toolContext: FakeToolContext(
          fs: winFs,
          logger: logger,
          os: _FakeWhichOsUtils(results: <File>[cwdExe, toolsExe]),
          platform: winPlatform,
          processManager: processManager,
        ),
      );

      expect(cli?.executablePath, r'C:\My Tools\android.exe');
      expect(logger.traceText, contains('Skipping Android CLI candidate outside PATH'));

      // Only CWD match with `.` and empty Path entries returns null.
      final AndroidCli? rejected = AndroidCli.locateStandalone(
        toolContext: FakeToolContext(
          fs: winFs,
          logger: logger,
          os: _FakeWhichOsUtils(results: <File>[cwdExe]),
          platform: FakePlatform(
            operatingSystem: 'windows',
            environment: <String, String>{'Path': ';.;'},
          ),
          processManager: processManager,
        ),
      );
      expect(rejected, isNull);
    });

    test('returns null on ProcessException and ToolExit, but rethrows TestFailure', () {
      expect(
        AndroidCli.locateStandalone(
          toolContext: FakeToolContext(
            fs: fs,
            logger: logger,
            os: _FakeWhichOsUtils(
              onWhichAll: (_) => throw const ProcessException('which', <String>['android']),
            ),
            platform: linux,
            processManager: processManager,
          ),
        ),
        isNull,
      );
      expect(
        AndroidCli.locateStandalone(
          toolContext: FakeToolContext(
            fs: fs,
            logger: logger,
            os: _FakeWhichOsUtils(onWhichAll: (_) => throwToolExit('where not found')),
            platform: windows,
            processManager: processManager,
          ),
        ),
        isNull,
      );
      expect(
        () => AndroidCli.locateStandalone(
          toolContext: FakeToolContext(
            fs: fs,
            logger: logger,
            os: _FakeWhichOsUtils(onWhichAll: (_) => fail('unexpected')),
            platform: linux,
            processManager: processManager,
          ),
        ),
        throwsA(isA<TestFailure>()),
      );
    });
  });

  group('canRunSafely', () {
    test('returns false on FileSystemException and ToolExit, rethrows TestFailure', () {
      expect(
        AndroidCli.canRunSafely(
          _CallbackCanRunProcessManager((_) => throw const FileSystemException('denied')),
          '/bin/android',
          logger: logger,
        ),
        isFalse,
      );
      expect(
        AndroidCli.canRunSafely(
          _CallbackCanRunProcessManager((_) => throwToolExit('denied')),
          '/bin/android',
          logger: logger,
        ),
        isFalse,
      );
      expect(
        () => AndroidCli.canRunSafely(
          _CallbackCanRunProcessManager((_) => fail('boom')),
          '/bin/android',
          logger: logger,
        ),
        throwsA(isA<TestFailure>()),
      );
    });
  });

  test('command emits --no-metrics and optional --sdk before subcommand args', () {
    const cli = AndroidCli('/sdk/cmdline-tools/latest/bin/android');
    expect(cli.command(<String>['sdk', 'install', 'ndk/29.0.0']), <String>[
      '/sdk/cmdline-tools/latest/bin/android',
      '--no-metrics',
      'sdk',
      'install',
      'ndk/29.0.0',
    ]);
    expect(cli.command(<String>['sdk', 'install', 'ndk/29.0.0'], sdkRoot: '/sdk'), <String>[
      '/sdk/cmdline-tools/latest/bin/android',
      '--no-metrics',
      '--sdk=/sdk',
      'sdk',
      'install',
      'ndk/29.0.0',
    ]);
  });

  group('formatInstallExample and quoteForShell', () {
    test('POSIX formats complete command line and quotes special characters', () {
      const simple = AndroidCli('/sdk/bin/android');
      expect(
        simple.formatInstallExample(sdkRoot: '/sdk', platform: linux),
        '/sdk/bin/android --sdk=/sdk sdk install platform-tools',
      );
      expect(
        simple.formatInstallExample(sdkRoot: '/sdk', platform: linux),
        isNot(contains('--no-metrics')),
      );

      const tricky = AndroidCli(r"/opt/my'dir/a $b/android");
      expect(
        tricky.formatInstallExample(sdkRoot: r'/tmp/sdk (1)/$HOME', platform: linux),
        r"'/opt/my'\''dir/a $b/android' '--sdk=/tmp/sdk (1)/$HOME' sdk install platform-tools",
      );
      expect(AndroidCli.quoteForShell('', platform: linux), "''");
    });

    test('Windows formats complete PowerShell command line and quotes metacharacters', () {
      const simple = AndroidCli(r'C:\Android\android.exe');
      expect(
        simple.formatInstallExample(sdkRoot: r'C:\Android\sdk', platform: windows),
        r'& C:\Android\android.exe --sdk=C:\Android\sdk sdk install platform-tools',
      );

      const spaces = AndroidCli(r'C:\My Dir\android.exe');
      expect(
        spaces.formatInstallExample(sdkRoot: r'C:\My Dir\', platform: windows),
        r"& 'C:\My Dir\android.exe' '--sdk=C:\My Dir\' sdk install platform-tools",
      );

      const quotesAndMeta = AndroidCli(r"C:\O'Brien\$env\android.exe");
      expect(
        quotesAndMeta.formatInstallExample(sdkRoot: r'C:\a`b%c,d@e', platform: windows),
        r"& 'C:\O''Brien\$env\android.exe' '--sdk=C:\a`b%c,d@e' sdk install platform-tools",
      );
      expect(AndroidCli.quoteForShell('', platform: windows), "''");
      expect(AndroidCli.quoteForShell('C:\\a\u2019b', platform: windows), "'C:\\a\u2019\u2019b'");
    });
  });

  group('checkBaseLicense', () {
    test('returns present for non-empty regular file and symlink to it', () {
      final Directory sdkDir = fs.directory('/sdk')..createSync();
      sdkDir.childDirectory('licenses').childFile('android-sdk-license')
        ..createSync(recursive: true)
        ..writeAsStringSync('24333f8a63b6825ea9c5514f83c2829b004d1fee\n');

      expect(AndroidCli.checkBaseLicense(sdkDir, logger: logger), (
        status: AndroidBaseLicenseStatus.present,
        error: null,
      ));

      final Directory symlinkSdk = fs.directory('/sdk-link');
      symlinkSdk.childDirectory('licenses').createSync(recursive: true);
      fs
          .link('/sdk-link/licenses/android-sdk-license')
          .createSync('/sdk/licenses/android-sdk-license');
      expect(AndroidCli.checkBaseLicense(symlinkSdk, logger: logger), (
        status: AndroidBaseLicenseStatus.present,
        error: null,
      ));
    });

    test('returns missing for absent, empty, or non-base-only licenses', () {
      expect(
        AndroidCli.checkBaseLicense(fs.directory('/no-sdk'), logger: logger).status,
        AndroidBaseLicenseStatus.missing,
      );

      final Directory sdkDir = fs.directory('/sdk')..createSync();
      expect(
        AndroidCli.checkBaseLicense(sdkDir, logger: logger).status,
        AndroidBaseLicenseStatus.missing,
      );

      final Directory licensesDir = sdkDir.childDirectory('licenses')..createSync();
      expect(
        AndroidCli.checkBaseLicense(sdkDir, logger: logger).status,
        AndroidBaseLicenseStatus.missing,
      );

      licensesDir.childFile('android-sdk-preview-license').writeAsStringSync('abc');
      licensesDir.childFile('README').writeAsStringSync('info');
      licensesDir.childFile('.hidden').writeAsStringSync('dot');
      expect(
        AndroidCli.checkBaseLicense(sdkDir, logger: logger).status,
        AndroidBaseLicenseStatus.missing,
      );

      licensesDir.childFile('android-sdk-license').createSync();
      expect(
        AndroidCli.checkBaseLicense(sdkDir, logger: logger).status,
        AndroidBaseLicenseStatus.missing,
      );
    });

    test('returns unreadable on raw openSync/listSync FileSystemException with osError', () {
      final File license = fs.file('/sdk/licenses/android-sdk-license')
        ..createSync(recursive: true)
        ..writeAsStringSync('hash');

      final openThrowFs = ThrowingFileSystem(fs, throwOnOpen: <String>{license.path});
      final ({AndroidBaseLicenseStatus status, String? error}) openResult =
          AndroidCli.checkBaseLicense(openThrowFs.directory('/sdk'), logger: logger);
      expect(openResult.status, AndroidBaseLicenseStatus.unreadable);
      expect(openResult.error, contains('Permission denied'));

      license.deleteSync();
      final listLicensesThrowFs = ThrowingFileSystem(fs, throwOnList: <String>{'/sdk/licenses'});
      expect(
        AndroidCli.checkBaseLicense(listLicensesThrowFs.directory('/sdk'), logger: logger).status,
        AndroidBaseLicenseStatus.unreadable,
      );

      fs.directory('/sdk/licenses').deleteSync();
      final listSdkThrowFs = ThrowingFileSystem(fs, throwOnList: <String>{'/sdk'});
      expect(
        AndroidCli.checkBaseLicense(listSdkThrowFs.directory('/sdk'), logger: logger).status,
        AndroidBaseLicenseStatus.unreadable,
      );
    });

    test('returns unreadable via ErrorHandlingFileSystem noExitOnFailure without ToolExit', () {
      const kUserPermissionDenied = 5;
      final exceptionHandler = FileExceptionHandler();
      final errorHandlingFs = ErrorHandlingFileSystem(
        delegate: MemoryFileSystem.test(opHandle: exceptionHandler.opHandle),
        platform: windows,
      );
      final File license = errorHandlingFs.file('/sdk/licenses/android-sdk-license')
        ..createSync(recursive: true)
        ..writeAsStringSync('hash');
      exceptionHandler.addError(
        license,
        FileSystemOp.open,
        FileSystemException(
          'Cannot open',
          license.path,
          const OSError('denied', kUserPermissionDenied),
        ),
      );

      final ({AndroidBaseLicenseStatus status, String? error}) result = AndroidCli.checkBaseLicense(
        errorHandlingFs.directory('/sdk'),
        logger: logger,
      );
      expect(result.status, AndroidBaseLicenseStatus.unreadable);
      expect(result.error, isNotNull);
    });

    test('returns invalidLayout for unexpected file types and dangling symlinks', () {
      final File sdkFile = fs.file('/sdk-file')..createSync();
      expect(
        AndroidCli.checkBaseLicense(fs.directory(sdkFile.path), logger: logger).status,
        AndroidBaseLicenseStatus.invalidLayout,
      );

      fs.file('/sdk1/licenses').createSync(recursive: true);
      expect(
        AndroidCli.checkBaseLicense(fs.directory('/sdk1'), logger: logger).status,
        AndroidBaseLicenseStatus.invalidLayout,
      );

      fs.directory('/sdk2').createSync();
      fs.link('/sdk2/licenses').createSync('/dangling');
      expect(
        AndroidCli.checkBaseLicense(fs.directory('/sdk2'), logger: logger).status,
        AndroidBaseLicenseStatus.invalidLayout,
      );

      fs.directory('/sdk3/licenses/android-sdk-license').createSync(recursive: true);
      expect(
        AndroidCli.checkBaseLicense(fs.directory('/sdk3'), logger: logger).status,
        AndroidBaseLicenseStatus.invalidLayout,
      );

      fs.directory('/sdk4/licenses').createSync(recursive: true);
      fs.link('/sdk4/licenses/android-sdk-license').createSync('/dangling');
      expect(
        AndroidCli.checkBaseLicense(fs.directory('/sdk4'), logger: logger).status,
        AndroidBaseLicenseStatus.invalidLayout,
      );

      fs.link('/sdk-dangling').createSync('/dangling-sdk');
      expect(
        AndroidCli.checkBaseLicense(fs.directory('/sdk-dangling'), logger: logger).status,
        AndroidBaseLicenseStatus.invalidLayout,
      );
    });

    test(
      'closes handle when readByteSync throws and reports unreadable for non-searchable dirs',
      () {
        fs.file('/sdk/licenses/android-sdk-license')
          ..createSync(recursive: true)
          ..writeAsStringSync('hash');
        final readThrowFs = ThrowingFileSystem(
          fs,
          throwOnReadByte: <String>{'/sdk/licenses/android-sdk-license'},
        );
        expect(
          AndroidCli.checkBaseLicense(readThrowFs.directory('/sdk'), logger: logger).status,
          AndroidBaseLicenseStatus.unreadable,
        );
        expect(readThrowFs.closedReadByteHandles, 1);

        // Simulate POSIX 0444 licenses/ dir: typeSync reports notFound, listSync still sees entry.
        final nonSearchableLicensesFs = ThrowingFileSystem(
          fs,
          reportTypeNotFound: <String>{'/sdk/licenses/android-sdk-license'},
        );
        expect(
          AndroidCli.checkBaseLicense(
            nonSearchableLicensesFs.directory('/sdk'),
            logger: logger,
          ).status,
          AndroidBaseLicenseStatus.unreadable,
        );

        // Simulate POSIX 0444 SDK root dir: typeSync reports notFound, listSync still sees `licenses`.
        final nonSearchableSdkFs = ThrowingFileSystem(
          fs,
          reportTypeNotFound: <String>{'/sdk/licenses'},
        );
        expect(
          AndroidCli.checkBaseLicense(nonSearchableSdkFs.directory('/sdk'), logger: logger).status,
          AndroidBaseLicenseStatus.unreadable,
        );
      },
    );
  });
}

final class _FakeWhichOsUtils extends FakeOperatingSystemUtils {
  _FakeWhichOsUtils({this.results = const <File>[], this.onWhichAll});

  final List<File> results;
  final List<File> Function(String execName)? onWhichAll;
  final List<String> queried = <String>[];

  @override
  List<File> whichAll(String execName) {
    queried.add(execName);
    if (onWhichAll != null) {
      return onWhichAll!(execName);
    }
    return results;
  }
}

final class _CallbackCanRunProcessManager extends Fake implements ProcessManager {
  _CallbackCanRunProcessManager(this._canRun);

  final bool Function(String executable) _canRun;

  @override
  bool canRun(dynamic executable, {String? workingDirectory}) => _canRun(executable as String);
}
