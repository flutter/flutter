// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/memory.dart';
import 'package:flutter_tools/src/android/android_sdk.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';
import '../../src/throwing_file_system.dart';

void main() {
  late MemoryFileSystem fileSystem;
  late FakeProcessManager processManager;
  late Config config;
  late BufferLogger logger;

  setUp(() {
    fileSystem = MemoryFileSystem.test();
    processManager = FakeProcessManager.empty();
    config = Config.test();
    logger = BufferLogger.test();
  });

  group('AndroidSdk', () {
    test('constructing an AndroidSdk handles no matching lines in build.prop', () {
      final Directory sdkDir = createSdkDirectory(
        fileSystem: fileSystem,
        withAndroidN: true,
        // Does not have valid version string
        buildProp: '\n\n\n',
      );
      config.setValue('android-sdk', sdkDir.path);

      try {
        final AndroidSdk sdk = AndroidSdk.locateAndroidSdk(
          toolContext: FakeToolContext(
            config: config,
            fs: fileSystem,
            logger: logger,
            processManager: FakeProcessManager.any(),
          ),
        )!;
        sdk.latestVersion;
      } on StateError catch (err) {
        fail('sdk.reinitialize() threw a StateError:\n$err');
      }
    });

    test('parse sdk', () {
      final Directory sdkDir = createSdkDirectory(fileSystem: fileSystem);
      config.setValue('android-sdk', sdkDir.path);

      final AndroidSdk sdk = AndroidSdk.locateAndroidSdk(
        toolContext: FakeToolContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          processManager: FakeProcessManager.any(),
        ),
      )!;
      expect(sdk.latestVersion, isNotNull);
      expect(sdk.latestVersion!.sdkLevel, 23);
    });

    test('parse sdk N', () {
      final Directory sdkDir = createSdkDirectory(withAndroidN: true, fileSystem: fileSystem);
      config.setValue('android-sdk', sdkDir.path);

      final AndroidSdk sdk = AndroidSdk.locateAndroidSdk(
        toolContext: FakeToolContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          processManager: FakeProcessManager.any(),
        ),
      )!;
      expect(sdk.latestVersion, isNotNull);
      expect(sdk.latestVersion!.sdkLevel, 24);
    });

    test('returns sdkmanager path under cmdline tools on Linux/macOS', () {
      final platform = FakePlatform();
      final Directory sdkDir = createSdkDirectory(fileSystem: fileSystem, platform: platform);
      config.setValue('android-sdk', sdkDir.path);

      final AndroidSdk sdk = AndroidSdk.locateAndroidSdk(
        toolContext: FakeToolContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: FakeProcessManager.any(),
        ),
      )!;
      fileSystem
          .file(
            fileSystem.path.join(
              sdk.directory.path,
              'cmdline-tools',
              'latest',
              'bin',
              'sdkmanager',
            ),
          )
          .createSync(recursive: true);

      expect(
        sdk.sdkManagerPath,
        fileSystem.path.join(sdk.directory.path, 'cmdline-tools', 'latest', 'bin', 'sdkmanager'),
      );
    });

    test('returns sdkmanager path under cmdline tools (highest version) on Linux/macOS', () {
      final platform = FakePlatform();
      final Directory sdkDir = createSdkDirectory(
        fileSystem: fileSystem,
        platform: platform,
        withSdkManager: false,
      );
      config.setValue('android-sdk', sdkDir.path);

      final AndroidSdk sdk = AndroidSdk.locateAndroidSdk(
        toolContext: FakeToolContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: FakeProcessManager.any(),
        ),
      )!;
      final versions = <String>['3.0', '2.1', '1.0'];
      for (final version in versions) {
        fileSystem
            .file(
              fileSystem.path.join(
                sdk.directory.path,
                'cmdline-tools',
                version,
                'bin',
                'sdkmanager',
              ),
            )
            .createSync(recursive: true);
      }

      expect(
        sdk.sdkManagerPath,
        fileSystem.path.join(sdk.directory.path, 'cmdline-tools', '3.0', 'bin', 'sdkmanager'),
      );
    });

    test('Does not return sdkmanager under deprecated tools component', () {
      final platform = FakePlatform();
      final Directory sdkDir = createSdkDirectory(
        fileSystem: fileSystem,
        platform: platform,
        withSdkManager: false,
      );
      config.setValue('android-sdk', sdkDir.path);

      final AndroidSdk sdk = AndroidSdk.locateAndroidSdk(
        toolContext: FakeToolContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: FakeProcessManager.any(),
        ),
      )!;
      fileSystem
          .file(fileSystem.path.join(sdk.directory.path, 'tools/bin/sdkmanager'))
          .createSync(recursive: true);

      expect(sdk.sdkManagerPath, null);
    });

    test('Can look up cmdline tool from deprecated tools path', () {
      final platform = FakePlatform();
      final Directory sdkDir = createSdkDirectory(
        fileSystem: fileSystem,
        platform: platform,
        withSdkManager: false,
      );
      config.setValue('android-sdk', sdkDir.path);

      final AndroidSdk sdk = AndroidSdk.locateAndroidSdk(
        toolContext: FakeToolContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: FakeProcessManager.any(),
        ),
      )!;
      fileSystem
          .file(fileSystem.path.join(sdk.directory.path, 'tools/bin/foo'))
          .createSync(recursive: true);

      expect(
        sdk.getCmdlineToolsPath('foo'),
        '/.tmp_rand0/flutter_mock_android_sdk.rand0/tools/bin/foo',
      );
    });

    test('Caches adb location after first access', () {
      final platform = FakePlatform(operatingSystem: 'windows');
      final Directory sdkDir = createSdkDirectory(fileSystem: fileSystem, platform: platform);
      config.setValue('android-sdk', sdkDir.path);

      final AndroidSdk sdk = AndroidSdk.locateAndroidSdk(
        toolContext: FakeToolContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: FakeProcessManager.any(),
        ),
      )!;
      final File adbFile = fileSystem.file(
        fileSystem.path.join(sdk.directory.path, 'cmdline-tools', 'adb.exe'),
      )..createSync(recursive: true);

      expect(sdk.adbPath, fileSystem.path.join(sdk.directory.path, 'cmdline-tools', 'adb.exe'));

      adbFile.deleteSync(recursive: true);

      expect(sdk.adbPath, fileSystem.path.join(sdk.directory.path, 'cmdline-tools', 'adb.exe'));
    });

    test('returns sdkmanager.bat path under cmdline tools for windows', () {
      final platform = FakePlatform(operatingSystem: 'windows');
      final Directory sdkDir = createSdkDirectory(fileSystem: fileSystem, platform: platform);
      config.setValue('android-sdk', sdkDir.path);

      final AndroidSdk sdk = AndroidSdk.locateAndroidSdk(
        toolContext: FakeToolContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: FakeProcessManager.any(),
        ),
      )!;
      fileSystem
          .file(
            fileSystem.path.join(
              sdk.directory.path,
              'cmdline-tools',
              'latest',
              'bin',
              'sdkmanager.bat',
            ),
          )
          .createSync(recursive: true);

      expect(
        sdk.sdkManagerPath,
        fileSystem.path.join(
          sdk.directory.path,
          'cmdline-tools',
          'latest',
          'bin',
          'sdkmanager.bat',
        ),
      );
    });

    test('returns sdkmanager version', () {
      final platform = FakePlatform(environment: <String, String>{});
      final Directory sdkDir = createSdkDirectory(fileSystem: fileSystem, platform: platform);
      config.setValue('android-sdk', sdkDir.path);
      processManager.addCommand(
        const FakeCommand(
          command: <String>[
            '/.tmp_rand0/flutter_mock_android_sdk.rand0/cmdline-tools/latest/bin/sdkmanager',
            '--version',
          ],
          stdout: '26.1.1\n',
        ),
      );
      final AndroidSdk sdk = AndroidSdk.locateAndroidSdk(
        toolContext: FakeToolContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: processManager,
        ),
      )!;

      expect(sdk.sdkManagerVersion, '26.1.1');
    });

    test('returns validate sdk is well formed', () {
      final platform = FakePlatform();
      final Directory sdkDir = createBrokenSdkDirectory(fileSystem: fileSystem);
      processManager.addCommand(
        const FakeCommand(
          command: <String>[
            '/.tmp_rand0/flutter_mock_android_sdk.rand0/cmdline-tools/latest/bin/sdkmanager',
            '--version',
          ],
        ),
      );
      config.setValue('android-sdk', sdkDir.path);
      final AndroidSdk sdk = AndroidSdk.locateAndroidSdk(
        toolContext: FakeToolContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: processManager,
        ),
      )!;

      final validationIssues = <String>[...sdk.validateSdkWellFormed()];
      expect(
        validationIssues.first,
        'No valid Android SDK platforms found in'
        ' /.tmp_rand0/flutter_mock_android_sdk.rand0/platforms. Candidates were:\n'
        '  - android-22\n'
        '  - android-23',
      );
    });

    test('detects spaces in Android SDK path', () {
      final platform = FakePlatform();
      final Directory sdkDir = createSdkDirectory(
        fileSystem: fileSystem,
        platform: platform,
        directoryName: 'flutter_mock_android_sdk with spaces.',
      );
      processManager.addCommand(
        const FakeCommand(
          command: <String>[
            '/.tmp_rand0/flutter_mock_android_sdk with spaces.rand0/cmdline-tools/latest/bin/sdkmanager',
            '--version',
          ],
        ),
      );
      config.setValue('android-sdk', sdkDir.path);

      final validationIssues = <String>[
        ...AndroidSdk.locateAndroidSdk(
          toolContext: FakeToolContext(
            config: config,
            fs: fileSystem,
            logger: logger,
            platform: platform,
            processManager: processManager,
          ),
        )!.validateSdkWellFormed(),
      ];
      expect(validationIssues.first, contains('Android SDK location currently contains spaces'));
    });

    test('does not throw on sdkmanager version check failure', () {
      final platform = FakePlatform(environment: <String, String>{});
      final Directory sdkDir = createSdkDirectory(fileSystem: fileSystem, platform: platform);
      config.setValue('android-sdk', sdkDir.path);
      processManager.addCommand(
        const FakeCommand(
          command: <String>[
            '/.tmp_rand0/flutter_mock_android_sdk.rand0/cmdline-tools/latest/bin/sdkmanager',
            '--version',
          ],
          stdout: '\n',
          stderr: 'Mystery error',
          exitCode: 1,
        ),
      );

      final AndroidSdk sdk = AndroidSdk.locateAndroidSdk(
        toolContext: FakeToolContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: processManager,
        ),
      )!;

      expect(sdk.sdkManagerVersion, isNull);
    });

    test('throws on sdkmanager version check if sdkmanager not found', () {
      final platform = FakePlatform();
      final Directory sdkDir = createSdkDirectory(
        withSdkManager: false,
        fileSystem: fileSystem,
        platform: platform,
      );
      config.setValue('android-sdk', sdkDir.path);
      processManager.excludedExecutables.add(
        '/.tmp_rand0/flutter_mock_android_sdk.rand0/cmdline-tools/latest/bin/sdkmanager',
      );
      final AndroidSdk? sdk = AndroidSdk.locateAndroidSdk(
        toolContext: FakeToolContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: processManager,
        ),
      );

      expect(() => sdk!.sdkManagerVersion, throwsToolExit());
    });

    test('returns avdmanager path under cmdline tools', () {
      final platform = FakePlatform();
      final Directory sdkDir = createSdkDirectory(fileSystem: fileSystem, platform: platform);
      config.setValue('android-sdk', sdkDir.path);

      final AndroidSdk sdk = AndroidSdk.locateAndroidSdk(
        toolContext: FakeToolContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: FakeProcessManager.any(),
        ),
      )!;
      fileSystem
          .file(
            fileSystem.path.join(
              sdk.directory.path,
              'cmdline-tools',
              'latest',
              'bin',
              'avdmanager',
            ),
          )
          .createSync(recursive: true);

      expect(
        sdk.avdManagerPath,
        fileSystem.path.join(sdk.directory.path, 'cmdline-tools', 'latest', 'bin', 'avdmanager'),
      );
    });

    test('returns avdmanager path under cmdline tools on windows', () {
      final platform = FakePlatform(operatingSystem: 'windows');
      final Directory sdkDir = createSdkDirectory(fileSystem: fileSystem, platform: platform);
      config.setValue('android-sdk', sdkDir.path);

      final AndroidSdk sdk = AndroidSdk.locateAndroidSdk(
        toolContext: FakeToolContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: FakeProcessManager.any(),
        ),
      )!;
      fileSystem
          .file(
            fileSystem.path.join(
              sdk.directory.path,
              'cmdline-tools',
              'latest',
              'bin',
              'avdmanager.bat',
            ),
          )
          .createSync(recursive: true);

      expect(
        sdk.avdManagerPath,
        fileSystem.path.join(
          sdk.directory.path,
          'cmdline-tools',
          'latest',
          'bin',
          'avdmanager.bat',
        ),
      );
    });

    test("returns avdmanager path under tools if cmdline doesn't exist", () {
      final platform = FakePlatform();
      final Directory sdkDir = createSdkDirectory(fileSystem: fileSystem, platform: platform);
      config.setValue('android-sdk', sdkDir.path);

      final AndroidSdk sdk = AndroidSdk.locateAndroidSdk(
        toolContext: FakeToolContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: FakeProcessManager.any(),
        ),
      )!;
      fileSystem
          .file(fileSystem.path.join(sdk.directory.path, 'tools', 'bin', 'avdmanager'))
          .createSync(recursive: true);

      expect(
        sdk.avdManagerPath,
        fileSystem.path.join(sdk.directory.path, 'tools', 'bin', 'avdmanager'),
      );
    });

    test("returns avdmanager path under tools if cmdline doesn't exist on windows", () {
      final platform = FakePlatform(operatingSystem: 'windows');
      final Directory sdkDir = createSdkDirectory(fileSystem: fileSystem, platform: platform);
      config.setValue('android-sdk', sdkDir.path);

      final AndroidSdk sdk = AndroidSdk.locateAndroidSdk(
        toolContext: FakeToolContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: FakeProcessManager.any(),
        ),
      )!;
      fileSystem
          .file(fileSystem.path.join(sdk.directory.path, 'tools', 'bin', 'avdmanager.bat'))
          .createSync(recursive: true);

      expect(
        sdk.avdManagerPath,
        fileSystem.path.join(sdk.directory.path, 'tools', 'bin', 'avdmanager.bat'),
      );
    });

    test('does not initialize sdkVersions or latestVersion during constructor instantiation', () {
      final Directory sdkDir = createSdkDirectory(fileSystem: fileSystem);
      final sdk = AndroidSdk(
        sdkDir,
        toolContext: FakeToolContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          processManager: FakeProcessManager.any(),
        ),
      );

      // Constructor did not scan build-tools or platforms.
      // We verify by modifying the directory before first access.
      fileSystem
          .directory(fileSystem.path.join(sdkDir.path, 'platforms', 'android-22'))
          .deleteSync(recursive: true);

      // First access to latestVersion triggers initialization and sees only remaining platforms.
      expect(sdk.latestVersion, isNotNull);
      expect(sdk.latestVersion!.sdkLevel, 23);
      expect(sdk.sdkVersions.length, 1);
    });

    test('evaluates sdkVersions and latestVersion lazily on first access', () {
      final Directory sdkDir = createSdkDirectory(fileSystem: fileSystem);

      // Accessing latestVersion triggers initialization.
      final sdk1 = AndroidSdk(
        sdkDir,
        toolContext: FakeToolContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          processManager: FakeProcessManager.any(),
        ),
      );
      expect(sdk1.latestVersion, isNotNull);
      expect(sdk1.latestVersion!.sdkLevel, 23);
      expect(sdk1.sdkVersions.length, 2);

      // Accessing sdkVersions triggers initialization independently.
      final sdk2 = AndroidSdk(
        sdkDir,
        toolContext: FakeToolContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          processManager: FakeProcessManager.any(),
        ),
      );
      expect(sdk2.sdkVersions.length, 2);
      expect(sdk2.latestVersion, isNotNull);
      expect(sdk2.latestVersion!.sdkLevel, 23);
    });

    test('reinitialize updates sdkVersions and latestVersion when new platforms are installed', () {
      final Directory sdkDir = createSdkDirectory(fileSystem: fileSystem);
      final sdk = AndroidSdk(
        sdkDir,
        toolContext: FakeToolContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          processManager: FakeProcessManager.any(),
        ),
      );

      expect(sdk.latestVersion!.sdkLevel, 23);

      // Add android-34 platform.
      fileSystem
          .directory(fileSystem.path.join(sdkDir.path, 'platforms', 'android-34'))
          .createSync(recursive: true);

      sdk.reinitialize();

      expect(sdk.latestVersion!.sdkLevel, 34);
      expect(sdk.sdkVersions.length, 3);
    });
  });

  const llvmHostDirectoryName = <String, String>{
    'macos': 'darwin-x86_64',
    'linux': 'linux-x86_64',
    'windows': 'windows-x86_64',
  };

  for (final operatingSystem in <String>['windows', 'linux', 'macos']) {
    final FileSystem fileSystem;
    final String extension;
    if (operatingSystem == 'windows') {
      fileSystem = MemoryFileSystem.test(style: FileSystemStyle.windows);
      extension = '.exe';
    } else {
      fileSystem = MemoryFileSystem.test();
      extension = '';
    }
    test('ndk executables $operatingSystem', () {
      final Platform platform = FakePlatform(operatingSystem: operatingSystem);
      final Directory sdkDir = createSdkDirectory(fileSystem: fileSystem, platform: platform);
      config.setValue('android-sdk', sdkDir.path);

      final sdk = AndroidSdk(
        sdkDir,
        toolContext: FakeToolContext(config: config, fs: fileSystem, platform: platform),
      );
      late File clang;
      late File ar;
      late File ld;
      const versions = <String>['22.1.7171670', '24.0.8215888'];
      for (final version in versions) {
        final Directory binDir =
            sdk.directory
                .childDirectory('ndk')
                .childDirectory(version)
                .childDirectory('toolchains')
                .childDirectory('llvm')
                .childDirectory('prebuilt')
                .childDirectory(llvmHostDirectoryName[operatingSystem]!)
                .childDirectory('bin')
              ..createSync(recursive: true);
        // Save the last version.
        clang = binDir.childFile('clang$extension')..createSync();
        ar = binDir.childFile('llvm-ar$extension')..createSync();
        ld = binDir.childFile('ld.lld$extension')..createSync();
      }
      // Check the last NDK version is used.
      expect(sdk.getNdkClangPath(), clang.path);
      expect(sdk.getNdkArPath(), ar.path);
      expect(sdk.getNdkLdPath(), ld.path);
    });

    for (final envVar in <String>[kAndroidNdkHome, kAndroidNdkPath, kAndroidNdkRoot]) {
      final Directory ndkDir = fileSystem.systemTempDirectory.createTempSync(
        'flutter_mock_android_ndk.',
      );
      test('ndk executables with $operatingSystem $envVar', () {
        final Platform platform = FakePlatform(
          operatingSystem: operatingSystem,
          environment: <String, String>{envVar: ndkDir.path},
        );
        final Directory sdkDir = createSdkDirectory(fileSystem: fileSystem, platform: platform);
        config.setValue('android-sdk', sdkDir.path);

        final Directory binDir =
            ndkDir
                .childDirectory('toolchains')
                .childDirectory('llvm')
                .childDirectory('prebuilt')
                .childDirectory(llvmHostDirectoryName[operatingSystem]!)
                .childDirectory('bin')
              ..createSync(recursive: true);
        final File clang = binDir.childFile('clang$extension')..createSync();
        final File ar = binDir.childFile('llvm-ar$extension')..createSync();
        final File ld = binDir.childFile('ld.lld$extension')..createSync();

        final sdk = AndroidSdk(
          sdkDir,
          toolContext: FakeToolContext(config: config, fs: fileSystem, platform: platform),
        );
        expect(sdk.getNdkClangPath(), clang.path);
        expect(sdk.getNdkArPath(), ar.path);
        expect(sdk.getNdkLdPath(), ld.path);
      });
    }

    test('ndk executables with config override $operatingSystem', () {
      final Platform platform = FakePlatform(operatingSystem: operatingSystem);
      final Directory sdkDir = createSdkDirectory(fileSystem: fileSystem, platform: platform);
      final Directory ndkDir = fileSystem.systemTempDirectory.createTempSync(
        'flutter_mock_android_ndk.',
      );
      config.setValue('android-sdk', sdkDir.path);
      config.setValue('android-ndk', ndkDir.path);

      final Directory binDir =
          ndkDir
              .childDirectory('toolchains')
              .childDirectory('llvm')
              .childDirectory('prebuilt')
              .childDirectory(llvmHostDirectoryName[operatingSystem]!)
              .childDirectory('bin')
            ..createSync(recursive: true);
      final File clang = binDir.childFile('clang$extension')..createSync();
      final File ar = binDir.childFile('llvm-ar$extension')..createSync();
      final File ld = binDir.childFile('ld.lld$extension')..createSync();

      final sdk = AndroidSdk(
        sdkDir,
        toolContext: FakeToolContext(config: config, fs: fileSystem, platform: platform),
      );
      expect(sdk.getNdkClangPath(), clang.path);
      expect(sdk.getNdkArPath(), ar.path);
      expect(sdk.getNdkLdPath(), ld.path);
    });

    test('ndk executables with config override fall back to SDK NDK $operatingSystem', () {
      final Platform platform = FakePlatform(operatingSystem: operatingSystem);
      final Directory sdkDir = createSdkDirectory(fileSystem: fileSystem, platform: platform);
      final Directory brokenNdkDir = fileSystem.systemTempDirectory.createTempSync(
        'flutter_mock_android_ndk.',
      );
      config.setValue('android-sdk', sdkDir.path);
      config.setValue('android-ndk', brokenNdkDir.path);

      final Directory binDir =
          sdkDir
              .childDirectory('ndk')
              .childDirectory('24.0.8215888')
              .childDirectory('toolchains')
              .childDirectory('llvm')
              .childDirectory('prebuilt')
              .childDirectory(llvmHostDirectoryName[operatingSystem]!)
              .childDirectory('bin')
            ..createSync(recursive: true);
      final File clang = binDir.childFile('clang$extension')..createSync();
      final File ar = binDir.childFile('llvm-ar$extension')..createSync();
      final File ld = binDir.childFile('ld.lld$extension')..createSync();

      final sdk = AndroidSdk(
        sdkDir,
        toolContext: FakeToolContext(config: config, fs: fileSystem, platform: platform),
      );
      expect(sdk.getNdkClangPath(), clang.path);
      expect(sdk.getNdkArPath(), ar.path);
      expect(sdk.getNdkLdPath(), ld.path);
    });
  }

  group('bundled AndroidCli discovery and resolveSdkTool', () {
    test('locateAndroidSdk anchors relative android-sdk config to absolute', () {
      fileSystem.directory('/work/sub').createSync(recursive: true);
      fileSystem.currentDirectory = '/work/sub';
      final Directory relSdk = fileSystem.directory('/work/my-sdk')..createSync();
      _createSdkFile(relSdk, 'platform-tools/adb');
      config.setValue('android-sdk', '../my-sdk');

      final AndroidSdk? located = AndroidSdk.locateAndroidSdk(
        toolContext: FakeToolContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          processManager: processManager,
        ),
      );
      expect(located, isNotNull);
      expect(fileSystem.path.isAbsolute(located!.directory.path), isTrue);

      config.setValue('android-sdk', '/work/my-sdk');
      final AndroidSdk? absolute = AndroidSdk.locateAndroidSdk(
        toolContext: FakeToolContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          processManager: processManager,
        ),
      );
      expect(absolute?.directory.path, '/work/my-sdk');

      // Windows root-relative `\Android\Sdk` is anchored to the current drive,
      // while UNC roots are preserved verbatim.
      final winFs = MemoryFileSystem.test(style: FileSystemStyle.windows);
      final winPlatform = FakePlatform(operatingSystem: 'windows');
      winFs.directory(r'C:\work\sub').createSync(recursive: true);
      winFs.file(r'C:\Android\Sdk\platform-tools\adb.exe').createSync(recursive: true);
      winFs.file(r'\\server\share\sdk\platform-tools\adb.exe').createSync(recursive: true);
      winFs.currentDirectory = r'C:\work\sub';
      final winConfig = Config.test();
      winConfig.setValue('android-sdk', r'\Android\Sdk');
      final AndroidSdk? winAnchored = AndroidSdk.locateAndroidSdk(
        toolContext: FakeToolContext(
          config: winConfig,
          fs: winFs,
          logger: logger,
          platform: winPlatform,
          processManager: processManager,
        ),
      );
      expect(winAnchored?.directory.path, r'C:\Android\Sdk');

      winConfig.setValue('android-sdk', r'\\server\share\sdk');
      final AndroidSdk? winUnc = AndroidSdk.locateAndroidSdk(
        toolContext: FakeToolContext(
          config: winConfig,
          fs: winFs,
          logger: logger,
          platform: winPlatform,
          processManager: processManager,
        ),
      );
      expect(winUnc?.directory.path, r'\\server\share\sdk');
    });

    test(
      'resolveSdkTool prefers latest over numbered cmdline-tools and sees live latest creation',
      () {
        final Directory sdkDir = createSdkDirectory(fileSystem: fileSystem, withSdkManager: false);
        final File numbered = sdkDir.childFile('cmdline-tools/23.0/bin/android')
          ..createSync(recursive: true);
        final File numbered24 = sdkDir.childFile('cmdline-tools/24.0/bin/android')
          ..createSync(recursive: true);
        final sdk = AndroidSdk(
          sdkDir,
          toolContext: FakeToolContext(
            fs: fileSystem,
            logger: logger,
            processManager: processManager,
          ),
        );

        expect(
          sdk.resolveSdkTool(),
          isA<AndroidCliTool>().having(
            (AndroidCliTool t) => t.cli.executablePath,
            'path',
            numbered24.path,
          ),
        );

        numbered24.deleteSync();
        expect(
          sdk.resolveSdkTool(),
          isA<AndroidCliTool>().having(
            (AndroidCliTool t) => t.cli.executablePath,
            'path',
            numbered.path,
          ),
        );

        final File latest = sdkDir.childFile('cmdline-tools/latest/bin/android')
          ..createSync(recursive: true);
        expect(
          sdk.resolveSdkTool(),
          isA<AndroidCliTool>().having(
            (AndroidCliTool t) => t.cli.executablePath,
            'path',
            latest.path,
          ),
        );
      },
    );

    test('resolveSdkTool: bundled 23 android + companion sdkmanager selects AndroidCliTool', () {
      final Directory sdkDir = createSdkDirectory(fileSystem: fileSystem, withSdkManager: false);
      final File cli = sdkDir.childFile('cmdline-tools/23/bin/android')
        ..createSync(recursive: true);
      sdkDir.childFile('cmdline-tools/23/bin/sdkmanager').createSync(recursive: true);
      final sdk = AndroidSdk(
        sdkDir,
        toolContext: FakeToolContext(
          fs: fileSystem,
          logger: logger,
          processManager: processManager,
        ),
      );
      final AndroidSdkTool? tool = sdk.resolveSdkTool();
      expect(
        tool,
        isA<AndroidCliTool>().having((AndroidCliTool t) => t.cli.executablePath, 'path', cli.path),
      );
    });

    test('resolveSdkTool: latest 19 sdkmanager + numbered runnable 23.0 android selects 23.0', () {
      final Directory sdkDir = createSdkDirectory(fileSystem: fileSystem);
      _createSdkFile(
        sdkDir,
        'cmdline-tools/latest/source.properties',
        contents: 'Pkg.Revision=19.0\n',
      );
      final File cli = sdkDir.childFile('cmdline-tools/23.0/bin/android')
        ..createSync(recursive: true);
      final sdk = AndroidSdk(
        sdkDir,
        toolContext: FakeToolContext(
          fs: fileSystem,
          logger: logger,
          processManager: processManager,
        ),
      );
      expect(
        sdk.resolveSdkTool(),
        isA<AndroidCliTool>().having((AndroidCliTool t) => t.cli.executablePath, 'path', cli.path),
      );
    });

    test('resolveSdkTool: non-executable latest android + runnable 23.0 android selects 23.0', () {
      final Directory sdkDir = createSdkDirectory(fileSystem: fileSystem, withSdkManager: false);
      final File latest = sdkDir.childFile('cmdline-tools/latest/bin/android')
        ..createSync(recursive: true);
      final File numbered = sdkDir.childFile('cmdline-tools/23.0/bin/android')
        ..createSync(recursive: true);
      processManager.excludedExecutables.add(latest.path);
      final sdk = AndroidSdk(
        sdkDir,
        toolContext: FakeToolContext(
          fs: fileSystem,
          logger: logger,
          processManager: processManager,
        ),
      );
      expect(
        sdk.resolveSdkTool(),
        isA<AndroidCliTool>().having(
          (AndroidCliTool t) => t.cli.executablePath,
          'path',
          numbered.path,
        ),
      );
    });

    test('resolveSdkTool: non-executable 23 android + companion shim -> notExecutable', () {
      final Directory sdkDir = createSdkDirectory(fileSystem: fileSystem, withSdkManager: false);
      final File cli = sdkDir.childFile('cmdline-tools/23/bin/android')
        ..createSync(recursive: true);
      sdkDir.childFile('cmdline-tools/23/bin/sdkmanager').createSync(recursive: true);
      processManager.excludedExecutables.add(cli.path);
      final sdk = AndroidSdk(
        sdkDir,
        toolContext: FakeToolContext(
          fs: fileSystem,
          logger: logger,
          processManager: processManager,
        ),
      );
      expect(
        sdk.resolveSdkTool(),
        isA<UnusableAndroidCliTool>()
            .having((UnusableAndroidCliTool t) => t.path, 'path', cli.path)
            .having(
              (UnusableAndroidCliTool t) => t.reason,
              'reason',
              AndroidCliUnusableReason.notExecutable,
            ),
      );
    });

    test('resolveSdkTool: metadata-free 23.0 with deleted or dangling android -> incompleteInstallation', () {
      final Directory sdkDir = createSdkDirectory(fileSystem: fileSystem, withSdkManager: false);
      sdkDir.childFile('cmdline-tools/23.0/bin/sdkmanager').createSync(recursive: true);
      final sdk = AndroidSdk(
        sdkDir,
        toolContext: FakeToolContext(
          fs: fileSystem,
          logger: logger,
          processManager: processManager,
        ),
      );
      expect(
        sdk.resolveSdkTool(),
        isA<UnusableAndroidCliTool>()
            .having(
              (UnusableAndroidCliTool t) => t.path,
              'path',
              sdkDir.childDirectory('cmdline-tools/23.0').path,
            )
            .having(
              (UnusableAndroidCliTool t) => t.reason,
              'reason',
              AndroidCliUnusableReason.incompleteInstallation,
            ),
      );

      // Dangling symlink next to latest sdkmanager is also detected as incompleteInstallation.
      final Directory sdkDir2 = createSdkDirectory(fileSystem: fileSystem);
      fileSystem
          .link(sdkDir2.childFile('cmdline-tools/latest/bin/android').path)
          .createSync('/missing');
      final sdk2 = AndroidSdk(
        sdkDir2,
        toolContext: FakeToolContext(
          fs: fileSystem,
          logger: logger,
          processManager: processManager,
        ),
      );
      expect(
        sdk2.resolveSdkTool(),
        isA<UnusableAndroidCliTool>().having(
          (UnusableAndroidCliTool t) => t.reason,
          'reason',
          AndroidCliUnusableReason.incompleteInstallation,
        ),
      );
    });

    test(
      'resolveSdkTool: build-id and suffixed folders stay legacy (with or without metadata)',
      () {
        for (final folder in const <String>['11076708', '2024-backup']) {
          final Directory sdkDir = createSdkDirectory(
            fileSystem: fileSystem,
            withSdkManager: false,
          );
          final File mgr = sdkDir.childFile('cmdline-tools/$folder/bin/sdkmanager')
            ..createSync(recursive: true);
          final sdk = AndroidSdk(
            sdkDir,
            toolContext: FakeToolContext(
              fs: fileSystem,
              logger: logger,
              processManager: processManager,
            ),
          );
          expect(
            sdk.resolveSdkTool(),
            isA<LegacySdkManagerTool>().having(
              (LegacySdkManagerTool t) => t.path,
              'path',
              mgr.path,
            ),
          );

          _createSdkFile(
            sdkDir,
            'cmdline-tools/$folder/source.properties',
            contents: folder == '11076708' ? 'Pkg.Revision=12.0\n' : 'Pkg.Revision = 19.0\n',
          );
          expect(
            sdk.resolveSdkTool(),
            isA<LegacySdkManagerTool>().having(
              (LegacySdkManagerTool t) => t.path,
              'path',
              mgr.path,
            ),
          );
        }
      },
    );

    test('resolveSdkTool: metadata >= 23 (source.properties, package.xml, conflict) skipped as shim', () {
      final Directory sdkDir = createSdkDirectory(fileSystem: fileSystem);
      _createSdkFile(
        sdkDir,
        'cmdline-tools/latest/source.properties',
        contents: 'Pkg.Revision = 23.0\n',
      );
      final sdk = AndroidSdk(
        sdkDir,
        toolContext: FakeToolContext(
          fs: fileSystem,
          logger: logger,
          processManager: processManager,
        ),
      );
      expect(
        sdk.resolveSdkTool(),
        isA<UnusableAndroidCliTool>().having(
          (UnusableAndroidCliTool t) => t.reason,
          'reason',
          AndroidCliUnusableReason.incompleteInstallation,
        ),
      );

      // Namespaced package.xml with major 23.
      sdkDir.childFile('cmdline-tools/latest/source.properties').deleteSync();
      _createSdkFile(
        sdkDir,
        'cmdline-tools/latest/package.xml',
        contents:
            '<ns2:repository xmlns:ns2="http://schemas.android.com/repository/android/common/02"> '
            '<localPackage path="cmdline-tools;latest"><revision><major>23</major></revision></localPackage> '
            '</ns2:repository>',
      );
      expect(
        sdk.resolveSdkTool(),
        isA<UnusableAndroidCliTool>().having(
          (UnusableAndroidCliTool t) => t.reason,
          'reason',
          AndroidCliUnusableReason.incompleteInstallation,
        ),
      );

      // Conflicting source.properties (19.0) vs package.xml (23) -> treated conservatively as shim.
      _createSdkFile(
        sdkDir,
        'cmdline-tools/latest/source.properties',
        contents: 'Pkg.Revision=19.0\n',
      );
      expect(
        sdk.resolveSdkTool(),
        isA<UnusableAndroidCliTool>().having(
          (UnusableAndroidCliTool t) => t.reason,
          'reason',
          AndroidCliUnusableReason.incompleteInstallation,
        ),
      );

      // Falls back to real pre-23 numbered sdkmanager when present.
      final File legacy19 = sdkDir.childFile('cmdline-tools/19.0/bin/sdkmanager')
        ..createSync(recursive: true);
      expect(
        sdk.resolveSdkTool(),
        isA<LegacySdkManagerTool>().having(
          (LegacySdkManagerTool t) => t.path,
          'path',
          legacy19.path,
        ),
      );
    });

    test('resolveSdkTool: Windows android.bat-only next to sdkmanager.bat skipped as shim', () {
      final winFs = MemoryFileSystem.test(style: FileSystemStyle.windows);
      final winPlatform = FakePlatform(operatingSystem: 'windows');
      final Directory sdkDir = winFs.directory(r'C:\Android\Sdk')..createSync(recursive: true);
      final Directory binDir =
          sdkDir.childDirectory('cmdline-tools').childDirectory('latest').childDirectory('bin')
            ..createSync(recursive: true);
      binDir.childFile('sdkmanager.bat').createSync();
      binDir.childFile('android.bat').createSync();
      final sdk = AndroidSdk(
        sdkDir,
        toolContext: FakeToolContext(
          fs: winFs,
          logger: logger,
          platform: winPlatform,
          processManager: processManager,
        ),
      );
      expect(
        sdk.resolveSdkTool(),
        isA<UnusableAndroidCliTool>().having(
          (UnusableAndroidCliTool t) => t.reason,
          'reason',
          AndroidCliUnusableReason.incompleteInstallation,
        ),
      );
    });

    test(
      'resolveSdkTool: precedence between non-exec 23, legacy 19, and missing cmdline-tools',
      () {
        // Non-exec 23 + legacy 19 -> legacy 19.
        final Directory s1 = createSdkDirectory(fileSystem: fileSystem, withSdkManager: false);
        final File cli23 = s1.childFile('cmdline-tools/23/bin/android')
          ..createSync(recursive: true);
        final File leg19 = s1.childFile('cmdline-tools/19/bin/sdkmanager')
          ..createSync(recursive: true);
        processManager.excludedExecutables.add(cli23.path);
        expect(
          AndroidSdk(
            s1,
            toolContext: FakeToolContext(
              fs: fileSystem,
              logger: logger,
              processManager: processManager,
            ),
          ).resolveSdkTool(),
          isA<LegacySdkManagerTool>().having(
            (LegacySdkManagerTool t) => t.path,
            'path',
            leg19.path,
          ),
        );

        // Runnable legacy 19 alone -> legacy 19.
        final Directory s2 = createSdkDirectory(fileSystem: fileSystem, withSdkManager: false);
        final File legOnly = s2.childFile('cmdline-tools/19/bin/sdkmanager')
          ..createSync(recursive: true);
        expect(
          AndroidSdk(
            s2,
            toolContext: FakeToolContext(
              fs: fileSystem,
              logger: logger,
              processManager: processManager,
            ),
          ).resolveSdkTool(),
          isA<LegacySdkManagerTool>().having(
            (LegacySdkManagerTool t) => t.path,
            'path',
            legOnly.path,
          ),
        );

        // Non-executable legacy 19 alone -> null.
        processManager.excludedExecutables.add(legOnly.path);
        expect(
          AndroidSdk(
            s2,
            toolContext: FakeToolContext(
              fs: fileSystem,
              logger: logger,
              processManager: processManager,
            ),
          ).resolveSdkTool(),
          isNull,
        );

        // No cmdline-tools -> null.
        final Directory s3 = createSdkDirectory(fileSystem: fileSystem, withSdkManager: false);
        expect(
          AndroidSdk(
            s3,
            toolContext: FakeToolContext(
              fs: fileSystem,
              logger: logger,
              processManager: processManager,
            ),
          ).resolveSdkTool(),
          isNull,
        );
      },
    );

    test(
      'resolveSdkTool: unreadable cmdline-tools listing uses latest fast path or returns null',
      () {
        final Directory rawSdk = createSdkDirectory(fileSystem: fileSystem);
        final String cmdlineToolsPath = rawSdk.childDirectory('cmdline-tools').path;
        final wrapped = ThrowingFileSystem(fileSystem, throwOnList: <String>{cmdlineToolsPath});
        final sdk = AndroidSdk(
          wrapped.directory(rawSdk.path),
          toolContext: FakeToolContext(fs: wrapped, logger: logger, processManager: processManager),
        );
        expect(
          sdk.resolveSdkTool(),
          isA<LegacySdkManagerTool>().having(
            (LegacySdkManagerTool t) => t.path,
            'path',
            rawSdk.childFile('cmdline-tools/latest/bin/sdkmanager').path,
          ),
        );

        rawSdk.childFile('cmdline-tools/latest/bin/sdkmanager').deleteSync();
        expect(sdk.resolveSdkTool(), isNull);
      },
    );

    test(
      'resolveSdkTool: cmdline-tools 22.0 with preview android binary stays on legacy sdkmanager',
      () {
        final Directory sdkDir = createSdkDirectory(fileSystem: fileSystem);
        _createSdkFile(
          sdkDir,
          'cmdline-tools/latest/source.properties',
          contents: 'Pkg.Revision=22.0\n',
        );
        final File previewAndroid = sdkDir.childFile('cmdline-tools/latest/bin/android')
          ..createSync(recursive: true);
        final File legacySdkManager = sdkDir.childFile('cmdline-tools/latest/bin/sdkmanager');
        final sdk = AndroidSdk(
          sdkDir,
          toolContext: FakeToolContext(
            fs: fileSystem,
            logger: logger,
            processManager: processManager,
          ),
        );

        // Even when 22.0's `bin/android` is executable, confirmed pre-23 metadata
        // keeps the real Java `sdkmanager` selected.
        expect(
          sdk.resolveSdkTool(),
          isA<LegacySdkManagerTool>().having(
            (LegacySdkManagerTool t) => t.path,
            'path',
            legacySdkManager.path,
          ),
        );

        // Non-executable 22.0 `bin/android` still keeps the real sibling `sdkmanager`.
        processManager.excludedExecutables.add(previewAndroid.path);
        expect(
          sdk.resolveSdkTool(),
          isA<LegacySdkManagerTool>().having(
            (LegacySdkManagerTool t) => t.path,
            'path',
            legacySdkManager.path,
          ),
        );

        // Dangling 22.0 `bin/android` symlink still keeps the real sibling `sdkmanager`.
        previewAndroid.deleteSync();
        fileSystem.link(previewAndroid.path).createSync('/missing');
        expect(
          sdk.resolveSdkTool(),
          isA<LegacySdkManagerTool>().having(
            (LegacySdkManagerTool t) => t.path,
            'path',
            legacySdkManager.path,
          ),
        );

        // Installing a numbered 23.0 Android CLI alongside `latest` 22.0 selects 23.0.
        final File cli23 = sdkDir.childFile('cmdline-tools/23.0/bin/android')
          ..createSync(recursive: true);
        expect(
          sdk.resolveSdkTool(),
          isA<AndroidCliTool>().having(
            (AndroidCliTool t) => t.cli.executablePath,
            'path',
            cli23.path,
          ),
        );
      },
    );

    test('resolveSdkTool: symlinked latest -> 23.0 without metadata is excluded as shim', () {
      final Directory sdkDir = createSdkDirectory(fileSystem: fileSystem, withSdkManager: false);
      sdkDir.childFile('cmdline-tools/23.0/bin/sdkmanager').createSync(recursive: true);
      fileSystem
          .link(sdkDir.childDirectory('cmdline-tools/latest').path)
          .createSync(sdkDir.childDirectory('cmdline-tools/23.0').path);
      final sdk = AndroidSdk(
        sdkDir,
        toolContext: FakeToolContext(
          fs: fileSystem,
          logger: logger,
          processManager: processManager,
        ),
      );

      // Alone: never selected as legacy `sdkmanager`.
      expect(
        sdk.resolveSdkTool(),
        isA<UnusableAndroidCliTool>().having(
          (UnusableAndroidCliTool t) => t.reason,
          'reason',
          AndroidCliUnusableReason.incompleteInstallation,
        ),
      );

      // With a valid pre-23 numbered manager: falls back to 19.
      final File legacy19 = sdkDir.childFile('cmdline-tools/19/bin/sdkmanager')
        ..createSync(recursive: true);
      expect(
        sdk.resolveSdkTool(),
        isA<LegacySdkManagerTool>().having(
          (LegacySdkManagerTool t) => t.path,
          'path',
          legacy19.path,
        ),
      );
    });

    test('resolveSdkTool: throwing canRun on latest android falls through to numbered 23.0', () {
      final Directory sdkDir = createSdkDirectory(fileSystem: fileSystem, withSdkManager: false);
      final File latest = sdkDir.childFile('cmdline-tools/latest/bin/android')
        ..createSync(recursive: true);
      final File numbered = sdkDir.childFile('cmdline-tools/23.0/bin/android')
        ..createSync(recursive: true);
      final throwingPm = FakeProcessManager.empty()
        ..onCanRun = (dynamic exe, {String? workingDirectory}) {
          if (exe == latest.path) {
            throw const FileSystemException('EACCES');
          }
          return true;
        };
      final sdk = AndroidSdk(
        sdkDir,
        toolContext: FakeToolContext(fs: fileSystem, logger: logger, processManager: throwingPm),
      );
      expect(
        sdk.resolveSdkTool(),
        isA<AndroidCliTool>().having(
          (AndroidCliTool t) => t.cli.executablePath,
          'path',
          numbered.path,
        ),
      );
    });

    test('resolveSdkTool: Pkg.Revision < 23 overrides folder name 23 and handles malformed package.xml', () {
      final Directory sdkDir = createSdkDirectory(fileSystem: fileSystem, withSdkManager: false);
      final File mgr = sdkDir.childFile('cmdline-tools/23/bin/sdkmanager')
        ..createSync(recursive: true);
      _createSdkFile(sdkDir, 'cmdline-tools/23/source.properties', contents: 'Pkg.Revision=19.0\n');
      final sdk = AndroidSdk(
        sdkDir,
        toolContext: FakeToolContext(
          fs: fileSystem,
          logger: logger,
          processManager: processManager,
        ),
      );
      expect(
        sdk.resolveSdkTool(),
        isA<LegacySdkManagerTool>().having((LegacySdkManagerTool t) => t.path, 'path', mgr.path),
      );

      // Malformed package.xml does not throw; falls back to version-shaped folder name `23`.
      sdkDir.childFile('cmdline-tools/23/source.properties').deleteSync();
      _createSdkFile(sdkDir, 'cmdline-tools/23/package.xml', contents: '<broken');
      expect(
        sdk.resolveSdkTool(),
        isA<UnusableAndroidCliTool>().having(
          (UnusableAndroidCliTool t) => t.reason,
          'reason',
          AndroidCliUnusableReason.incompleteInstallation,
        ),
      );
    });
  });
}

/// A broken SDK installation.
Directory createBrokenSdkDirectory({
  bool withAndroidN = false,
  bool withSdkManager = true,
  required FileSystem fileSystem,
}) {
  final Directory dir = fileSystem.systemTempDirectory.createTempSync('flutter_mock_android_sdk.');
  _createSdkFile(dir, 'licenses/dummy');
  _createSdkFile(dir, 'platform-tools/adb');

  _createSdkFile(dir, 'build-tools/sda/aapt');
  _createSdkFile(dir, 'build-tools/af/aapt');
  _createSdkFile(dir, 'build-tools/ljkasd/aapt');

  _createSdkFile(dir, 'platforms/android-22/android.jar');
  _createSdkFile(dir, 'platforms/android-23/android.jar');

  return dir;
}

void _createSdkFile(Directory dir, String filePath, {String? contents}) {
  final File file = dir.childFile(filePath);
  file.createSync(recursive: true);
  if (contents != null) {
    file.writeAsStringSync(contents, flush: true);
  }
}

Directory createSdkDirectory({
  required FileSystem fileSystem,
  String buildProp = _buildProp,
  String directoryName = 'flutter_mock_android_sdk.',
  Platform? platform,
  bool withAndroidN = false,
  bool withBuildTools = true,
  bool withPlatformTools = true,
  bool withSdkManager = true,
}) {
  platform ??= FakePlatform();
  final Directory dir = fileSystem.systemTempDirectory.createTempSync(directoryName);
  final exe = platform.isWindows ? '.exe' : '';
  final bat = platform.isWindows ? '.bat' : '';

  void createDir(Directory dir, String path) {
    final Directory directory = dir.fileSystem.directory(dir.fileSystem.path.join(dir.path, path));
    directory.createSync(recursive: true);
  }

  createDir(dir, 'licenses');

  if (withPlatformTools) {
    _createSdkFile(dir, 'platform-tools/adb$exe');
  }

  if (withBuildTools) {
    _createSdkFile(dir, 'build-tools/19.1.0/aapt$exe');
    _createSdkFile(dir, 'build-tools/22.0.1/aapt$exe');
    _createSdkFile(dir, 'build-tools/23.0.2/aapt$exe');
    if (withAndroidN) {
      _createSdkFile(dir, 'build-tools/24.0.0-preview/aapt$exe');
    }
  }

  _createSdkFile(dir, 'platforms/android-22/android.jar');
  _createSdkFile(dir, 'platforms/android-23/android.jar');
  if (withAndroidN) {
    _createSdkFile(dir, 'platforms/android-N/android.jar');
    _createSdkFile(dir, 'platforms/android-N/build.prop', contents: buildProp);
  }

  if (withSdkManager) {
    _createSdkFile(dir, 'cmdline-tools/latest/bin/sdkmanager$bat');
  }
  return dir;
}

const _buildProp = r'''
ro.build.version.incremental=1624448
ro.build.version.sdk=24
ro.build.version.codename=REL
''';
