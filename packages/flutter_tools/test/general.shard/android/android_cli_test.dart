// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/memory.dart';
import 'package:flutter_tools/src/android/android_cli.dart';
import 'package:flutter_tools/src/base/common.dart';
import 'package:flutter_tools/src/base/error_handling_io.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';
import '../../src/throwing_file_system.dart';

void main() {
  late MemoryFileSystem fs;
  late BufferLogger logger;
  late FakePlatform linux;
  late FakePlatform windows;

  setUp(() {
    fs = MemoryFileSystem.test();
    logger = BufferLogger.test();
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

    test('anchors Windows root-relative paths and preserves UNC roots', () {
      final winFs = MemoryFileSystem.test(style: FileSystemStyle.windows);
      winFs.directory(r'C:\work\sub').createSync(recursive: true);
      winFs.directory(r'C:\Android\Sdk\cmdline-tools\23\bin').createSync(recursive: true);
      winFs.file(r'C:\Android\Sdk\cmdline-tools\23\bin\android.exe').createSync();
      winFs.currentDirectory = r'C:\work\sub';

      expect(
        AndroidCli.tryNormalizeExistingSdkRoot(winFs.directory(r'\Android\Sdk'), logger: logger),
        r'C:\Android\Sdk',
      );
      expect(
        AndroidCli.tryAbsoluteLauncherPath(
          winFs.file(r'\Android\Sdk\cmdline-tools\23\bin\android.exe'),
          logger: logger,
        ),
        r'C:\Android\Sdk\cmdline-tools\23\bin\android.exe',
      );
      expect(
        AndroidCli.tryNormalizeExistingSdkRoot(
          winFs.directory(r'\\server\share\sdk'),
          logger: logger,
        ),
        r'\\server\share\sdk',
      );
    });
  });

  group('canRunSafely', () {
    test('returns false on FileSystemException and ToolExit, rethrows TestFailure', () {
      expect(
        AndroidCli.canRunSafely(
          FakeProcessManager.empty()
            ..onCanRun = (_, {String? workingDirectory}) =>
                throw const FileSystemException('denied'),
          '/bin/android',
          logger: logger,
        ),
        isFalse,
      );
      expect(
        AndroidCli.canRunSafely(
          FakeProcessManager.empty()
            ..onCanRun = (_, {String? workingDirectory}) => throwToolExit('denied'),
          '/bin/android',
          logger: logger,
        ),
        isFalse,
      );
      expect(
        () => AndroidCli.canRunSafely(
          FakeProcessManager.empty()..onCanRun = (_, {String? workingDirectory}) => fail('boom'),
          '/bin/android',
          logger: logger,
        ),
        throwsA(isA<TestFailure>()),
      );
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
      final List<Duration>? previousBackoffs = overrideWindowsRetryBackoffs;
      overrideWindowsRetryBackoffs = const <Duration>[];
      addTearDown(() => overrideWindowsRetryBackoffs = previousBackoffs);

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
