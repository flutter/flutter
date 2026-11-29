// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/memory.dart';
import 'package:flutter_tools/src/android/android_studio.dart';
import 'package:flutter_tools/src/base/common.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/version.dart';
import 'package:flutter_tools/src/ios/plist_parser.dart';
import 'package:test/fake.dart';

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';

/// Concrete test implementation of [AndroidStudioContext].
class _TestAndroidStudioContext({
  @override required final Config config,
  @override required final FileSystemUtils fileSystemUtils,
  @override required final FileSystem fs,
  @override required final Logger logger,
  @override required final Platform platform,
  @override required final PlistParser plistParser,
  @override required final ProcessManager processManager,
  @override required final ProcessUtils processUtils,
}) implements AndroidStudioContext;

AndroidStudioContext _createAndroidStudioContext({
  Config? config,
  required FileSystem fs,
  Logger? logger,
  Platform? platform,
  PlistParser? plistParser,
  ProcessManager? processManager,
}) {
  final Logger resolvedLogger = logger ?? BufferLogger.test();
  final Platform resolvedPlatform = platform ?? FakePlatform();
  final ProcessManager resolvedProcessManager = processManager ?? FakeProcessManager.any();
  return _TestAndroidStudioContext(
    config: config ?? Config.test(),
    fileSystemUtils: FileSystemUtils(fileSystem: fs, platform: resolvedPlatform),
    fs: fs,
    logger: resolvedLogger,
    platform: resolvedPlatform,
    plistParser:
        plistParser ??
        PlistParser(fileSystem: fs, logger: resolvedLogger, processManager: resolvedProcessManager),
    processManager: resolvedProcessManager,
    processUtils: ProcessUtils(processManager: resolvedProcessManager, logger: resolvedLogger),
  );
}

void main() {
  group('installation detection on MacOS', () {
    const homeMac = '/Users/me';

    const macStudioInfoPlist3_3 = <String, Object>{
      'CFBundleGetInfoString': 'Android Studio 3.3, build AI-182.5107.16.33.5199772. Copyright JetBrains s.r.o., (c) 2000-2018',
      'CFBundleShortVersionString': '3.3',
      'CFBundleVersion': 'AI-182.5107.16.33.5199772',
      'JVMOptions': <String, Object>{
        'Properties': <String, Object>{
          'idea.paths.selector': 'AndroidStudio3.3',
          'idea.platform.prefix': 'AndroidStudio',
        },
      },
    };

    const macStudioInfoPlist4_1 = <String, Object>{
      'CFBundleGetInfoString': 'Android Studio 4.1, build AI-201.8743.12.41.6858069. Copyright JetBrains s.r.o., (c) 2000-2020',
      'CFBundleShortVersionString': '4.1',
      'CFBundleVersion': 'AI-201.8743.12.41.6858069',
      'JVMOptions': <String, Object>{
        'Properties': <String, Object>{
          'idea.vendor.name': 'Google',
          'idea.paths.selector': 'AndroidStudio4.1',
          'idea.platform.prefix': 'AndroidStudio',
        },
      },
    };

    const macStudioInfoPlist2020_3 = <String, Object>{
      'CFBundleGetInfoString': 'Android Studio 2020.3, build AI-203.7717.56.2031.7583922. Copyright JetBrains s.r.o., (c) 2000-2021',
      'CFBundleShortVersionString': '2020.3',
      'CFBundleVersion': 'AI-203.7717.56.2031.7583922',
      'JVMOptions': <String, Object>{
        'Properties': <String, Object>{
          'idea.vendor.name': 'Google',
          'idea.paths.selector': 'AndroidStudio2020.3',
          'idea.platform.prefix': 'AndroidStudio',
        },
      },
    };

    const macStudioInfoPlist2022_1 = <String, Object>{
      'CFBundleGetInfoString': 'Android Studio 2022.1, build AI-221.6008.13.2211.9477386. Copyright JetBrains s.r.o., (c) 2000-2023',
      'CFBundleShortVersionString': '2022.1',
      'CFBundleVersion': 'AI-221.6008.13.2211.9477386',
      'JVMOptions': <String, Object>{
        'Properties': <String, Object>{
          'idea.vendor.name': 'Google',
          'idea.paths.selector': 'AndroidStudio2022.1',
          'idea.platform.prefix': 'AndroidStudio',
        },
      },
    };

    const macStudioInfoPlistEap_2022_3_1_11 = <String, Object>{
      'CFBundleGetInfoString': 'Android Studio EAP AI-223.8836.35.2231.9848316, build AI-223.8836.35.2231.9848316. Copyright JetBrains s.r.o., (c) 2000-2023',
      'CFBundleShortVersionString': 'EAP AI-223.8836.35.2231.9848316',
      'CFBundleVersion': 'AI-223.8836.35.2231.9848316',
      'JVMOptions': <String, Object>{
        'Properties': <String, Object>{
          'idea.vendor.name': 'Google',
          'idea.paths.selector': 'AndroidStudioPreview2022.3',
          'idea.platform.prefix': 'AndroidStudio',
        },
      },
    };

    late Config config;
    late FileSystem fileSystem;
    late BufferLogger logger;
    late Platform platform;
    late FakePlistUtils plistUtils;
    late FakeProcessManager processManager;

    setUp(() {
      config = Config.test();
      fileSystem = MemoryFileSystem.test();
      logger = BufferLogger.test();
      plistUtils = FakePlistUtils();
      platform = FakePlatform(
        operatingSystem: 'macos',
        environment: <String, String>{'HOME': homeMac},
      );
      processManager = FakeProcessManager.empty();
    });

    test('discovers Android Studio >=4.1 location', () {
      final String studioInApplicationPlistFolder = fileSystem.path.join(
        '/',
        'Application',
        'Android Studio.app',
        'Contents',
      );
      fileSystem.directory(studioInApplicationPlistFolder).createSync(recursive: true);

      final String plistFilePath = fileSystem.path.join(
        studioInApplicationPlistFolder,
        'Info.plist',
      );
      plistUtils.fileContents[plistFilePath] = macStudioInfoPlist4_1;
      processManager.addCommand(
        FakeCommand(
          command: <String>[
            fileSystem.path.join(
              studioInApplicationPlistFolder,
              'jre',
              'jdk',
              'Contents',
              'Home',
              'bin',
              'java',
            ),
            '-version',
          ],
          stderr: '123',
        ),
      );
      final AndroidStudio studio = AndroidStudio.fromMacOSBundle(
        fileSystem.directory(studioInApplicationPlistFolder).parent.path,
        context: _createAndroidStudioContext(
          plistParser: plistUtils,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: processManager,
        ),
      )!;

      expect(studio.version, equals(Version(4, 1, null)));
      expect(studio, isNotNull);
      expect(
        studio.pluginsPath,
        equals(
          fileSystem.path.join(
            homeMac,
            'Library',
            'Application Support',
            'Google',
            'AndroidStudio4.1',
          ),
        ),
      );
      expect(studio.validationMessages, <String>['Java version 123']);
    });

    test('discovers Android Studio >=2020.3 location', () {
      final String studioInApplicationPlistFolder = fileSystem.path.join(
        '/',
        'Application',
        'Android Studio.app',
        'Contents',
      );
      fileSystem.directory(studioInApplicationPlistFolder).createSync(recursive: true);

      final String plistFilePath = fileSystem.path.join(
        studioInApplicationPlistFolder,
        'Info.plist',
      );
      plistUtils.fileContents[plistFilePath] = macStudioInfoPlist2020_3;
      processManager.addCommand(
        FakeCommand(
          command: <String>[
            fileSystem.path.join(
              studioInApplicationPlistFolder,
              'jre',
              'Contents',
              'Home',
              'bin',
              'java',
            ),
            '-version',
          ],
          stderr: '123',
        ),
      );
      final AndroidStudio studio = AndroidStudio.fromMacOSBundle(
        fileSystem.directory(studioInApplicationPlistFolder).parent.path,
        context: _createAndroidStudioContext(
          plistParser: plistUtils,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: processManager,
        ),
      )!;

      expect(studio.version, equals(Version(2020, 3, null)));
      expect(studio, isNotNull);
      expect(
        studio.pluginsPath,
        equals(
          fileSystem.path.join(
            homeMac,
            'Library',
            'Application Support',
            'Google',
            'AndroidStudio2020.3',
          ),
        ),
      );
      expect(studio.validationMessages, <String>['Java version 123']);
    });

    test('discovers Android Studio <4.1 location', () {
      final String studioInApplicationPlistFolder = fileSystem.path.join(
        '/',
        'Application',
        'Android Studio.app',
        'Contents',
      );
      fileSystem.directory(studioInApplicationPlistFolder).createSync(recursive: true);

      final String plistFilePath = fileSystem.path.join(
        studioInApplicationPlistFolder,
        'Info.plist',
      );
      plistUtils.fileContents[plistFilePath] = macStudioInfoPlist3_3;
      processManager.addCommand(
        FakeCommand(
          command: <String>[
            fileSystem.path.join(
              studioInApplicationPlistFolder,
              'jre',
              'jdk',
              'Contents',
              'Home',
              'bin',
              'java',
            ),
            '-version',
          ],
          stderr: '123',
        ),
      );
      final AndroidStudio studio = AndroidStudio.fromMacOSBundle(
        fileSystem.directory(studioInApplicationPlistFolder).parent.path,
        context: _createAndroidStudioContext(
          plistParser: plistUtils,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: processManager,
        ),
      )!;

      expect(studio.version, equals(Version(3, 3, null)));
      expect(studio, isNotNull);
      expect(
        studio.pluginsPath,
        equals(fileSystem.path.join(homeMac, 'Library', 'Application Support', 'AndroidStudio3.3')),
      );
      expect(studio.validationMessages, <String>['Java version 123']);
    });

    test('pluginsPath returns null when version is unknown on macOS', () {
      const installPath = '/Applications/Android Studio.app/Contents';
      fileSystem.directory(installPath).createSync(recursive: true);
      final studio = AndroidStudio(
        installPath,
        context: _createAndroidStudioContext(
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: FakeProcessManager.any(),
        ),
      );
      expect(studio.version, isNull);
      expect(studio.pluginsPath, isNull);
    });

    test('discovers Android Studio EAP location', () {
      final String studioInApplicationPlistFolder = fileSystem.path.join(
        '/',
        'Application',
        'Android Studio with suffix.app',
        'Contents',
      );
      fileSystem.directory(studioInApplicationPlistFolder).createSync(recursive: true);

      final String plistFilePath = fileSystem.path.join(
        studioInApplicationPlistFolder,
        'Info.plist',
      );
      plistUtils.fileContents[plistFilePath] = macStudioInfoPlistEap_2022_3_1_11;
      processManager.addCommand(
        FakeCommand(
          command: <String>[
            fileSystem.path.join(
              studioInApplicationPlistFolder,
              'jbr',
              'Contents',
              'Home',
              'bin',
              'java',
            ),
            '-version',
          ],
          stderr: '123',
        ),
      );
      final AndroidStudio studio = AndroidStudio.fromMacOSBundle(
        fileSystem.directory(studioInApplicationPlistFolder).parent.path,
        context: _createAndroidStudioContext(
          plistParser: plistUtils,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: processManager,
        ),
      )!;

      expect(studio.version, equals(Version(2022, 3, 1)));
      expect(studio, isNotNull);
      expect(
        studio.pluginsPath,
        equals(
          fileSystem.path.join(
            homeMac,
            'Library',
            'Application Support',
            'Google',
            'AndroidStudioPreview2022.3',
          ),
        ),
      );
      expect(studio.validationMessages, <String>['Java version 123']);
    });

    test('does not discover Android Studio with JetBrainsToolboxApp wrapper', () {
      final String applicationPlistFolder = fileSystem.path.join(
        '/',
        'Applications',
        'Android Studio.app',
        'Contents',
      );
      fileSystem.directory(applicationPlistFolder).createSync(recursive: true);

      final String applicationsPlistFilePath = fileSystem.path.join(
        applicationPlistFolder,
        'Info.plist',
      );
      const jetbrainsInfoPlist = <String, Object>{'JetBrainsToolboxApp': 'ignored'};
      plistUtils.fileContents[applicationsPlistFilePath] = jetbrainsInfoPlist;

      final String homeDirectoryPlistFolder = fileSystem.path.join(
        homeMac,
        'Applications',
        'Android Studio.app',
        'Contents',
      );
      fileSystem.directory(homeDirectoryPlistFolder).createSync(recursive: true);

      final String homeDirectoryPlistFilePath = fileSystem.path.join(
        homeDirectoryPlistFolder,
        'Info.plist',
      );
      plistUtils.fileContents[homeDirectoryPlistFilePath] = macStudioInfoPlist2020_3;

      expect(
        AndroidStudio.allInstalled(
          context: _createAndroidStudioContext(
            plistParser: plistUtils,
            config: config,
            fs: fileSystem,
            logger: logger,
            platform: platform,
            processManager: FakeProcessManager.any(),
          ),
        ).length,
        1,
      );
    });

    test('discovers installation from Spotlight query', () {
      // One in expected location.
      final String studioInApplication = fileSystem.path.join(
        '/',
        'Application',
        'Android Studio.app',
      );
      final String studioInApplicationPlistFolder = fileSystem.path.join(
        studioInApplication,
        'Contents',
      );
      fileSystem.directory(studioInApplicationPlistFolder).createSync(recursive: true);
      final String plistFilePath = fileSystem.path.join(
        studioInApplicationPlistFolder,
        'Info.plist',
      );
      plistUtils.fileContents[plistFilePath] = macStudioInfoPlist4_1;

      // Two in random location only Spotlight knows about.
      final String randomLocation1 = fileSystem.path.join(
        '/',
        'random',
        'Android Studio Preview.app',
      );
      final String randomLocation1PlistFolder = fileSystem.path.join(randomLocation1, 'Contents');
      fileSystem.directory(randomLocation1PlistFolder).createSync(recursive: true);
      final String randomLocation1PlistPath = fileSystem.path.join(
        randomLocation1PlistFolder,
        'Info.plist',
      );
      plistUtils.fileContents[randomLocation1PlistPath] = macStudioInfoPlist4_1;

      final String randomLocation2 = fileSystem.path.join(
        '/',
        'random',
        'Android Studio with Blaze.app',
      );
      final String randomLocation2PlistFolder = fileSystem.path.join(randomLocation2, 'Contents');
      fileSystem.directory(randomLocation2PlistFolder).createSync(recursive: true);
      final String randomLocation2PlistPath = fileSystem.path.join(
        randomLocation2PlistFolder,
        'Info.plist',
      );
      plistUtils.fileContents[randomLocation2PlistPath] = macStudioInfoPlist4_1;

      // Spotlight finds the one known and two random installations.
      processManager.addCommands(<FakeCommand>[
        FakeCommand(
          command: const <String>['sh', '-c', kSpotlightMdfindCommand],
          stdout: '$randomLocation1\n$randomLocation2\n$studioInApplication',
        ),
      ]);

      // Results are de-duplicated, only 3 installed.
      expect(
        AndroidStudio.allInstalled(
          context: _createAndroidStudioContext(
            plistParser: plistUtils,
            config: config,
            fs: fileSystem,
            logger: logger,
            platform: platform,
            processManager: processManager,
          ),
        ).length,
        3,
      );
      expect(processManager, hasNoRemainingExpectations);
    });

    test('installation detection on MacOS gracefully handles unresponsive Spotlight query (issue #189177)', () {
      processManager.addCommands(<FakeCommand>[
        const FakeCommand(command: <String>['sh', '-c', kSpotlightMdfindCommand], exitCode: 137),
      ]);

      expect(
        AndroidStudio.allInstalled(
          context: _createAndroidStudioContext(
            plistParser: plistUtils,
            config: config,
            fs: fileSystem,
            logger: logger,
            platform: platform,
            processManager: processManager,
          ),
        ),
        isEmpty,
      );
      expect(processManager, hasNoRemainingExpectations);
    });

    test('finds latest valid install', () {
      final String applicationPlistFolder = fileSystem.path.join(
        '/',
        'Applications',
        'Android Studio.app',
        'Contents',
      );
      fileSystem.directory(applicationPlistFolder).createSync(recursive: true);

      final String applicationsPlistFilePath = fileSystem.path.join(
        applicationPlistFolder,
        'Info.plist',
      );
      plistUtils.fileContents[applicationsPlistFilePath] = macStudioInfoPlist3_3;

      final String homeDirectoryPlistFolder = fileSystem.path.join(
        homeMac,
        'Applications',
        'Android Studio.app',
        'Contents',
      );
      fileSystem.directory(homeDirectoryPlistFolder).createSync(recursive: true);

      final String homeDirectoryPlistFilePath = fileSystem.path.join(
        homeDirectoryPlistFolder,
        'Info.plist',
      );
      plistUtils.fileContents[homeDirectoryPlistFilePath] = macStudioInfoPlist4_1;

      expect(
        AndroidStudio.allInstalled(
          context: _createAndroidStudioContext(
            plistParser: plistUtils,
            config: config,
            fs: fileSystem,
            logger: logger,
            platform: platform,
            processManager: FakeProcessManager.any(),
          ),
        ).length,
        2,
      );
      expect(
        AndroidStudio.latestValid(
          context: _createAndroidStudioContext(
            plistParser: plistUtils,
            config: config,
            fs: fileSystem,
            logger: logger,
            platform: platform,
            processManager: FakeProcessManager.any(),
          ),
        )!.version,
        Version(4, 1, 0),
      );
    });

    test('extracts custom paths for directly downloaded Android Studio', () {
      final String studioInApplicationPlistFolder = fileSystem.path.join(
        '/',
        'Application',
        'Android Studio.app',
        'Contents',
      );
      fileSystem.directory(studioInApplicationPlistFolder).createSync(recursive: true);

      final String plistFilePath = fileSystem.path.join(
        studioInApplicationPlistFolder,
        'Info.plist',
      );
      plistUtils.fileContents[plistFilePath] = macStudioInfoPlist3_3;
      final AndroidStudio studio = AndroidStudio.fromMacOSBundle(
        fileSystem.directory(studioInApplicationPlistFolder).parent.path,
        context: _createAndroidStudioContext(
          plistParser: plistUtils,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: FakeProcessManager.any(),
        ),
      )!;
      expect(studio, isNotNull);
      expect(
        studio.pluginsPath,
        equals(fileSystem.path.join(homeMac, 'Library', 'Application Support', 'AndroidStudio3.3')),
      );
    });

    test('finds Android Studio 2020.3 bundled Java version', () {
      final String studioInApplicationPlistFolder = fileSystem.path.join(
        '/',
        'Application',
        'Android Studio.app',
        'Contents',
      );
      fileSystem.directory(studioInApplicationPlistFolder).createSync(recursive: true);

      final String plistFilePath = fileSystem.path.join(
        studioInApplicationPlistFolder,
        'Info.plist',
      );
      plistUtils.fileContents[plistFilePath] = macStudioInfoPlist2020_3;
      processManager.addCommand(
        FakeCommand(
          command: <String>[
            fileSystem.path.join(
              studioInApplicationPlistFolder,
              'jre',
              'Contents',
              'Home',
              'bin',
              'java',
            ),
            '-version',
          ],
          stderr: '123',
        ),
      );
      final AndroidStudio studio = AndroidStudio.fromMacOSBundle(
        fileSystem.directory(studioInApplicationPlistFolder).parent.path,
        context: _createAndroidStudioContext(
          plistParser: plistUtils,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: processManager,
        ),
      )!;

      expect(
        studio.javaPath,
        equals(fileSystem.path.join(studioInApplicationPlistFolder, 'jre', 'Contents', 'Home')),
      );
    });

    test('finds Android Studio 2022.1 bundled Java version', () {
      final String studioInApplicationPlistFolder = fileSystem.path.join(
        '/',
        'Application',
        'Android Studio.app',
        'Contents',
      );
      fileSystem.directory(studioInApplicationPlistFolder).createSync(recursive: true);

      final String plistFilePath = fileSystem.path.join(
        studioInApplicationPlistFolder,
        'Info.plist',
      );
      plistUtils.fileContents[plistFilePath] = macStudioInfoPlist2022_1;
      processManager.addCommand(
        FakeCommand(
          command: <String>[
            fileSystem.path.join(
              studioInApplicationPlistFolder,
              'jbr',
              'Contents',
              'Home',
              'bin',
              'java',
            ),
            '-version',
          ],
          stderr: '123',
        ),
      );
      final AndroidStudio studio = AndroidStudio.fromMacOSBundle(
        fileSystem.directory(studioInApplicationPlistFolder).parent.path,
        context: _createAndroidStudioContext(
          plistParser: plistUtils,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: processManager,
        ),
      )!;

      expect(
        studio.javaPath,
        equals(fileSystem.path.join(studioInApplicationPlistFolder, 'jbr', 'Contents', 'Home')),
      );
    });

    test('finds bundled Java version when Android Studio version is unknown by assuming the latest version', () {
      final String studioInApplicationPlistFolder = fileSystem.path.join(
        '/',
        'Application',
        'Android Studio.app',
        'Contents',
      );
      fileSystem.directory(studioInApplicationPlistFolder).createSync(recursive: true);

      final String plistFilePath = fileSystem.path.join(
        studioInApplicationPlistFolder,
        'Info.plist',
      );
      final plistWithoutVersion = Map<String, Object>.from(macStudioInfoPlist2022_1);
      plistWithoutVersion['CFBundleShortVersionString'] = '';
      plistUtils.fileContents[plistFilePath] = plistWithoutVersion;

      final String jdkPath = fileSystem.path.join(
        studioInApplicationPlistFolder,
        'jbr',
        'Contents',
        'Home',
      );

      processManager.addCommand(
        FakeCommand(
          command: <String>[fileSystem.path.join(jdkPath, 'bin', 'java'), '-version'],
          stderr: '123',
        ),
      );
      final AndroidStudio studio = AndroidStudio.fromMacOSBundle(
        fileSystem.directory(studioInApplicationPlistFolder).parent.path,
        context: _createAndroidStudioContext(
          plistParser: plistUtils,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: processManager,
        ),
      )!;

      expect(studio.version, null);
      expect(studio.javaPath, jdkPath);
    });

    test('when given an Android Studio newer than any known version, finds Java version by assuming latest known Android Studio version', () {
      final String studioInApplicationPlistFolder = fileSystem.path.join(
        '/',
        'Application',
        'Android Studio.app',
        'Contents',
      );
      fileSystem.directory(studioInApplicationPlistFolder).createSync(recursive: true);

      final String plistFilePath = fileSystem.path.join(
        studioInApplicationPlistFolder,
        'Info.plist',
      );
      final plistWithoutVersion = Map<String, Object>.from(macStudioInfoPlist2022_1);
      plistWithoutVersion['CFBundleShortVersionString'] = '99999.99.99';
      plistUtils.fileContents[plistFilePath] = plistWithoutVersion;

      final String jdkPathFor2022 = fileSystem.path.join(
        studioInApplicationPlistFolder,
        'jbr',
        'Contents',
        'Home',
      );

      final AndroidStudio studio = AndroidStudio.fromMacOSBundle(
        fileSystem.directory(studioInApplicationPlistFolder).parent.path,
        context: _createAndroidStudioContext(
          plistParser: plistUtils,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: FakeProcessManager.any(),
        ),
      )!;

      expect(studio.version, equals(Version(99999, 99, 99)));
      expect(studio.javaPath, jdkPathFor2022);
    });

    test('discovers explicitly configured Android Studio', () {
      final String extractedDownloadZip = fileSystem.path.join(
        '/',
        'Users',
        'Dash',
        'Desktop',
        'android-studio',
      );
      config.setValue('android-studio-dir', extractedDownloadZip);
      final String studioInApplicationPlistFolder = fileSystem.path.join(
        extractedDownloadZip,
        'Contents',
      );
      fileSystem.directory(studioInApplicationPlistFolder).createSync(recursive: true);
      final String plistFilePath = fileSystem.path.join(
        studioInApplicationPlistFolder,
        'Info.plist',
      );
      plistUtils.fileContents[plistFilePath] = macStudioInfoPlist2022_1;

      processManager.addCommands(<FakeCommand>[
        FakeCommand(
          command: const <String>['sh', '-c', kSpotlightMdfindCommand],
          stdout: extractedDownloadZip,
        ),
      ]);

      final AndroidStudio studio = AndroidStudio.allInstalled(
        context: _createAndroidStudioContext(
          plistParser: plistUtils,
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: processManager,
        ),
      ).single;

      expect(studio.configuredPath, extractedDownloadZip);
      expect(processManager, hasNoRemainingExpectations);
    });
  });

  group('installation detection on Windows', () {
    late Config config;
    late Platform platform;
    late FileSystem fileSystem;
    late BufferLogger logger;

    setUp(() {
      config = Config.test();
      platform = FakePlatform(
        operatingSystem: 'windows',
        environment: <String, String>{'LOCALAPPDATA': r'C:\Users\Dash\AppData\Local'},
      );
      fileSystem = MemoryFileSystem.test(style: FileSystemStyle.windows);
      logger = BufferLogger.test();
    });

    test('discovers Android Studio 4.1 location', () {
      fileSystem.file(r'C:\Users\Dash\AppData\Local\Google\AndroidStudio4.1\.home')
        ..createSync(recursive: true)
        ..writeAsStringSync(r'C:\Program Files\AndroidStudio');
      fileSystem.directory(r'C:\Program Files\AndroidStudio').createSync(recursive: true);

      final AndroidStudio studio = AndroidStudio.allInstalled(
        context: _createAndroidStudioContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: FakeProcessManager.any(),
        ),
      ).single;

      expect(studio.version, Version(4, 1, 0));
      expect(studio.studioAppName, 'Android Studio');
    });

    test('discovers Android Studio 4.2 location', () {
      fileSystem.file(r'C:\Users\Dash\AppData\Local\Google\AndroidStudio4.2\.home')
        ..createSync(recursive: true)
        ..writeAsStringSync(r'C:\Program Files\AndroidStudio');
      fileSystem.directory(r'C:\Program Files\AndroidStudio').createSync(recursive: true);

      final AndroidStudio studio = AndroidStudio.allInstalled(
        context: _createAndroidStudioContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: FakeProcessManager.any(),
        ),
      ).single;

      expect(studio.version, Version(4, 2, 0));
      expect(studio.studioAppName, 'Android Studio');
    });

    test('discovers Android Studio 2020.3 location', () {
      fileSystem.file(r'C:\Users\Dash\AppData\Local\Google\AndroidStudio2020.3\.home')
        ..createSync(recursive: true)
        ..writeAsStringSync(r'C:\Program Files\AndroidStudio');
      fileSystem.directory(r'C:\Program Files\AndroidStudio').createSync(recursive: true);

      final AndroidStudio studio = AndroidStudio.allInstalled(
        context: _createAndroidStudioContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: FakeProcessManager.any(),
        ),
      ).single;

      expect(studio.version, Version(2020, 3, 0));
      expect(studio.studioAppName, 'Android Studio');
    });

    test('does not discover Android Studio 4.1 location if LOCALAPPDATA is null', () {
      fileSystem.file(r'C:\Users\Dash\AppData\Local\Google\AndroidStudio4.1\.home')
        ..createSync(recursive: true)
        ..writeAsStringSync(r'C:\Program Files\AndroidStudio');
      fileSystem.directory(r'C:\Program Files\AndroidStudio').createSync(recursive: true);

      expect(
        AndroidStudio.allInstalled(
          context: _createAndroidStudioContext(
            config: config,
            fs: fileSystem,
            logger: logger,
            platform: FakePlatform(
              operatingSystem: 'windows',
              environment: <String, String>{}, // Does not include LOCALAPPDATA
            ),
            processManager: FakeProcessManager.any(),
          ),
        ),
        isEmpty,
      );
    });

    test('does not discover Android Studio 4.2 location if LOCALAPPDATA is null', () {
      fileSystem.file(r'C:\Users\Dash\AppData\Local\Google\AndroidStudio4.2\.home')
        ..createSync(recursive: true)
        ..writeAsStringSync(r'C:\Program Files\AndroidStudio');
      fileSystem.directory(r'C:\Program Files\AndroidStudio').createSync(recursive: true);

      expect(
        AndroidStudio.allInstalled(
          context: _createAndroidStudioContext(
            config: config,
            fs: fileSystem,
            logger: logger,
            platform: FakePlatform(
              operatingSystem: 'windows',
              environment: <String, String>{}, // Does not include LOCALAPPDATA
            ),
            processManager: FakeProcessManager.any(),
          ),
        ),
        isEmpty,
      );
    });

    test('does not discover Android Studio 2020.3 location if LOCALAPPDATA is null', () {
      fileSystem.file(r'C:\Users\Dash\AppData\Local\Google\AndroidStudio2020.3\.home')
        ..createSync(recursive: true)
        ..writeAsStringSync(r'C:\Program Files\AndroidStudio');
      fileSystem.directory(r'C:\Program Files\AndroidStudio').createSync(recursive: true);

      expect(
        AndroidStudio.allInstalled(
          context: _createAndroidStudioContext(
            config: config,
            fs: fileSystem,
            logger: logger,
            platform: FakePlatform(
              operatingSystem: 'windows',
              environment: <String, String>{}, // Does not include LOCALAPPDATA
            ),
            processManager: FakeProcessManager.any(),
          ),
        ),
        isEmpty,
      );
    });

    test('finds Android Studio 2020.3 bundled Java version', () {
      fileSystem.file(r'C:\Users\Dash\AppData\Local\Google\AndroidStudio2020.3\.home')
        ..createSync(recursive: true)
        ..writeAsStringSync(r'C:\Program Files\AndroidStudio');
      fileSystem.directory(r'C:\Program Files\AndroidStudio').createSync(recursive: true);

      final AndroidStudio studio = AndroidStudio.allInstalled(
        context: _createAndroidStudioContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: FakeProcessManager.any(),
        ),
      ).single;

      expect(studio.javaPath, equals(r'C:\Program Files\AndroidStudio\jre'));
    });

    test('finds Android Studio 2022.1 bundled Java version', () {
      fileSystem.file(r'C:\Users\Dash\AppData\Local\Google\AndroidStudio2022.1\.home')
        ..createSync(recursive: true)
        ..writeAsStringSync(r'C:\Program Files\AndroidStudio');
      fileSystem.directory(r'C:\Program Files\AndroidStudio').createSync(recursive: true);

      final AndroidStudio studio = AndroidStudio.allInstalled(
        context: _createAndroidStudioContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: FakeProcessManager.any(),
        ),
      ).single;

      expect(studio.javaPath, equals(r'C:\Program Files\AndroidStudio\jbr'));
    });

    test('finds bundled Java version when Android Studio version is unknown by assuming the latest version', () {
      fileSystem.file(r'C:\Users\Dash\AppData\Local\Google\AndroidStudio\.home')
        ..createSync(recursive: true)
        ..writeAsStringSync(r'C:\Program Files\AndroidStudio');
      fileSystem.directory(r'C:\Program Files\AndroidStudio').createSync(recursive: true);

      fileSystem.file(r'C:\Program Files\AndroidStudio\jbr\bin\java').createSync(recursive: true);

      final AndroidStudio studio = AndroidStudio.allInstalled(
        context: _createAndroidStudioContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: FakeProcessManager.any(),
        ),
      ).single;

      expect(studio.version, null);
      expect(studio.javaPath, equals(r'C:\Program Files\AndroidStudio\jbr'));
    });

    test('when given an Android Studio newer than any known version, finds Java version by assuming latest known Android Studio version', () {
      fileSystem.file(r'C:\Users\Dash\AppData\Local\Google\AndroidStudio99999.99.99\.home')
        ..createSync(recursive: true)
        ..writeAsStringSync(r'C:\Program Files\AndroidStudio');
      fileSystem.directory(r'C:\Program Files\AndroidStudio').createSync(recursive: true);

      fileSystem.file(r'C:\Program Files\AndroidStudio\jbr\bin\java').createSync(recursive: true);

      final AndroidStudio studio = AndroidStudio.allInstalled(
        context: _createAndroidStudioContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: FakeProcessManager.any(),
        ),
      ).single;

      const expectedJdkLocationFor2022 = r'C:\Program Files\AndroidStudio\jbr';
      expect(studio.version, equals(Version(99999, 99, 99)));
      expect(studio.javaPath, equals(expectedJdkLocationFor2022));
    });

    test('discovers explicitly configured Android Studio', () {
      const androidStudioDir = r'C:\Users\Dash\Desktop\android-studio';
      config.setValue('android-studio-dir', androidStudioDir);
      fileSystem.file(r'C:\Users\Dash\AppData\Local\Google\AndroidStudio2022.1\.home')
        ..createSync(recursive: true)
        ..writeAsStringSync(androidStudioDir);
      fileSystem.directory(androidStudioDir).createSync(recursive: true);

      final AndroidStudio studio = AndroidStudio.allInstalled(
        context: _createAndroidStudioContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: FakeProcessManager.any(),
        ),
      ).single;

      expect(studio.version, equals(Version(2022, 1, null)));
      expect(studio.configuredPath, androidStudioDir);
      expect(studio.javaPath, fileSystem.path.join(androidStudioDir, 'jbr'));
    });
  });

  group('installation detection on Linux', () {
    const homeLinux = '/home/me';

    late Config config;
    late FileSystem fileSystem;
    late BufferLogger logger;
    late Platform platform;

    setUp(() {
      config = Config.test();
      platform = FakePlatform(environment: <String, String>{'HOME': homeLinux});
      fileSystem = MemoryFileSystem.test();
      logger = BufferLogger.test();
    });

    test('discovers Android Studio <4.1', () {
      const studioHomeFilePath = '$homeLinux/.AndroidStudio4.0/system/.home';
      const studioInstallPath = '$homeLinux/AndroidStudio';

      fileSystem.file(studioHomeFilePath)
        ..createSync(recursive: true)
        ..writeAsStringSync(studioInstallPath);

      fileSystem.directory(studioInstallPath).createSync();

      final AndroidStudio studio = AndroidStudio.allInstalled(
        context: _createAndroidStudioContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: FakeProcessManager.any(),
        ),
      ).single;

      expect(studio.version, Version(4, 0, 0));
      expect(studio.studioAppName, 'AndroidStudio');
      expect(studio.pluginsPath, '/home/me/.AndroidStudio4.0/config/plugins');
    });

    test('discovers Android Studio >=4.1', () {
      const studioHomeFilePath = '$homeLinux/.cache/Google/AndroidStudio4.1/.home';
      const studioInstallPath = '$homeLinux/AndroidStudio';

      fileSystem.file(studioHomeFilePath)
        ..createSync(recursive: true)
        ..writeAsStringSync(studioInstallPath);

      fileSystem.directory(studioInstallPath).createSync();

      final AndroidStudio studio = AndroidStudio.allInstalled(
        context: _createAndroidStudioContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: FakeProcessManager.any(),
        ),
      ).single;

      expect(studio.version, Version(4, 1, 0));
      expect(studio.studioAppName, 'AndroidStudio');
      expect(studio.pluginsPath, '/home/me/.local/share/Google/AndroidStudio4.1');
    });

    test('discovers when installed with Toolbox', () {
      const studioHomeFilePath = '$homeLinux/.cache/Google/AndroidStudio4.1/.home';
      const studioInstallPath =
          '$homeLinux/.local/share/JetBrains/Toolbox/apps/AndroidStudio/ch-0/201.7042882';
      const pluginsInstallPath = '$studioInstallPath.plugins';

      fileSystem.file(studioHomeFilePath)
        ..createSync(recursive: true)
        ..writeAsStringSync(studioInstallPath);

      fileSystem.directory(studioInstallPath).createSync(recursive: true);
      fileSystem.directory(pluginsInstallPath).createSync();

      final AndroidStudio studio = AndroidStudio.allInstalled(
        context: _createAndroidStudioContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: FakeProcessManager.any(),
        ),
      ).single;

      expect(studio.version, Version(4, 1, 0));
      expect(studio.studioAppName, 'AndroidStudio');
      expect(studio.pluginsPath, pluginsInstallPath);
    });

    test('finds Android Studio 2020.3 bundled Java version', () {
      const studioHomeFilePath = '$homeLinux/.cache/Google/AndroidStudio2020.3/.home';
      const studioInstallPath = '$homeLinux/AndroidStudio';

      fileSystem.file(studioHomeFilePath)
        ..createSync(recursive: true)
        ..writeAsStringSync(studioInstallPath);

      fileSystem.directory(studioInstallPath).createSync();

      final AndroidStudio studio = AndroidStudio.allInstalled(
        context: _createAndroidStudioContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: FakeProcessManager.any(),
        ),
      ).single;

      expect(studio.javaPath, equals('$studioInstallPath/jre'));
    });

    test('finds Android Studio 2022.1 bundled Java version', () {
      const studioHomeFilePath = '$homeLinux/.cache/Google/AndroidStudio2022.1/.home';
      const studioInstallPath = '$homeLinux/AndroidStudio';

      fileSystem.file(studioHomeFilePath)
        ..createSync(recursive: true)
        ..writeAsStringSync(studioInstallPath);

      fileSystem.directory(studioInstallPath).createSync();

      final AndroidStudio studio = AndroidStudio.allInstalled(
        context: _createAndroidStudioContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: FakeProcessManager.any(),
        ),
      ).single;

      expect(studio.javaPath, equals('$studioInstallPath/jbr'));
    });

    test('finds bundled Java version when Android Studio version is unknown by assuming the latest version', () {
      const configuredStudioInstallPath = '$homeLinux/AndroidStudio';
      config.setValue('android-studio-dir', configuredStudioInstallPath);

      fileSystem.directory(configuredStudioInstallPath).createSync(recursive: true);

      fileSystem.directory(configuredStudioInstallPath).createSync();

      fileSystem
          .file(fileSystem.path.join(configuredStudioInstallPath, 'jbr', 'bin', 'java'))
          .createSync(recursive: true);

      final AndroidStudio studio = AndroidStudio.allInstalled(
        context: _createAndroidStudioContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: FakeProcessManager.any(),
        ),
      ).single;

      expect(studio.version, null);
      expect(studio.javaPath, equals('$configuredStudioInstallPath/jbr'));
    });

    test('when given an Android Studio newer than any known version, finds Java version by assuming latest known Android Studio version', () {
      const studioHomeFilePath = '$homeLinux/.cache/Google/AndroidStudio99999.99.99/.home';
      const studioInstallPath = '$homeLinux/AndroidStudio';

      fileSystem.file(studioHomeFilePath)
        ..createSync(recursive: true)
        ..writeAsStringSync(studioInstallPath);

      fileSystem.directory(studioInstallPath).createSync();

      final String expectedJdkLocationFor2022 = fileSystem.path.join(
        studioInstallPath,
        'jbr',
        'bin',
        'java',
      );
      fileSystem.file(expectedJdkLocationFor2022).createSync(recursive: true);

      final AndroidStudio studio = AndroidStudio.allInstalled(
        context: _createAndroidStudioContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: FakeProcessManager.any(),
        ),
      ).single;

      expect(studio.version, equals(Version(99999, 99, 99)));
      expect(studio.javaPath, equals('$studioInstallPath/jbr'));
    });

    test('pluginsPath extracts custom paths from home dir', () {
      const installPath = '/opt/android-studio-with-cheese-5.0';
      const studioHome = '$homeLinux/.AndroidStudioWithCheese5.0';
      const homeFile = '$studioHome/system/.home';
      fileSystem.directory(installPath).createSync(recursive: true);
      fileSystem.file(homeFile).createSync(recursive: true);
      fileSystem.file(homeFile).writeAsStringSync(installPath);

      final AndroidStudio studio = AndroidStudio.fromHomeDot(
        fileSystem.directory(studioHome),
        context: _createAndroidStudioContext(
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: FakeProcessManager.any(),
        ),
      )!;
      expect(studio, isNotNull);
      expect(studio.pluginsPath, equals('/home/me/.AndroidStudioWithCheese5.0/config/plugins'));
    });

    test(
      'pluginsPath returns null when version is unknown and no toolbox path (no 0.0 fallback)',
      () {
        const installPath = '/opt/android-studio-unknown';
        fileSystem.directory(installPath).createSync(recursive: true);
        final studio = AndroidStudio(
          installPath,
          context: _createAndroidStudioContext(
            fs: fileSystem,
            logger: logger,
            platform: platform,
            processManager: FakeProcessManager.any(),
          ),
        );
        expect(studio.version, isNull);
        expect(studio.pluginsPath, isNull);
      },
    );

    test('pluginsPath returns toolbox path when version is unknown on Linux', () {
      const installPath = '/opt/android-studio-unknown';
      const toolboxPluginsPath = '$installPath.plugins';
      fileSystem.directory(installPath).createSync(recursive: true);
      fileSystem.directory(toolboxPluginsPath).createSync(recursive: true);
      final studio = AndroidStudio(
        installPath,
        context: _createAndroidStudioContext(
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: FakeProcessManager.any(),
        ),
      );
      expect(studio.version, isNull);
      expect(studio.pluginsPath, equals(toolboxPluginsPath));
    });

    test('discovers explicitly configured Android Studio', () {
      const androidStudioDir = '/Users/Dash/Desktop/android-studio';
      config.setValue('android-studio-dir', androidStudioDir);
      const studioHome = '$homeLinux/.cache/Google/AndroidStudio2022.3/.home';
      fileSystem.file(studioHome)
        ..createSync(recursive: true)
        ..writeAsStringSync(androidStudioDir);
      fileSystem.directory(androidStudioDir).createSync(recursive: true);

      final AndroidStudio studio = AndroidStudio.allInstalled(
        context: _createAndroidStudioContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: FakeProcessManager.any(),
        ),
      ).single;

      expect(studio.version, equals(Version(2022, 3, null)));
      expect(studio.configuredPath, androidStudioDir);
      expect(studio.javaPath, fileSystem.path.join(androidStudioDir, 'jbr'));
    });
  });

  group('latestValid', () {
    late Config config;
    late Platform platform;
    late FileSystem fileSystem;
    late BufferLogger logger;

    setUp(() {
      config = Config.test();
      platform = FakePlatform(
        operatingSystem: 'windows',
        environment: <String, String>{'LOCALAPPDATA': r'C:\Users\Dash\AppData\Local'},
      );
      fileSystem = MemoryFileSystem.test(style: FileSystemStyle.windows);
      logger = BufferLogger.test();
    });

    test('chooses the install with the latest version', () {
      const versions = <String>['4.0', '2022.0', '3.1'];

      for (final version in versions) {
        fileSystem.file('C:\\Users\\Dash\\AppData\\Local\\Google\\AndroidStudio$version\\.home')
          ..createSync(recursive: true)
          ..writeAsStringSync('C:\\Program Files\\AndroidStudio$version');
        fileSystem
            .directory('C:\\Program Files\\AndroidStudio$version')
            .createSync(recursive: true);
      }

      expect(
        AndroidStudio.allInstalled(
          context: _createAndroidStudioContext(
            config: config,
            fs: fileSystem,
            logger: logger,
            platform: platform,
            processManager: FakeProcessManager.any(),
          ),
        ).length,
        3,
      );
      expect(
        AndroidStudio.latestValid(
          context: _createAndroidStudioContext(
            config: config,
            fs: fileSystem,
            logger: logger,
            platform: platform,
            processManager: FakeProcessManager.any(),
          ),
        )!.version,
        Version(2022, 0, 0),
      );
    });

    test('prefers installs with known versions over installs with unknown versions', () {
      const versions = <String>['3.0', 'unknown'];

      for (final version in versions) {
        fileSystem.file('C:\\Users\\Dash\\AppData\\Local\\Google\\AndroidStudio$version\\.home')
          ..createSync(recursive: true)
          ..writeAsStringSync('C:\\Program Files\\AndroidStudio$version');
        fileSystem
            .directory('C:\\Program Files\\AndroidStudio$version')
            .createSync(recursive: true);
      }

      expect(
        AndroidStudio.allInstalled(
          context: _createAndroidStudioContext(
            config: config,
            fs: fileSystem,
            logger: logger,
            platform: platform,
            processManager: FakeProcessManager.any(),
          ),
        ).length,
        2,
      );
      expect(
        AndroidStudio.latestValid(
          context: _createAndroidStudioContext(
            config: config,
            fs: fileSystem,
            logger: logger,
            platform: platform,
            processManager: FakeProcessManager.any(),
          ),
        )!.version,
        Version(3, 0, 0),
      );
    });

    test('chooses install with lexicographically greatest directory if no installs have known versions', () {
      const versions = <String>['Apple', 'Zucchini', 'Banana'];

      for (final version in versions) {
        fileSystem.file('C:\\Users\\Dash\\AppData\\Local\\Google\\AndroidStudio$version\\.home')
          ..createSync(recursive: true)
          ..writeAsStringSync('C:\\Program Files\\AndroidStudio$version');
        fileSystem
            .directory('C:\\Program Files\\AndroidStudio$version')
            .createSync(recursive: true);
      }

      expect(
        AndroidStudio.allInstalled(
          context: _createAndroidStudioContext(
            config: config,
            fs: fileSystem,
            logger: logger,
            platform: platform,
            processManager: FakeProcessManager.any(),
          ),
        ).length,
        3,
      );
      expect(
        AndroidStudio.latestValid(
          context: _createAndroidStudioContext(
            config: config,
            fs: fileSystem,
            logger: logger,
            platform: platform,
            processManager: FakeProcessManager.any(),
          ),
        )!.directory,
        r'C:\Program Files\AndroidStudioZucchini',
      );
    });

    test('chooses install with lexicographically greatest directory if all installs have the same version', () {
      fileSystem.file(r'C:\Users\Dash\AppData\Local\Google\AndroidStudioPreview4.0\.home')
        ..createSync(recursive: true)
        ..writeAsStringSync(r'C:\Program Files\AndroidStudioPreview4.0');
      fileSystem.directory(r'C:\Program Files\AndroidStudioPreview4.0').createSync(recursive: true);

      fileSystem.file(r'C:\Users\Dash\AppData\Local\Google\AndroidStudio4.0\.home')
        ..createSync(recursive: true)
        ..writeAsStringSync(r'C:\Program Files\AndroidStudio4.0');
      fileSystem.directory(r'C:\Program Files\AndroidStudio4.0').createSync(recursive: true);

      expect(
        AndroidStudio.allInstalled(
          context: _createAndroidStudioContext(
            config: config,
            fs: fileSystem,
            logger: logger,
            platform: platform,
            processManager: FakeProcessManager.any(),
          ),
        ).length,
        2,
      );
      expect(
        AndroidStudio.latestValid(
          context: _createAndroidStudioContext(
            config: config,
            fs: fileSystem,
            logger: logger,
            platform: platform,
            processManager: FakeProcessManager.any(),
          ),
        )!.directory,
        contains('Preview'),
      );
    });

    test('always chooses the install configured by --android-studio-dir, even if the install is invalid', () {
      final processManager = FakeProcessManager.empty();
      const configuredAndroidStudioDir = r'C:\Users\Dash\Desktop\android-studio';
      config.setValue('android-studio-dir', configuredAndroidStudioDir);

      // The directory exists, but nothing is inside.
      fileSystem.directory(configuredAndroidStudioDir).createSync(recursive: true);
      processManager.excludedExecutables.add(
        fileSystem.path.join(configuredAndroidStudioDir, 'jbr', 'bin', 'java'),
      );

      const validVersions = <String>['4.0', '2.0', '3.1'];

      for (final version in validVersions) {
        fileSystem.file('C:\\Users\\Dash\\AppData\\Local\\Google\\AndroidStudio$version\\.home')
          ..createSync(recursive: true)
          ..writeAsStringSync('C:\\Program Files\\AndroidStudio$version');
        fileSystem
            .directory('C:\\Program Files\\AndroidStudio$version')
            .createSync(recursive: true);
      }

      expect(
        AndroidStudio.allInstalled(
          context: _createAndroidStudioContext(
            config: config,
            fs: fileSystem,
            logger: logger,
            platform: platform,
            processManager: processManager,
          ),
        ).length,
        4,
      );

      final AndroidStudio chosenInstall = AndroidStudio.latestValid(
        context: _createAndroidStudioContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: processManager,
        ),
      )!;
      expect(chosenInstall.directory, configuredAndroidStudioDir);
      expect(chosenInstall.isValid, false);
      expect(processManager, hasNoRemainingExpectations);
    });

    test(
      'throws a ToolExit if --android-studio-dir is configured but the directory does not exist',
      () async {
        const configuredAndroidStudioDir = r'C:\Users\Dash\Desktop\android-studio';
        config.setValue('android-studio-dir', configuredAndroidStudioDir);

        expect(fileSystem.directory(configuredAndroidStudioDir).existsSync(), false);
        expect(
          () => AndroidStudio.latestValid(
            context: _createAndroidStudioContext(
              config: config,
              fs: fileSystem,
              logger: logger,
              platform: platform,
              processManager: FakeProcessManager.any(),
            ),
          ),
          throwsA(
            (Object? e) =>
                e is ToolExit &&
                e.message!.startsWith(
                  'Could not find the Android Studio installation at the manually configured path',
                ),
          ),
        );
      },
    );

    test('handles file system exception when checking for explicitly configured Android Studio install', () {
      const androidStudioDir = '/Users/Dash/Desktop/android-studio';
      config.setValue('android-studio-dir', androidStudioDir);

      expect(
        () => AndroidStudio.latestValid(
          context: _createAndroidStudioContext(
            config: config,
            fs: _FakeFileSystem(),
            logger: logger,
            platform: platform,
            processManager: FakeProcessManager.any(),
          ),
        ),
        throwsToolExit(
          message: RegExp(r'[.\s\S]*Could not find[.\s\S]*FileSystemException[.\s\S]*'),
        ),
      );
    });

    test('does not execute validation during constructor instantiation', () {
      final processManager = FakeProcessManager.empty();
      final studio = AndroidStudio(
        r'C:\Program Files\AndroidStudio',
        context: _createAndroidStudioContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: processManager,
        ),
      );

      // Constructor did not run validation or touch process manager.
      expect(processManager, hasNoRemainingExpectations);
      expect(studio.directory, r'C:\Program Files\AndroidStudio');
    });

    test('evaluates isValid, javaPath, and validationMessages lazily on first access', () {
      final processManager = FakeProcessManager.empty();
      const studioDir = r'C:\Program Files\AndroidStudio4.0';
      fileSystem.directory(studioDir).createSync(recursive: true);
      final String javaBinary = fileSystem.path.join(studioDir, 'jre', 'bin', 'java');
      fileSystem.file(javaBinary).createSync(recursive: true);

      final AndroidStudioContext studioContext = _createAndroidStudioContext(
        config: config,
        fs: fileSystem,
        logger: logger,
        platform: platform,
        processManager: processManager,
      );

      // Accessing isValid triggers validation.
      final studio1 = AndroidStudio(studioDir, context: studioContext, version: Version(4, 0, 0));
      expect(processManager, hasNoRemainingExpectations);
      processManager.addCommand(
        FakeCommand(command: <String>[fileSystem.path.join(javaBinary), '-version']),
      );
      expect(studio1.isValid, true);
      expect(processManager, hasNoRemainingExpectations);

      // Accessing javaPath triggers validation.
      final studio2 = AndroidStudio(studioDir, context: studioContext, version: Version(4, 0, 0));
      expect(processManager, hasNoRemainingExpectations);
      processManager.addCommand(
        FakeCommand(command: <String>[fileSystem.path.join(javaBinary), '-version']),
      );
      expect(studio2.javaPath, fileSystem.path.join(studioDir, 'jre'));
      expect(processManager, hasNoRemainingExpectations);

      // Accessing validationMessages triggers validation.
      final studio3 = AndroidStudio(studioDir, context: studioContext, version: Version(4, 0, 0));
      expect(processManager, hasNoRemainingExpectations);
      processManager.addCommand(
        FakeCommand(command: <String>[fileSystem.path.join(javaBinary), '-version']),
      );
      expect(studio3.validationMessages, contains(contains('Java version')));
      expect(processManager, hasNoRemainingExpectations);
    });

    test('latestValid short-circuits candidate validation once a valid install is found', () {
      final processManager = FakeProcessManager.empty();
      // Create 2 candidate installs: 4.0 and 3.0.
      const versions = <String>['4.0', '3.0'];
      for (final version in versions) {
        fileSystem.file('C:\\Users\\Dash\\AppData\\Local\\Google\\AndroidStudio$version\\.home')
          ..createSync(recursive: true)
          ..writeAsStringSync('C:\\Program Files\\AndroidStudio$version');
        fileSystem
            .directory('C:\\Program Files\\AndroidStudio$version')
            .createSync(recursive: true);
        fileSystem
            .file('C:\\Program Files\\AndroidStudio$version\\jre\\bin\\java')
            .createSync(recursive: true);
      }

      // Only add command for the newer (4.0) installation. The older (3.0)
      // should never be validated because latestValid stops at the first valid one.
      processManager.addCommand(
        FakeCommand(
          command: <String>[
            fileSystem.path.join(r'C:\Program Files\AndroidStudio4.0', 'jre', 'bin', 'java'),
            '-version',
          ],
        ),
      );

      final AndroidStudio? latest = AndroidStudio.latestValid(
        context: _createAndroidStudioContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: processManager,
        ),
      );

      expect(latest, isNotNull);
      expect(latest!.version, Version(4, 0, 0));
      expect(processManager, hasNoRemainingExpectations);
    });

    test('latestValid falls back to older candidate when newer install is invalid', () {
      final processManager = FakeProcessManager.empty();
      // Create 2 candidate installs: 4.0 and 3.0.
      const versions = <String>['4.0', '3.0'];
      for (final version in versions) {
        fileSystem.file('C:\\Users\\Dash\\AppData\\Local\\Google\\AndroidStudio$version\\.home')
          ..createSync(recursive: true)
          ..writeAsStringSync('C:\\Program Files\\AndroidStudio$version');
        fileSystem
            .directory('C:\\Program Files\\AndroidStudio$version')
            .createSync(recursive: true);
        fileSystem
            .file('C:\\Program Files\\AndroidStudio$version\\jre\\bin\\java')
            .createSync(recursive: true);
      }

      // 4.0 fails java validation (exit code 1).
      // 3.0 succeeds.
      processManager.addCommands(<FakeCommand>[
        FakeCommand(
          command: <String>[
            fileSystem.path.join(r'C:\Program Files\AndroidStudio4.0', 'jre', 'bin', 'java'),
            '-version',
          ],
          exitCode: 1,
        ),
        FakeCommand(
          command: <String>[
            fileSystem.path.join(r'C:\Program Files\AndroidStudio3.0', 'jre', 'bin', 'java'),
            '-version',
          ],
        ),
      ]);

      final AndroidStudio? latest = AndroidStudio.latestValid(
        context: _createAndroidStudioContext(
          config: config,
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: processManager,
        ),
      );

      expect(latest, isNotNull);
      expect(latest!.version, Version(3, 0, 0));
      expect(processManager, hasNoRemainingExpectations);
    });
  });
}

class FakePlistUtils extends Fake implements PlistParser {
  final fileContents = <String, Map<String, Object>>{};

  @override
  Map<String, Object> parseFile(String plistFilePath) {
    return fileContents[plistFilePath]!;
  }
}

class _FakeFileSystem extends Fake implements FileSystem {
  @override
  Directory directory(Object? path) {
    return _NonExistentDirectory();
  }

  @override
  Context get path {
    return MemoryFileSystem.test().path;
  }
}

class _NonExistentDirectory extends Fake implements Directory {
  @override
  bool existsSync() {
    throw const FileSystemException(
      'OS Error: Filename, directory name, or volume label syntax is incorrect.',
    );
  }

  @override
  String get path => '';

  @override
  Directory get parent => _NonExistentDirectory();
}
