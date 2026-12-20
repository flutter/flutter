// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:ffi' show Abi;

import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:file_testing/file_testing.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';

const kExecutable = 'foo';
const kPath1 = '/bar/bin/$kExecutable';
const kPath2 = '/another/bin/$kExecutable';
const kWindowsTarPath = r'C:\Windows\System32\tar.exe';

const kWhichSysctlCommand = FakeCommand(command: <String>['which', 'sysctl']);

// x64 host.
const kx64CheckCommand = FakeCommand(command: <String>['sysctl', 'hw.optional.arm64'], exitCode: 1);

// ARM host.
const kARMCheckCommand = FakeCommand(
  command: <String>['sysctl', 'hw.optional.arm64'],
  stdout: 'hw.optional.arm64: 1',
);

void main() {
  late FakeProcessManager fakeProcessManager;

  setUp(() {
    fakeProcessManager = FakeProcessManager.empty();
  });

  OperatingSystemUtils createOSUtils(Platform platform, {Abi? currentAbi, FileSystem? fileSystem}) {
    return OperatingSystemUtils(
      fileSystem: fileSystem ?? MemoryFileSystem.test(),
      logger: BufferLogger.test(),
      platform: platform,
      processManager: fakeProcessManager,
      currentAbi: currentAbi,
    );
  }

  group('which on POSIX', () {
    test('returns null when executable does not exist', () async {
      fakeProcessManager.addCommand(
        const FakeCommand(command: <String>['which', kExecutable], exitCode: 1),
      );
      final OperatingSystemUtils utils = createOSUtils(
        FakePlatform(environment: <String, String>{'PATH': '/bar/bin'}),
      );
      expect(utils.which(kExecutable), isNull);
      expect(fakeProcessManager, hasNoRemainingExpectations);
    });

    test('returns exactly one result', () async {
      fakeProcessManager.addCommand(
        const FakeCommand(command: <String>['which', 'foo'], stdout: kPath1),
      );
      final OperatingSystemUtils utils = createOSUtils(FakePlatform());
      expect(utils.which(kExecutable)!.path, kPath1);
    });

    test('returns all results for whichAll', () async {
      fakeProcessManager.addCommand(
        const FakeCommand(
          command: <String>['which', '-a', kExecutable],
          stdout: '$kPath1\n$kPath2',
        ),
      );
      final OperatingSystemUtils utils = createOSUtils(FakePlatform());
      final List<File> result = utils.whichAll(kExecutable);
      expect(result, hasLength(2));
      expect(result[0].path, kPath1);
      expect(result[1].path, kPath2);
    });

    group('without the which utility', () {
      setUp(() {
        fakeProcessManager.excludedExecutables.add('which');
      });

      test('checks executable candidates in PATH order', () {
        fakeProcessManager.excludedExecutables.add('/skip/bin/$kExecutable');
        final OperatingSystemUtils utils = createOSUtils(
          FakePlatform(environment: <String, String>{'PATH': '/skip/bin:/bar/bin:/another/bin'}),
        );

        expect(utils.which(kExecutable)?.path, kPath1);
        expect(utils.whichAll(kExecutable).map((File file) => file.path), <String>[kPath1, kPath2]);
      });

      test('returns no matches when the executable is missing', () {
        fakeProcessManager.excludedExecutables.add(kPath1);
        final OperatingSystemUtils utils = createOSUtils(
          FakePlatform(environment: <String, String>{'PATH': '/bar/bin'}),
        );

        expect(utils.which(kExecutable), isNull);
        expect(utils.whichAll(kExecutable), isEmpty);
      });

      test('returns no matches for an empty PATH', () {
        final platform = FakePlatform(environment: <String, String>{'PATH': ''});
        expect(createOSUtils(platform).whichAll(kExecutable), isEmpty);
      });

      test('checks an explicit path only once', () {
        final OperatingSystemUtils utils = createOSUtils(
          FakePlatform(environment: <String, String>{'PATH': '/bar/bin:/another/bin'}),
        );

        expect(utils.whichAll(kPath1).single.path, kPath1);
        expect(utils.whichAll('bar/bin/$kExecutable').single.path, kPath1);
      });

      test('resolves relative PATH entries against the working directory', () {
        final fs = MemoryFileSystem.test();
        fs.currentDirectory = fs.directory('/bar')..createSync();
        final OperatingSystemUtils utils = createOSUtils(
          FakePlatform(environment: <String, String>{'PATH': 'bin:/another/bin'}),
          fileSystem: fs,
        );

        expect(utils.which(kExecutable)?.path, kPath1);
      });
    });
  });

  group('which on Windows', () {
    test('throws tool exit if where.exe cannot be run', () async {
      fakeProcessManager.excludedExecutables.add('where');

      final utils = OperatingSystemUtils(
        fileSystem: MemoryFileSystem.test(),
        logger: BufferLogger.test(),
        platform: FakePlatform(operatingSystem: 'windows'),
        processManager: fakeProcessManager,
      );

      expect(() => utils.which(kExecutable), throwsToolExit());
    });

    test('returns null when executable does not exist', () async {
      fakeProcessManager.addCommand(
        const FakeCommand(command: <String>['where', kExecutable], exitCode: 1),
      );

      final OperatingSystemUtils utils = createOSUtils(FakePlatform(operatingSystem: 'windows'));
      expect(utils.which(kExecutable), isNull);
    });

    test('returns exactly one result', () async {
      fakeProcessManager.addCommand(
        const FakeCommand(command: <String>['where', 'foo'], stdout: '$kPath1\n$kPath2'),
      );
      final OperatingSystemUtils utils = createOSUtils(FakePlatform(operatingSystem: 'windows'));
      expect(utils.which(kExecutable)!.path, kPath1);
    });

    test('returns all results for whichAll', () async {
      fakeProcessManager.addCommand(
        const FakeCommand(command: <String>['where', kExecutable], stdout: '$kPath1\n$kPath2'),
      );
      final OperatingSystemUtils utils = createOSUtils(FakePlatform(operatingSystem: 'windows'));
      final List<File> result = utils.whichAll(kExecutable);
      expect(result, hasLength(2));
      expect(result[0].path, kPath1);
      expect(result[1].path, kPath2);
    });
  });

  group('host platform', () {
    test('Windows x64', () async {
      final OperatingSystemUtils utils = createOSUtils(
        FakePlatform(operatingSystem: 'windows'),
        currentAbi: Abi.windowsX64,
      );
      expect(utils.hostPlatform, HostPlatform.windows_x64);
    });

    test('Windows ARM64', () async {
      final OperatingSystemUtils utils = createOSUtils(
        FakePlatform(operatingSystem: 'windows'),
        currentAbi: Abi.windowsArm64,
      );
      expect(utils.hostPlatform, HostPlatform.windows_arm64);
    });

    test('Linux x64', () async {
      final OperatingSystemUtils utils = createOSUtils(FakePlatform(), currentAbi: Abi.linuxX64);
      expect(utils.hostPlatform, HostPlatform.linux_x64);
    });

    test('Linux ARM64', () async {
      final OperatingSystemUtils utils = createOSUtils(FakePlatform(), currentAbi: Abi.linuxArm64);
      expect(utils.hostPlatform, HostPlatform.linux_arm64);
    });

    test('Linux RISCV64', () async {
      final OperatingSystemUtils utils = createOSUtils(
        FakePlatform(),
        currentAbi: Abi.linuxRiscv64,
      );
      expect(utils.hostPlatform, HostPlatform.linux_riscv64);
    });

    test('macOS x64', () async {
      fakeProcessManager.addCommands(<FakeCommand>[kWhichSysctlCommand, kx64CheckCommand]);
      final OperatingSystemUtils utils = createOSUtils(
        FakePlatform(operatingSystem: 'macos'),
        currentAbi: Abi.macosX64,
      );
      expect(utils.hostPlatform, HostPlatform.darwin_x64);
    });

    test('macOS ARM64', () async {
      fakeProcessManager.addCommands(<FakeCommand>[kWhichSysctlCommand, kARMCheckCommand]);
      final OperatingSystemUtils utils = createOSUtils(
        FakePlatform(operatingSystem: 'macos'),
        currentAbi: Abi.macosArm64,
      );
      expect(utils.hostPlatform, HostPlatform.darwin_arm64);
    });

    test('macOS ARM64 with FLUTTER_HOST_ARCH=x64 override', () async {
      final OperatingSystemUtils utils = createOSUtils(
        FakePlatform(
          operatingSystem: 'macos',
          environment: <String, String>{'FLUTTER_HOST_ARCH': 'x64'},
        ),
        currentAbi: Abi.macosArm64,
      );
      expect(utils.hostPlatform, HostPlatform.darwin_x64);
    });

    test('macOS x64 with FLUTTER_HOST_ARCH=arm64 override', () async {
      final OperatingSystemUtils utils = createOSUtils(
        FakePlatform(
          operatingSystem: 'macos',
          environment: <String, String>{'FLUTTER_HOST_ARCH': 'arm64'},
        ),
        currentAbi: Abi.macosX64,
      );
      expect(utils.hostPlatform, HostPlatform.darwin_arm64);
    });

    test('Linux x64 with FLUTTER_HOST_ARCH=arm64 override', () async {
      final OperatingSystemUtils utils = createOSUtils(
        FakePlatform(environment: <String, String>{'FLUTTER_HOST_ARCH': 'arm64'}),
        currentAbi: Abi.linuxX64,
      );
      expect(utils.hostPlatform, HostPlatform.linux_arm64);
    });

    test('FLUTTER_HOST_ARCH override is case-insensitive', () async {
      final OperatingSystemUtils utils = createOSUtils(
        FakePlatform(environment: <String, String>{'FLUTTER_HOST_ARCH': 'ARM64'}),
        currentAbi: Abi.linuxX64,
      );
      expect(utils.hostPlatform, HostPlatform.linux_arm64);
    });

    test('unrecognized FLUTTER_HOST_ARCH override is ignored', () async {
      final OperatingSystemUtils utils = createOSUtils(
        FakePlatform(environment: <String, String>{'FLUTTER_HOST_ARCH': 'sparc'}),
        currentAbi: Abi.linuxX64,
      );
      expect(utils.hostPlatform, HostPlatform.linux_x64);
    });

    test('hostPlatformOverride property takes precedence', () async {
      final OperatingSystemUtils utils = createOSUtils(
        FakePlatform(operatingSystem: 'macos'),
        currentAbi: Abi.macosArm64,
      );
      utils.hostPlatformOverride = HostPlatform.darwin_x64;
      expect(utils.hostPlatform, HostPlatform.darwin_x64);
    });

    test('unsupported throws', () async {
      final OperatingSystemUtils utils = createOSUtils(FakePlatform(), currentAbi: Abi.androidArm);
      expect(() => utils.hostPlatform, throwsUnsupportedError);
    });

    test('macOS ARM name', () async {
      fakeProcessManager.addCommands(<FakeCommand>[
        const FakeCommand(command: <String>['sw_vers', '-productName'], stdout: 'product'),
        const FakeCommand(command: <String>['sw_vers', '-productVersion'], stdout: 'version'),
        const FakeCommand(command: <String>['sw_vers', '-buildVersion'], stdout: 'build'),
        const FakeCommand(command: <String>['uname', '-m'], stdout: 'arm64'),
        kWhichSysctlCommand,
        kARMCheckCommand,
      ]);

      final OperatingSystemUtils utils = createOSUtils(
        FakePlatform(operatingSystem: 'macos'),
        currentAbi: Abi.macosArm64,
      );
      expect(utils.name, 'product version build darwin-arm64');
    });

    test('macOS ARM on Rosetta name', () async {
      fakeProcessManager.addCommands(<FakeCommand>[
        const FakeCommand(command: <String>['sw_vers', '-productName'], stdout: 'product'),
        const FakeCommand(command: <String>['sw_vers', '-productVersion'], stdout: 'version'),
        const FakeCommand(command: <String>['sw_vers', '-buildVersion'], stdout: 'build'),
        const FakeCommand(
          command: <String>['uname', '-m'],
          stdout: 'x86_64', // Running on Rosetta
        ),
        kWhichSysctlCommand,
        kARMCheckCommand,
      ]);

      final OperatingSystemUtils utils = createOSUtils(
        FakePlatform(operatingSystem: 'macos'),
        currentAbi: Abi.macosArm64,
      );
      expect(utils.name, 'product version build darwin-arm64 (Rosetta)');
    });

    test('macOS x86 name', () async {
      fakeProcessManager.addCommands(<FakeCommand>[
        const FakeCommand(command: <String>['sw_vers', '-productName'], stdout: 'product'),
        const FakeCommand(command: <String>['sw_vers', '-productVersion'], stdout: 'version'),
        const FakeCommand(command: <String>['sw_vers', '-buildVersion'], stdout: 'build'),
        const FakeCommand(command: <String>['uname', '-m'], stdout: 'x86_64'),
        kWhichSysctlCommand,
        kx64CheckCommand,
      ]);

      final OperatingSystemUtils utils = createOSUtils(
        FakePlatform(operatingSystem: 'macos'),
        currentAbi: Abi.macosX64,
      );
      expect(utils.name, 'product version build darwin-x64');
    });

    test('Windows name', () async {
      fakeProcessManager.addCommands(<FakeCommand>[
        const FakeCommand(command: <String>['ver'], stdout: 'version'),
      ]);

      final OperatingSystemUtils utils = createOSUtils(FakePlatform(operatingSystem: 'windows'));
      expect(utils.name, 'version');
    });

    test('Linux name', () async {
      const fakeOsRelease = '''
      NAME="Name"
      ID=id
      ID_LIKE=id_like
      BUILD_ID=build_id
      PRETTY_NAME="Pretty Name"
      ANSI_COLOR="ansi color"
      HOME_URL="https://home.url/"
      DOCUMENTATION_URL="https://documentation.url/"
      SUPPORT_URL="https://support.url/"
      BUG_REPORT_URL="https://bug.report.url/"
      LOGO=logo
      ''';
      final FileSystem fileSystem = MemoryFileSystem.test();
      fileSystem.directory('/etc').createSync();
      fileSystem.file('/etc/os-release').writeAsStringSync(fakeOsRelease);

      final utils = OperatingSystemUtils(
        fileSystem: fileSystem,
        logger: BufferLogger.test(),
        platform: FakePlatform(
          operatingSystemVersion: 'Linux 1.2.3-abcd #1 SMP PREEMPT Sat Jan 1 00:00:00 UTC 2000',
        ),
        processManager: fakeProcessManager,
      );
      expect(utils.name, 'Pretty Name 1.2.3-abcd');
    });

    test('Linux name reads from "/usr/lib/os-release" if "/etc/os-release" is missing', () async {
      const fakeOsRelease = '''
      NAME="Name"
      ID=id
      ID_LIKE=id_like
      BUILD_ID=build_id
      PRETTY_NAME="Pretty Name"
      ANSI_COLOR="ansi color"
      HOME_URL="https://home.url/"
      DOCUMENTATION_URL="https://documentation.url/"
      SUPPORT_URL="https://support.url/"
      BUG_REPORT_URL="https://bug.report.url/"
      LOGO=logo
      ''';
      final FileSystem fileSystem = MemoryFileSystem.test();
      fileSystem.directory('/usr/lib').createSync(recursive: true);
      fileSystem.file('/usr/lib/os-release').writeAsStringSync(fakeOsRelease);

      expect(fileSystem.file('/etc/os-release').existsSync(), false);

      final utils = OperatingSystemUtils(
        fileSystem: fileSystem,
        logger: BufferLogger.test(),
        platform: FakePlatform(
          operatingSystemVersion: 'Linux 1.2.3-abcd #1 SMP PREEMPT Sat Jan 1 00:00:00 UTC 2000',
        ),
        processManager: fakeProcessManager,
      );
      expect(utils.name, 'Pretty Name 1.2.3-abcd');
    });

    test('Linux name when reading "/etc/os-release" fails', () async {
      final handler = FileExceptionHandler();
      final FileSystem fileSystem = MemoryFileSystem.test(opHandle: handler.opHandle);

      fileSystem.directory('/etc').createSync();
      final File osRelease = fileSystem.file('/etc/os-release');

      handler.addError(osRelease, FileSystemOp.read, const FileSystemException());

      final utils = OperatingSystemUtils(
        fileSystem: fileSystem,
        logger: BufferLogger.test(),
        platform: FakePlatform(
          operatingSystemVersion: 'Linux 1.2.3-abcd #1 SMP PREEMPT Sat Jan 1 00:00:00 UTC 2000',
        ),
        processManager: fakeProcessManager,
      );
      expect(utils.name, 'Linux 1.2.3-abcd');
    });

    test('Linux name omits kernel release if undefined', () async {
      const fakeOsRelease = '''
      NAME="Name"
      ID=id
      ID_LIKE=id_like
      BUILD_ID=build_id
      PRETTY_NAME="Pretty Name"
      ANSI_COLOR="ansi color"
      HOME_URL="https://home.url/"
      DOCUMENTATION_URL="https://documentation.url/"
      SUPPORT_URL="https://support.url/"
      BUG_REPORT_URL="https://bug.report.url/"
      LOGO=logo
      ''';
      final FileSystem fileSystem = MemoryFileSystem.test();
      fileSystem.directory('/etc').createSync();
      fileSystem.file('/etc/os-release').writeAsStringSync(fakeOsRelease);

      final utils = OperatingSystemUtils(
        fileSystem: fileSystem,
        logger: BufferLogger.test(),
        platform: FakePlatform(operatingSystemVersion: 'undefinedOperatingSystemVersion'),
        processManager: fakeProcessManager,
      );
      expect(utils.name, 'Pretty Name');
    });

    group('unzip on Windows', () {
      const tarResolutionCases = <(String, Map<String, String>, String)>[
        (
          'resolves tar using SYSTEMROOT over WINDIR',
          <String, String>{'SYSTEMROOT': r'D:\Windows', 'WINDIR': r'E:\WinNT'},
          r'D:\Windows\System32\tar.exe',
        ),
        (
          'resolves tar using WINDIR fallback when SYSTEMROOT is unset',
          <String, String>{'WINDIR': r'E:\WinNT'},
          r'E:\WinNT\System32\tar.exe',
        ),
        (
          r'resolves tar using default C:\Windows fallback when SYSTEMROOT and WINDIR are unset',
          <String, String>{},
          kWindowsTarPath,
        ),
      ];
      for (final (String description, Map<String, String> environment, String expectedTarPath)
          in tarResolutionCases) {
        test(description, () {
          final FileSystem fileSystem = MemoryFileSystem.test(style: FileSystemStyle.windows);
          final Directory targetDirectory = fileSystem.directory('output')
            ..createSync(recursive: true);
          final File fakeZipFile = fileSystem.file('archive.zip')..createSync();
          fakeProcessManager.addCommand(
            FakeCommand(
              command: <String>[
                expectedTarPath,
                '-xf',
                fakeZipFile.path,
                '-C',
                targetDirectory.path,
              ],
            ),
          );

          final OperatingSystemUtils utils = createOSUtils(
            FakePlatform(operatingSystem: 'windows', environment: environment),
            fileSystem: fileSystem,
          );
          utils.unzip(fakeZipFile, targetDirectory);
          expect(fakeProcessManager, hasNoRemainingExpectations);
        });
      }

      test('creates target directory if it does not exist', () {
        final FileSystem fileSystem = MemoryFileSystem.test(style: FileSystemStyle.windows);
        final Directory targetDirectory = fileSystem.directory('nonexistent_output');
        expect(targetDirectory.existsSync(), isFalse);
        final File fakeZipFile = fileSystem.file('archive.zip')..createSync();
        fakeProcessManager.addCommand(
          FakeCommand(
            command: <String>[kWindowsTarPath, '-xf', fakeZipFile.path, '-C', targetDirectory.path],
          ),
        );

        final OperatingSystemUtils utils = createOSUtils(
          FakePlatform(operatingSystem: 'windows'),
          fileSystem: fileSystem,
        );
        utils.unzip(fakeZipFile, targetDirectory);
        expect(targetDirectory.existsSync(), isTrue);
        expect(fakeProcessManager, hasNoRemainingExpectations);
      });

      test('throws ToolExit when tar is not available', () {
        final FileSystem fileSystem = MemoryFileSystem.test(style: FileSystemStyle.windows);
        final Directory targetDirectory = fileSystem.directory('output');
        final File fakeZipFile = fileSystem.file('archive.zip')..createSync();
        fakeProcessManager.excludedExecutables.add(kWindowsTarPath);

        final OperatingSystemUtils utils = createOSUtils(
          FakePlatform(operatingSystem: 'windows'),
          fileSystem: fileSystem,
        );
        expect(
          () => utils.unzip(fakeZipFile, targetDirectory),
          throwsToolExit(
            message: 'Unable to find "$kWindowsTarPath". Unable to extract ${fakeZipFile.path}.',
          ),
        );
        expect(targetDirectory.existsSync(), isFalse);
      });

      test('never passes -P or --absolute-paths to tar', () {
        final FileSystem fileSystem = MemoryFileSystem.test(style: FileSystemStyle.windows);
        final Directory targetDirectory = fileSystem.directory('output')
          ..createSync(recursive: true);
        final File fakeZipFile = fileSystem.file('archive.zip')..createSync();
        // Passing -P or --absolute-paths disables bsdtar's '..' and leading-slash
        // rejection (zip-slip protection, see https://github.com/flutter/flutter/issues/185794).
        fakeProcessManager.addCommand(
          FakeCommand(
            command: <String>[kWindowsTarPath, '-xf', fakeZipFile.path, '-C', targetDirectory.path],
          ),
        );

        final OperatingSystemUtils utils = createOSUtils(
          FakePlatform(operatingSystem: 'windows'),
          fileSystem: fileSystem,
        );
        utils.unzip(fakeZipFile, targetDirectory);
        expect(fakeProcessManager, hasNoRemainingExpectations);
      });
    });

    group('unpack on Windows', () {
      test('unpacks with tar when tar is available', () {
        final FileSystem fileSystem = MemoryFileSystem.test(style: FileSystemStyle.windows);
        final Directory targetDirectory = fileSystem.directory('output')
          ..createSync(recursive: true);
        final File fakeTarFile = fileSystem.file('archive.tar.gz')..createSync();
        fakeProcessManager.addCommand(
          FakeCommand(
            command: <String>[kWindowsTarPath, '-xf', fakeTarFile.path, '-C', targetDirectory.path],
          ),
        );

        final OperatingSystemUtils utils = createOSUtils(
          FakePlatform(operatingSystem: 'windows'),
          fileSystem: fileSystem,
        );
        utils.unpack(fakeTarFile, targetDirectory);
        expect(fakeProcessManager, hasNoRemainingExpectations);
      });

      test('creates target directory if it does not exist', () {
        final FileSystem fileSystem = MemoryFileSystem.test(style: FileSystemStyle.windows);
        final Directory targetDirectory = fileSystem.directory('nonexistent_output');
        expect(targetDirectory.existsSync(), isFalse);
        final File fakeTarFile = fileSystem.file('archive.tar.gz')..createSync();
        fakeProcessManager.addCommand(
          FakeCommand(
            command: <String>[kWindowsTarPath, '-xf', fakeTarFile.path, '-C', targetDirectory.path],
          ),
        );

        final OperatingSystemUtils utils = createOSUtils(
          FakePlatform(operatingSystem: 'windows'),
          fileSystem: fileSystem,
        );
        utils.unpack(fakeTarFile, targetDirectory);
        expect(targetDirectory.existsSync(), isTrue);
        expect(fakeProcessManager, hasNoRemainingExpectations);
      });

      test('throws ToolExit when tar is not available', () {
        final FileSystem fileSystem = MemoryFileSystem.test(style: FileSystemStyle.windows);
        final Directory targetDirectory = fileSystem.directory('output');
        final File fakeTarFile = fileSystem.file('archive.tar.gz')..createSync();
        fakeProcessManager.excludedExecutables.add(kWindowsTarPath);

        final OperatingSystemUtils utils = createOSUtils(
          FakePlatform(operatingSystem: 'windows'),
          fileSystem: fileSystem,
        );
        expect(
          () => utils.unpack(fakeTarFile, targetDirectory),
          throwsToolExit(
            message: 'Unable to find "$kWindowsTarPath". Unable to extract ${fakeTarFile.path}.',
          ),
        );
        expect(targetDirectory.existsSync(), isFalse);
      });

      test('never passes -P or --absolute-paths to tar', () {
        final FileSystem fileSystem = MemoryFileSystem.test(style: FileSystemStyle.windows);
        final Directory targetDirectory = fileSystem.directory('output')
          ..createSync(recursive: true);
        final File fakeTarFile = fileSystem.file('archive.tar.gz')..createSync();
        // Passing -P or --absolute-paths disables bsdtar's '..' and leading-slash
        // rejection (zip-slip protection, see https://github.com/flutter/flutter/issues/185794).
        fakeProcessManager.addCommand(
          FakeCommand(
            command: <String>[kWindowsTarPath, '-xf', fakeTarFile.path, '-C', targetDirectory.path],
          ),
        );

        final OperatingSystemUtils utils = createOSUtils(
          FakePlatform(operatingSystem: 'windows'),
          fileSystem: fileSystem,
        );
        utils.unpack(fakeTarFile, targetDirectory);
        expect(fakeProcessManager, hasNoRemainingExpectations);
      });
    });
  });

  group('HostPlatform.fromOsAndArch', () {
    test('maps supported OS and architecture combinations', () {
      expect(HostPlatform.fromOsAndArch('macos', 'x64'), HostPlatform.darwin_x64);
      expect(HostPlatform.fromOsAndArch('macos', 'arm64'), HostPlatform.darwin_arm64);
      expect(HostPlatform.fromOsAndArch('linux', 'x64'), HostPlatform.linux_x64);
      expect(HostPlatform.fromOsAndArch('linux', 'arm64'), HostPlatform.linux_arm64);
      expect(HostPlatform.fromOsAndArch('linux', 'riscv64'), HostPlatform.linux_riscv64);
      expect(HostPlatform.fromOsAndArch('windows', 'x64'), HostPlatform.windows_x64);
      expect(HostPlatform.fromOsAndArch('windows', 'arm64'), HostPlatform.windows_arm64);
    });

    test('matches the architecture case-insensitively', () {
      expect(HostPlatform.fromOsAndArch('macos', 'ARM64'), HostPlatform.darwin_arm64);
    });

    test('returns null for unsupported combinations', () {
      expect(HostPlatform.fromOsAndArch('macos', 'riscv64'), isNull);
      expect(HostPlatform.fromOsAndArch('fuchsia', 'x64'), isNull);
      expect(HostPlatform.fromOsAndArch('linux', 'sparc'), isNull);
    });
  });

  test('If unzip fails, include stderr in exception text', () {
    const exceptionMessage = 'Something really bad happened.';
    final handler = FileExceptionHandler();
    final FileSystem fileSystem = MemoryFileSystem.test(opHandle: handler.opHandle);

    fakeProcessManager.addCommand(
      const FakeCommand(
        command: <String>['unzip', '-o', '-q', 'bar.zip', '-d', 'foo'],
        exitCode: 1,
        stderr: exceptionMessage,
      ),
    );

    final Directory foo = fileSystem.directory('foo')..createSync();
    final File bar = fileSystem.file('bar.zip')..createSync();
    handler.addError(bar, FileSystemOp.read, const FileSystemException(exceptionMessage));

    final osUtils = OperatingSystemUtils(
      fileSystem: fileSystem,
      logger: BufferLogger.test(),
      platform: FakePlatform(),
      processManager: fakeProcessManager,
    );

    expect(() => osUtils.unzip(bar, foo), throwsProcessException(message: exceptionMessage));
  });

  group('unzip on macOS', () {
    test('falls back to unzip when rsync cannot run', () {
      final FileSystem fileSystem = MemoryFileSystem.test();
      fakeProcessManager.excludedExecutables.add('rsync');

      final logger = BufferLogger.test();
      final macOSUtils = OperatingSystemUtils(
        fileSystem: fileSystem,
        logger: logger,
        platform: FakePlatform(operatingSystem: 'macos'),
        processManager: fakeProcessManager,
      );

      final Directory targetDirectory = fileSystem.currentDirectory;
      fakeProcessManager.addCommand(
        FakeCommand(command: <String>['unzip', '-o', '-q', 'foo.zip', '-d', targetDirectory.path]),
      );

      macOSUtils.unzip(fileSystem.file('foo.zip'), targetDirectory);
      expect(fakeProcessManager, hasNoRemainingExpectations);
      expect(logger.traceText, contains('Unable to find rsync'));
    });

    test('unzip and rsyncs', () {
      final FileSystem fileSystem = MemoryFileSystem.test();

      final macOSUtils = OperatingSystemUtils(
        fileSystem: fileSystem,
        logger: BufferLogger.test(),
        platform: FakePlatform(operatingSystem: 'macos'),
        processManager: fakeProcessManager,
      );

      final Directory targetDirectory = fileSystem.currentDirectory;
      final Directory tempDirectory = fileSystem.systemTempDirectory.childDirectory(
        'flutter_foo.zip.rand0',
      );
      fakeProcessManager.addCommands(<FakeCommand>[
        FakeCommand(
          command: <String>['unzip', '-o', '-q', 'foo.zip', '-d', tempDirectory.path],
          onRun: (_) {
            expect(tempDirectory, exists);
            tempDirectory.childDirectory('dirA').childFile('fileA').createSync(recursive: true);
            tempDirectory.childDirectory('dirB').childFile('fileB').createSync(recursive: true);
          },
        ),
        FakeCommand(
          command: <String>[
            'rsync',
            '-8',
            '-av',
            '--delete',
            tempDirectory.childDirectory('dirA').path,
            targetDirectory.path,
          ],
        ),
        FakeCommand(
          command: <String>[
            'rsync',
            '-8',
            '-av',
            '--delete',
            tempDirectory.childDirectory('dirB').path,
            targetDirectory.path,
          ],
        ),
      ]);

      macOSUtils.unzip(fileSystem.file('foo.zip'), fileSystem.currentDirectory);
      expect(fakeProcessManager, hasNoRemainingExpectations);
      expect(tempDirectory, isNot(exists));
    });
  });

  group('display an install message when unzip cannot be run', () {
    test('Linux', () {
      final FileSystem fileSystem = MemoryFileSystem.test();
      fakeProcessManager.excludedExecutables.add('unzip');

      final linuxOsUtils = OperatingSystemUtils(
        fileSystem: fileSystem,
        logger: BufferLogger.test(),
        platform: FakePlatform(),
        processManager: fakeProcessManager,
      );

      expect(
        () => linuxOsUtils.unzip(fileSystem.file('foo.zip'), fileSystem.currentDirectory),
        throwsToolExit(
          message:
              'Missing "unzip" tool. Unable to extract foo.zip.\n'
              'Consider running "sudo apt-get install unzip".',
        ),
      );
    });

    test('macOS', () {
      final FileSystem fileSystem = MemoryFileSystem.test();
      fakeProcessManager.excludedExecutables.add('unzip');

      final macOSUtils = OperatingSystemUtils(
        fileSystem: fileSystem,
        logger: BufferLogger.test(),
        platform: FakePlatform(operatingSystem: 'macos'),
        processManager: fakeProcessManager,
      );

      expect(
        () => macOSUtils.unzip(fileSystem.file('foo.zip'), fileSystem.currentDirectory),
        throwsToolExit(
          message:
              'Missing "unzip" tool. Unable to extract foo.zip.\n'
              'Consider running "brew install unzip".',
        ),
      );
    });

    test('unknown OS', () {
      final FileSystem fileSystem = MemoryFileSystem.test();
      fakeProcessManager.excludedExecutables.add('unzip');

      final unknownOsUtils = OperatingSystemUtils(
        fileSystem: fileSystem,
        logger: BufferLogger.test(),
        platform: FakePlatform(operatingSystem: 'fuchsia'),
        processManager: fakeProcessManager,
      );

      expect(
        () => unknownOsUtils.unzip(fileSystem.file('foo.zip'), fileSystem.currentDirectory),
        throwsToolExit(
          message:
              'Missing "unzip" tool. Unable to extract foo.zip.\n'
              'Please install unzip.',
        ),
      );
    });
  });

  test('directory size', () {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final osUtils = OperatingSystemUtils(
      fileSystem: fileSystem,
      logger: BufferLogger.test(),
      platform: FakePlatform(operatingSystem: 'fuchsia'),
      processManager: fakeProcessManager,
    );

    final Directory directory = fileSystem.systemTempDirectory.childDirectory('test_directory');
    directory.createSync();
    directory.childFile('file1.txt').writeAsBytesSync(List<int>.filled(10, 0));
    directory.childFile('file2.txt').writeAsBytesSync(List<int>.filled(20, 0));
    final Directory subDirectory = directory.childDirectory('sub_directory');
    subDirectory.createSync();
    subDirectory.childFile('file3.txt').writeAsBytesSync(List<int>.filled(15, 0));

    expect(osUtils.getDirectorySize(directory), equals(10 + 20 + 15));
  });

  test('stream compression level', () {
    expect(OperatingSystemUtils.gzipLevel1.level, equals(1));
  });
}
