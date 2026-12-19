// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:args/command_runner.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/build_ios_framework.dart';
import 'package:flutter_tools/src/commands/build_macos_framework.dart';
import 'package:flutter_tools/src/commands/darwin_add_to_app.dart';
import 'package:flutter_tools/src/context/apple_context.dart';
import 'package:flutter_tools/src/dart/pub.dart';
import 'package:flutter_tools/src/darwin/darwin.dart';
import 'package:flutter_tools/src/ios/plist_parser.dart';
import 'package:flutter_tools/src/isolated/mustache_template.dart';
import 'package:flutter_tools/src/project.dart' show FlutterProject;
import 'package:flutter_tools/src/version.dart';
import 'package:flutter_tools/src/xcode_project.dart';
import 'package:test/fake.dart';

import '../../src/common.dart';
import '../../src/contexts.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';
import '../../src/package_config.dart';
import '../../src/test_build_system.dart';
import '../../src/test_flutter_command_runner.dart';

void main() {
  late MemoryFileSystem memoryFileSystem;
  late Directory outputDirectory;
  late FakePlatform fakePlatform;

  setUpAll(() {
    Cache.disableLocking();
  });

  const storageBaseUrl = 'https://fake.googleapis.com';
  setUp(() {
    memoryFileSystem = MemoryFileSystem.test();
    fakePlatform = FakePlatform(
      operatingSystem: 'macos',
      environment: <String, String>{'FLUTTER_STORAGE_BASE_URL': storageBaseUrl},
    );

    outputDirectory =
        memoryFileSystem.systemTempDirectory
            .createTempSync('flutter_build_framework_test_output.')
            .childDirectory('Debug')
          ..createSync();
  });

  group('build ios-framework', () {
    test('prints migration warning', () async {
      memoryFileSystem.currentDirectory
          .childFile('pubspec.yaml')
          .writeAsStringSync('name: project');
      memoryFileSystem.currentDirectory
          .childDirectory('lib')
          .childFile('main.dart')
          .createSync(recursive: true);
      final logger = BufferLogger.test();
      final BuildIOSFrameworkCommand command = createBuildIOSFrameworkCommand(
        fileSystem: memoryFileSystem,
        logger: logger,
        platform: fakePlatform,
      );
      final CommandRunner<void> runner = createTestCommandRunner(command);

      await expectLater(
        () => runner.run(<String>['ios-framework', '--no-pub']),
        throwsToolExit(message: 'Project does not support iOS'),
      );
      expect(
        logger.warningText,
        contains(
          'The "flutter build ios-framework" command is deprecated and has been replaced by '
          '"flutter build swift-package --platform ios".',
        ),
      );
      expect(logger.warningText, contains('https://docs.flutter.dev/add-to-app/ios/project-setup'));
    });

    group('podspec', () {
      const engineRevision = '0123456789abcdef';
      late Cache cache;

      setUp(() {
        final Directory rootOverride = memoryFileSystem.directory('cache');
        cache = Cache.test(
          rootOverride: rootOverride,
          platform: fakePlatform,
          fileSystem: memoryFileSystem,
          processManager: FakeProcessManager.any(),
        );
        rootOverride.childDirectory('bin').childDirectory('cache').childFile('engine.stamp')
          ..createSync(recursive: true)
          ..writeAsStringSync(engineRevision);
      });

      test('version unknown', () async {
        const frameworkVersion = '0.0.0-unknown';
        final fakeFlutterVersion = FakeFlutterVersion(frameworkVersion: frameworkVersion);

        final BuildIOSFrameworkCommand command = createBuildIOSFrameworkCommand(
          fileSystem: memoryFileSystem,
          logger: BufferLogger.test(),
          buildSystem: TestBuildSystem.all(BuildResult(success: true)),
          platform: fakePlatform,
          flutterVersion: fakeFlutterVersion,
          cache: cache,
          codesign: FakeDarwinAddToAppCodesigning(),
        );

        expect(
          () => command.produceFlutterPodspec(BuildMode.debug, outputDirectory),
          throwsToolExit(
            message:
                '--cocoapods is only supported on the beta or stable channel. Detected version is $frameworkVersion',
          ),
        );
      });

      test('throws when not on a released version', () async {
        const frameworkVersion = 'v1.13.10+hotfix-pre.2';
        const gitTagVersion = GitTagVersion(
          x: 1,
          y: 13,
          z: 10,
          hotfix: 13,
          commits: 2,
          hash: '',
          gitTag: frameworkVersion,
        );
        final fakeFlutterVersion = FakeFlutterVersion(
          gitTagVersion: gitTagVersion,
          frameworkVersion: frameworkVersion,
        );

        final BuildIOSFrameworkCommand command = createBuildIOSFrameworkCommand(
          fileSystem: memoryFileSystem,
          logger: BufferLogger.test(),
          buildSystem: TestBuildSystem.all(BuildResult(success: true)),
          platform: fakePlatform,
          flutterVersion: fakeFlutterVersion,
          cache: cache,
          codesign: FakeDarwinAddToAppCodesigning(),
        );

        expect(
          () => command.produceFlutterPodspec(BuildMode.debug, outputDirectory),
          throwsToolExit(
            message:
                '--cocoapods is only supported on the beta or stable channel. Detected version is $frameworkVersion',
          ),
        );
      });

      test('throws when license not found', () async {
        final fakeFlutterVersion = FakeFlutterVersion(
          gitTagVersion: const GitTagVersion(
            x: 1,
            y: 13,
            z: 10,
            hotfix: 13,
            commits: 0,
            hash: '',
            gitTag: '1.13.10+hotfix.14.0',
          ),
        );

        final BuildIOSFrameworkCommand command = createBuildIOSFrameworkCommand(
          fileSystem: memoryFileSystem,
          logger: BufferLogger.test(),
          buildSystem: TestBuildSystem.all(BuildResult(success: true)),
          platform: fakePlatform,
          flutterVersion: fakeFlutterVersion,
          cache: cache,
          codesign: FakeDarwinAddToAppCodesigning(),
        );

        expect(
          () => command.produceFlutterPodspec(BuildMode.debug, outputDirectory),
          throwsToolExit(message: 'Could not find license'),
        );
      });

      group('is created', () {
        const frameworkVersion = 'v1.13.11+hotfix.14';
        const licenseText = 'This is the license!';

        setUp(() {
          cache.getLicenseFile()
            ..createSync(recursive: true)
            ..writeAsStringSync(licenseText);
        });

        group('on master channel', () {
          test('created when forced', () async {
            const frameworkVersionWithCommits = '$frameworkVersion.pre.100';
            const gitTagVersion = GitTagVersion(
              x: 1,
              y: 13,
              z: 11,
              hotfix: 13,
              commits: 100,
              hash: '',
              gitTag: frameworkVersionWithCommits,
            );
            final fakeFlutterVersion = FakeFlutterVersion(
              gitTagVersion: gitTagVersion,
              frameworkVersion: frameworkVersionWithCommits,
            );

            final BuildIOSFrameworkCommand command = createBuildIOSFrameworkCommand(
              fileSystem: memoryFileSystem,
              logger: BufferLogger.test(),
              buildSystem: TestBuildSystem.all(BuildResult(success: true)),
              platform: fakePlatform,
              flutterVersion: fakeFlutterVersion,
              cache: cache,
              codesign: FakeDarwinAddToAppCodesigning(),
            );
            command.produceFlutterPodspec(BuildMode.debug, outputDirectory, force: true);

            final File expectedPodspec = outputDirectory.childFile('Flutter.podspec');
            expect(expectedPodspec.existsSync(), isTrue);
          });
        });

        group('not on master channel', () {
          late FakeFlutterVersion fakeFlutterVersion;
          setUp(() {
            const frameworkVersionWithCommits = '$frameworkVersion.pre.0';
            const gitTagVersion = GitTagVersion(
              x: 1,
              y: 13,
              z: 11,
              hotfix: 13,
              commits: 0,
              hash: '',
              gitTag: frameworkVersionWithCommits,
            );
            fakeFlutterVersion = FakeFlutterVersion(
              gitTagVersion: gitTagVersion,
              frameworkVersion: frameworkVersionWithCommits,
            );
          });

          test('contains license and version', () async {
            final BuildIOSFrameworkCommand command = createBuildIOSFrameworkCommand(
              fileSystem: memoryFileSystem,
              logger: BufferLogger.test(),
              buildSystem: TestBuildSystem.all(BuildResult(success: true)),
              platform: fakePlatform,
              flutterVersion: fakeFlutterVersion,
              cache: cache,
              codesign: FakeDarwinAddToAppCodesigning(),
            );
            command.produceFlutterPodspec(BuildMode.debug, outputDirectory);

            final File expectedPodspec = outputDirectory.childFile('Flutter.podspec');
            final String podspecContents = expectedPodspec.readAsStringSync();
            expect(podspecContents, contains("'1.13.1113'"));
            expect(podspecContents, contains('# $frameworkVersion'));
            expect(podspecContents, contains(licenseText));
          });

          test('debug URL', () async {
            final BuildIOSFrameworkCommand command = createBuildIOSFrameworkCommand(
              fileSystem: memoryFileSystem,
              logger: BufferLogger.test(),
              buildSystem: TestBuildSystem.all(BuildResult(success: true)),
              platform: fakePlatform,
              flutterVersion: fakeFlutterVersion,
              cache: cache,
              codesign: FakeDarwinAddToAppCodesigning(),
            );
            command.produceFlutterPodspec(BuildMode.debug, outputDirectory);

            final File expectedPodspec = outputDirectory.childFile('Flutter.podspec');
            final String podspecContents = expectedPodspec.readAsStringSync();
            expect(
              podspecContents,
              contains(
                "'$storageBaseUrl/flutter_infra_release/flutter/$engineRevision/ios/artifacts.zip'",
              ),
            );
          });

          test('profile URL', () async {
            final BuildIOSFrameworkCommand command = createBuildIOSFrameworkCommand(
              fileSystem: memoryFileSystem,
              logger: BufferLogger.test(),
              buildSystem: TestBuildSystem.all(BuildResult(success: true)),
              platform: fakePlatform,
              flutterVersion: fakeFlutterVersion,
              cache: cache,
              codesign: FakeDarwinAddToAppCodesigning(),
            );
            command.produceFlutterPodspec(BuildMode.profile, outputDirectory);

            final File expectedPodspec = outputDirectory.childFile('Flutter.podspec');
            final String podspecContents = expectedPodspec.readAsStringSync();
            expect(
              podspecContents,
              contains(
                "'$storageBaseUrl/flutter_infra_release/flutter/$engineRevision/ios-profile/artifacts.zip'",
              ),
            );
          });

          test('release URL', () async {
            final BuildIOSFrameworkCommand command = createBuildIOSFrameworkCommand(
              fileSystem: memoryFileSystem,
              logger: BufferLogger.test(),
              buildSystem: TestBuildSystem.all(BuildResult(success: true)),
              platform: fakePlatform,
              flutterVersion: fakeFlutterVersion,
              cache: cache,
              codesign: FakeDarwinAddToAppCodesigning(),
            );
            command.produceFlutterPodspec(BuildMode.release, outputDirectory);

            final File expectedPodspec = outputDirectory.childFile('Flutter.podspec');
            final String podspecContents = expectedPodspec.readAsStringSync();
            expect(
              podspecContents,
              contains(
                "'$storageBaseUrl/flutter_infra_release/flutter/$engineRevision/ios-release/artifacts.zip'",
              ),
            );
          });
        });
      });
    });

    test('rewrites a Generated.xcconfig written by another Flutter SDK', () async {
      final Directory projectDir = memoryFileSystem.directory('/project')..createSync();
      projectDir.childDirectory('ios').childDirectory('Pods').createSync(recursive: true);
      projectDir.childDirectory('lib').childFile('main.dart').createSync(recursive: true);
      projectDir.childDirectory('.dart_tool').childFile('package_config.json')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '{"configVersion": 2, "packages": [{"name": "project", "rootUri": "../", "packageUri": "lib/", "languageVersion": "3.0"}]}',
        );
      projectDir
          .childDirectory('.dart_tool')
          .childFile('package_graph.json')
          .writeAsStringSync(
            '{"configVersion": 1, "packages": [{"name": "project", "rootUri": "..", "packageUri": "lib/", "dependencies": []}]}',
          );
      projectDir.childFile('pubspec.yaml').writeAsStringSync('name: project');
      projectDir.childFile('.metadata').createSync();
      memoryFileSystem.currentDirectory = projectDir;

      final cache = Cache.test(
        rootOverride: memoryFileSystem.directory('/cache'),
        flutterRoot: '/current/flutter',
        platform: fakePlatform,
        fileSystem: memoryFileSystem,
        processManager: FakeProcessManager.any(),
      );
      // Newer than this SDK's tools stamp, as when an IDE ran pub get with
      // another SDK, so stamp-based regeneration alone would keep it.
      final File toolsStamp = cache.getStampFileFor('flutter_tools')
        ..createSync(recursive: true)
        ..setLastModifiedSync(DateTime(2000));
      final File generatedXcconfig =
          projectDir.childDirectory('ios').childDirectory('Flutter').childFile('Generated.xcconfig')
            ..createSync(recursive: true)
            ..writeAsStringSync('FLUTTER_ROOT=/other/flutter\n')
            ..setLastModifiedSync(toolsStamp.lastModifiedSync().add(const Duration(days: 1)));

      final BuildIOSFrameworkCommand command = createBuildIOSFrameworkCommand(
        artifacts: Artifacts.test(fileSystem: memoryFileSystem),
        fileSystem: memoryFileSystem,
        logger: BufferLogger.test(),
        buildSystem: TestBuildSystem.all(BuildResult(success: true), (
          Target target,
          Environment environment,
        ) {
          final Directory output = environment.outputDir;
          output.childDirectory('App.framework').childFile('App').createSync(recursive: true);
          output
              .childDirectory('App.framework')
              .childDirectory('flutter_assets')
              .childFile('NativeAssetsManifest.json')
            ..createSync(recursive: true)
            ..writeAsStringSync('{"format-version": [1, 0, 0], "native-assets": {}}');
        }),
        platform: fakePlatform,
        cache: cache,
        codesign: FakeDarwinAddToAppCodesigning(),
        pub: FakePub(),
      );

      // Mock engine artifacts. _TestArtifacts uses a string like this for getArtifactPath.
      memoryFileSystem
          .directory('Artifact.flutterXcframework.TargetPlatform.ios.debug')
          .createSync(recursive: true);
      projectDir.childDirectory('.dart_tool').childDirectory('flutter_build')
        ..createSync(recursive: true)
        ..childFile('link_hooks_result.json')
            .writeAsStringSync('{"codeAssets": [], "dataAssets": [], "dependencies": []}');

      await createTestCommandRunner(command)
          .run(<String>['ios-framework', '--no-plugins', '--no-profile', '--no-release']);

      final String contents = generatedXcconfig.readAsStringSync();
      expect(contents, contains('FLUTTER_ROOT=/current/flutter\n'));
      expect(contents, isNot(contains('/other/flutter')));
    });
  });

  group('native assets', () {
    late FakeFlutterVersion fakeFlutterVersion;
    late Cache cache;

    setUp(() {
      fakeFlutterVersion = FakeFlutterVersion(
        frameworkVersion: '1.13.11',
        gitTagVersion: const GitTagVersion(
          x: 1,
          y: 13,
          z: 11,
          commits: 0,
          hash: 'abcdef',
          gitTag: '1.13.11',
        ),
      );
      final Directory rootOverride = memoryFileSystem.directory('cache');
      cache = Cache.test(
        rootOverride: rootOverride,
        platform: fakePlatform,
        fileSystem: memoryFileSystem,
        processManager: FakeProcessManager.any(),
      );
    });

    test('throws if simulator contains extra assets', () async {
      final Directory projectDir = memoryFileSystem.directory('project')..createSync();
      projectDir.childDirectory('ios').createSync();
      projectDir.childDirectory('ios').childDirectory('Pods').createSync();
      projectDir.childDirectory('lib').childFile('main.dart').createSync(recursive: true);
      projectDir.childDirectory('.dart_tool').childFile('package_config.json')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '{"configVersion": 2, "packages": [{"name": "project", "rootUri": "../", "packageUri": "lib/", "languageVersion": "3.0"}]}',
        );
      projectDir
          .childDirectory('.dart_tool')
          .childFile('package_graph.json')
          .writeAsStringSync(
            '{"configVersion": 1, "packages": [{"name": "project", "rootUri": "..", "packageUri": "lib/", "dependencies": []}]}',
          );
      projectDir.childFile('pubspec.yaml').writeAsStringSync('name: project');
      projectDir.childFile('.metadata').createSync();
      memoryFileSystem.currentDirectory = projectDir;

      final BuildIOSFrameworkCommand command = createBuildIOSFrameworkCommand(
        artifacts: Artifacts.test(fileSystem: memoryFileSystem),
        fileSystem: memoryFileSystem,
        logger: BufferLogger.test(),
        buildSystem: TestBuildSystem.all(BuildResult(success: true), (
          Target target,
          Environment environment,
        ) {
          final Directory output = environment.outputDir;
          output.childDirectory('App.framework').childFile('App').createSync(recursive: true);
          final File manifest = output
              .childDirectory('App.framework')
              .childDirectory('flutter_assets')
              .childFile('NativeAssetsManifest.json');
          manifest.createSync(recursive: true);
          if (output.path.contains('iphoneos')) {
            manifest.writeAsStringSync('{"format-version": [1, 0, 0], "native-assets": {}}');
          } else {
            manifest.writeAsStringSync(
              '{"format-version": [1, 0, 0], "native-assets": {"ios_x64": {"package:project/asset1": ["absolute", "Foo.framework/Foo"]}}}',
            );
          }
        }),
        platform: fakePlatform,
        flutterVersion: fakeFlutterVersion,
        cache: cache,
        codesign: FakeDarwinAddToAppCodesigning(),
      );

      // Mock engine artifacts. _TestArtifacts uses a string like this for getArtifactPath.
      memoryFileSystem
          .directory('Artifact.flutterXcframework.TargetPlatform.ios.debug')
          .createSync(recursive: true);

      final Directory buildDir =
          projectDir.childDirectory('.dart_tool').childDirectory('flutter_build')
            ..createSync(recursive: true);
      buildDir
          .childFile('link_hooks_result.json')
          .writeAsStringSync('{"codeAssets": [], "dataAssets": [], "dependencies": []}');

      final CommandRunner<void> runner = createTestCommandRunner(command);
      await expectLater(
        () => runner.run(<String>[
          'ios-framework',
          '--no-pub',
          '--no-plugins',
          '--no-profile',
          '--no-release',
        ]),
        throwsToolExit(
          message: 'The simulator build contains a code asset "package:project/asset1" that is not present in the physical device build.',
        ),
      );
    });

    test('throws if framework names are inconsistent', () async {
      final Directory projectDir = memoryFileSystem.directory('project')..createSync();
      projectDir.childDirectory('ios').createSync();
      projectDir.childDirectory('ios').childDirectory('Pods').createSync();
      projectDir.childDirectory('lib').childFile('main.dart').createSync(recursive: true);
      projectDir.childDirectory('.dart_tool').childFile('package_config.json')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '{"configVersion": 2, "packages": [{"name": "project", "rootUri": "../", "packageUri": "lib/", "languageVersion": "3.0"}]}',
        );
      projectDir
          .childDirectory('.dart_tool')
          .childFile('package_graph.json')
          .writeAsStringSync(
            '{"configVersion": 1, "packages": [{"name": "project", "rootUri": "..", "packageUri": "lib/", "dependencies": []}]}',
          );
      projectDir.childFile('pubspec.yaml').writeAsStringSync('name: project');
      projectDir.childFile('.metadata').createSync();
      memoryFileSystem.currentDirectory = projectDir;

      final BuildIOSFrameworkCommand command = createBuildIOSFrameworkCommand(
        artifacts: Artifacts.test(fileSystem: memoryFileSystem),
        fileSystem: memoryFileSystem,
        logger: BufferLogger.test(),
        buildSystem: TestBuildSystem.all(BuildResult(success: true), (
          Target target,
          Environment environment,
        ) {
          final Directory output = environment.outputDir;
          output.childDirectory('App.framework').childFile('App').createSync(recursive: true);
          final File manifest = output
              .childDirectory('App.framework')
              .childDirectory('flutter_assets')
              .childFile('NativeAssetsManifest.json');
          manifest.createSync(recursive: true);
          if (output.path.contains('iphoneos')) {
            manifest.writeAsStringSync(
              '{"format-version": [1, 0, 0], "native-assets": {"ios_arm64": {"package:project/asset1": ["absolute", "Foo.framework/Foo"]}}}',
            );
          } else {
            manifest.writeAsStringSync(
              '{"format-version": [1, 0, 0], "native-assets": {"ios_x64": {"package:project/asset1": ["absolute", "Bar.framework/Bar"]}}}',
            );
          }
        }),
        platform: fakePlatform,
        flutterVersion: fakeFlutterVersion,
        cache: cache,
        codesign: FakeDarwinAddToAppCodesigning(),
      );

      // Mock engine artifacts
      memoryFileSystem
          .directory('Artifact.flutterXcframework.TargetPlatform.ios.debug')
          .createSync(recursive: true);

      final Directory buildDir =
          projectDir.childDirectory('.dart_tool').childDirectory('flutter_build')
            ..createSync(recursive: true);
      buildDir
          .childFile('link_hooks_result.json')
          .writeAsStringSync('{"codeAssets": [], "dataAssets": [], "dependencies": []}');

      final CommandRunner<void> runner = createTestCommandRunner(command);
      await expectLater(
        () => runner.run(<String>[
          'ios-framework',
          '--no-pub',
          '--no-plugins',
          '--no-profile',
          '--no-release',
        ]),
        throwsToolExit(
          message:
              'Consistent code asset framework names are required for XCFramework creation.\n'
              'The asset "package:project/asset1" has different framework paths across platforms:',
        ),
      );
    });
  });

  group('build macos-framework', () {
    test('prints migration warning', () async {
      memoryFileSystem.currentDirectory
          .childFile('pubspec.yaml')
          .writeAsStringSync('name: project');
      memoryFileSystem.currentDirectory
          .childDirectory('lib')
          .childFile('main.dart')
          .createSync(recursive: true);
      final logger = BufferLogger.test();
      final BuildMacOSFrameworkCommand command = createBuildMacOSFrameworkCommand(
        fileSystem: memoryFileSystem,
        logger: logger,
        platform: fakePlatform,
      );
      final CommandRunner<void> runner = createTestCommandRunner(command);

      await expectLater(
        () => runner.run(<String>['macos-framework', '--no-pub']),
        throwsToolExit(message: 'Project does not support macOS'),
      );
      expect(
        logger.warningText,
        contains(
          'The "flutter build macos-framework" command is deprecated and has been replaced by '
          '"flutter build swift-package --platform macos".',
        ),
      );
      expect(
        logger.warningText,
        contains('https://docs.flutter.dev/add-to-app/macos/project-setup'),
      );
    });

    group('podspec', () {
      const engineRevision = '0123456789abcdef';
      late Cache cache;

      setUp(() {
        final Directory rootOverride = memoryFileSystem.directory('cache');
        cache = Cache.test(
          rootOverride: rootOverride,
          platform: fakePlatform,
          fileSystem: memoryFileSystem,
          processManager: FakeProcessManager.any(),
        );
        rootOverride.childDirectory('bin').childDirectory('cache').childFile('engine.stamp')
          ..createSync(recursive: true)
          ..writeAsStringSync(engineRevision);
      });

      test('version unknown', () async {
        const frameworkVersion = '0.0.0-unknown';
        final fakeFlutterVersion = FakeFlutterVersion(frameworkVersion: frameworkVersion);

        final BuildMacOSFrameworkCommand command = createBuildMacOSFrameworkCommand(
          fileSystem: memoryFileSystem,
          logger: BufferLogger.test(),
          buildSystem: TestBuildSystem.all(BuildResult(success: true)),
          platform: fakePlatform,
          flutterVersion: fakeFlutterVersion,
          cache: cache,
          codesign: FakeDarwinAddToAppCodesigning(),
        );

        expect(
          () => command.produceFlutterPodspec(BuildMode.debug, outputDirectory),
          throwsToolExit(
            message:
                '--cocoapods is only supported on the beta or stable channel. Detected version is $frameworkVersion',
          ),
        );
      });

      test('throws when not on a released version', () async {
        const frameworkVersion = 'v1.13.10+hotfix.14.pre.2';
        const gitTagVersion = GitTagVersion(
          x: 1,
          y: 13,
          z: 10,
          hotfix: 13,
          commits: 2,
          hash: '',
          gitTag: frameworkVersion,
        );
        final fakeFlutterVersion = FakeFlutterVersion(
          gitTagVersion: gitTagVersion,
          frameworkVersion: frameworkVersion,
        );

        final BuildMacOSFrameworkCommand command = createBuildMacOSFrameworkCommand(
          fileSystem: memoryFileSystem,
          logger: BufferLogger.test(),
          buildSystem: TestBuildSystem.all(BuildResult(success: true)),
          platform: fakePlatform,
          flutterVersion: fakeFlutterVersion,
          cache: cache,
          codesign: FakeDarwinAddToAppCodesigning(),
        );

        expect(
          () => command.produceFlutterPodspec(BuildMode.debug, outputDirectory),
          throwsToolExit(
            message:
                '--cocoapods is only supported on the beta or stable channel. Detected version is $frameworkVersion',
          ),
        );
      });

      test('throws when license not found', () async {
        final fakeFlutterVersion = FakeFlutterVersion(
          gitTagVersion: const GitTagVersion(
            x: 1,
            y: 13,
            z: 10,
            hotfix: 13,
            commits: 0,
            hash: '',
            gitTag: '1.13.10+hotfix.14.pre.0',
          ),
        );

        final BuildMacOSFrameworkCommand command = createBuildMacOSFrameworkCommand(
          fileSystem: memoryFileSystem,
          logger: BufferLogger.test(),
          buildSystem: TestBuildSystem.all(BuildResult(success: true)),
          platform: fakePlatform,
          flutterVersion: fakeFlutterVersion,
          cache: cache,
          codesign: FakeDarwinAddToAppCodesigning(),
        );

        expect(
          () => command.produceFlutterPodspec(BuildMode.debug, outputDirectory),
          throwsToolExit(message: 'Could not find license'),
        );
      });

      group('is created', () {
        const frameworkVersion = 'v1.13.11+hotfix.13';
        const licenseText = 'This is the license!';

        setUp(() {
          cache.getLicenseFile()
            ..createSync(recursive: true)
            ..writeAsStringSync(licenseText);
        });

        group('on master channel', () {
          test('created when forced', () async {
            const gitTagVersion = GitTagVersion(
              x: 1,
              y: 13,
              z: 11,
              hotfix: 13,
              commits: 100,
              hash: '',
              gitTag: '$frameworkVersion.pre.100',
            );
            final fakeFlutterVersion = FakeFlutterVersion(
              gitTagVersion: gitTagVersion,
              frameworkVersion: frameworkVersion,
            );

            final BuildMacOSFrameworkCommand command = createBuildMacOSFrameworkCommand(
              fileSystem: memoryFileSystem,
              logger: BufferLogger.test(),
              buildSystem: TestBuildSystem.all(BuildResult(success: true)),
              platform: fakePlatform,
              flutterVersion: fakeFlutterVersion,
              cache: cache,
              codesign: FakeDarwinAddToAppCodesigning(),
            );
            command.produceFlutterPodspec(BuildMode.debug, outputDirectory, force: true);

            final File expectedPodspec = outputDirectory.childFile('FlutterMacOS.podspec');
            expect(expectedPodspec.existsSync(), isTrue);
          });
        });

        group('not on master channel', () {
          late FakeFlutterVersion fakeFlutterVersion;
          setUp(() {
            const gitTagVersion = GitTagVersion(
              x: 1,
              y: 13,
              z: 11,
              hotfix: 13,
              commits: 0,
              hash: '',
              gitTag: '$frameworkVersion.pre.0',
            );
            fakeFlutterVersion = FakeFlutterVersion(
              gitTagVersion: gitTagVersion,
              frameworkVersion: frameworkVersion,
            );
          });

          test('contains license and version', () async {
            final BuildMacOSFrameworkCommand command = createBuildMacOSFrameworkCommand(
              fileSystem: memoryFileSystem,
              logger: BufferLogger.test(),
              buildSystem: TestBuildSystem.all(BuildResult(success: true)),
              platform: fakePlatform,
              flutterVersion: fakeFlutterVersion,
              cache: cache,
              codesign: FakeDarwinAddToAppCodesigning(),
            );
            command.produceFlutterPodspec(BuildMode.debug, outputDirectory);

            final File expectedPodspec = outputDirectory.childFile('FlutterMacOS.podspec');
            final String podspecContents = expectedPodspec.readAsStringSync();
            expect(podspecContents, contains("'1.13.1113'"));
            expect(podspecContents, contains('# $frameworkVersion'));
            expect(podspecContents, contains(licenseText));
          });

          test('debug URL', () async {
            final BuildMacOSFrameworkCommand command = createBuildMacOSFrameworkCommand(
              fileSystem: memoryFileSystem,
              logger: BufferLogger.test(),
              buildSystem: TestBuildSystem.all(BuildResult(success: true)),
              platform: fakePlatform,
              flutterVersion: fakeFlutterVersion,
              cache: cache,
              codesign: FakeDarwinAddToAppCodesigning(),
            );
            command.produceFlutterPodspec(BuildMode.debug, outputDirectory);

            final File expectedPodspec = outputDirectory.childFile('FlutterMacOS.podspec');
            final String podspecContents = expectedPodspec.readAsStringSync();
            expect(
              podspecContents,
              contains(
                "'$storageBaseUrl/flutter_infra_release/flutter/$engineRevision/darwin-x64/FlutterMacOS.framework.zip'",
              ),
            );
          });

          test('profile URL', () async {
            final BuildMacOSFrameworkCommand command = createBuildMacOSFrameworkCommand(
              fileSystem: memoryFileSystem,
              logger: BufferLogger.test(),
              buildSystem: TestBuildSystem.all(BuildResult(success: true)),
              platform: fakePlatform,
              flutterVersion: fakeFlutterVersion,
              cache: cache,
              codesign: FakeDarwinAddToAppCodesigning(),
            );
            command.produceFlutterPodspec(BuildMode.profile, outputDirectory);

            final File expectedPodspec = outputDirectory.childFile('FlutterMacOS.podspec');
            final String podspecContents = expectedPodspec.readAsStringSync();
            expect(
              podspecContents,
              contains(
                "'$storageBaseUrl/flutter_infra_release/flutter/$engineRevision/darwin-x64-profile/FlutterMacOS.framework.zip'",
              ),
            );
          });

          test('release URL', () async {
            final BuildMacOSFrameworkCommand command = createBuildMacOSFrameworkCommand(
              fileSystem: memoryFileSystem,
              logger: BufferLogger.test(),
              buildSystem: TestBuildSystem.all(BuildResult(success: true)),
              platform: fakePlatform,
              flutterVersion: fakeFlutterVersion,
              cache: cache,
              codesign: FakeDarwinAddToAppCodesigning(),
            );
            command.produceFlutterPodspec(BuildMode.release, outputDirectory);

            final File expectedPodspec = outputDirectory.childFile('FlutterMacOS.podspec');
            final String podspecContents = expectedPodspec.readAsStringSync();
            expect(
              podspecContents,
              contains(
                "'$storageBaseUrl/flutter_infra_release/flutter/$engineRevision/darwin-x64-release/FlutterMacOS.framework.zip'",
              ),
            );
          });
        });
      });
    });

    test('sets kSdkRoot to the macOS SDK path', () async {
      final Directory projectDir = memoryFileSystem.directory('project')..createSync();
      projectDir.childDirectory('macos').createSync();
      projectDir.childDirectory('lib').childFile('main.dart').createSync(recursive: true);
      projectDir.childDirectory('.dart_tool').childFile('package_config.json')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '{"configVersion": 2, "packages": [{"name": "project", "rootUri": "../", "packageUri": "lib/", "languageVersion": "3.0"}]}',
        );
      projectDir
          .childDirectory('.dart_tool')
          .childFile('package_graph.json')
          .writeAsStringSync(
            '{"configVersion": 1, "packages": [{"name": "project", "rootUri": "..", "packageUri": "lib/", "dependencies": []}]}',
          );
      projectDir.childFile('pubspec.yaml').writeAsStringSync('name: project');
      projectDir.childFile('.metadata').createSync();
      memoryFileSystem.currentDirectory = projectDir;

      // Mock engine artifacts. _TestArtifacts uses a string like this for getArtifactPath.
      memoryFileSystem
          .directory('Artifact.flutterMacOSXcframework.TargetPlatform.darwin.release')
          .createSync(recursive: true);

      Map<String, String>? defines;
      final BuildMacOSFrameworkCommand command = createBuildMacOSFrameworkCommand(
        artifacts: Artifacts.test(fileSystem: memoryFileSystem),
        fileSystem: memoryFileSystem,
        logger: BufferLogger.test(),
        // Fail the build once the defines are captured, to stop before
        // XCFramework creation.
        buildSystem: TestBuildSystem.all(BuildResult(success: false), (
          Target target,
          Environment environment,
        ) {
          defines = environment.defines;
        }),
        platform: fakePlatform,
        processManager: FakeProcessManager.any(),
        codesign: FakeDarwinAddToAppCodesigning(),
      );

      final CommandRunner<void> runner = createTestCommandRunner(command);
      await expectLater(
        () => runner.run(<String>[
          'macos-framework',
          '--no-pub',
          '--no-plugins',
          '--no-debug',
          '--no-profile',
        ]),
        throwsToolExit(message: 'The App.xcframework build failed.'),
      );
      expect(defines, isNotNull);
      expect(defines![kSdkRoot], '/fake/macos/sdk/path');
    });
  });

  group('XCFrameworks', () {
    late MemoryFileSystem fileSystem;
    late FakeProcessManager fakeProcessManager;

    setUp(() {
      fileSystem = MemoryFileSystem.test();
      fakeProcessManager = FakeProcessManager.empty();
    });

    test('created and codesigned', () async {
      final Directory frameworkA = fileSystem.directory('FrameworkA.framework')..createSync();
      final Directory frameworkB = fileSystem.directory('FrameworkB.framework')..createSync();
      final Directory output = fileSystem.directory('output');

      fakeProcessManager.addCommands([
        FakeCommand(
          command: <String>[
            'xcrun',
            'xcodebuild',
            '-create-xcframework',
            '-framework',
            frameworkA.path,
            '-framework',
            frameworkB.path,
            '-output',
            output.childDirectory('Combine.xcframework').path,
          ],
        ),
        FakeCommand(
          command: [
            'codesign',
            '--force',
            '--sign',
            'Apple Development: Company (TEAM_ID)',
            '--timestamp=none',
            output.childDirectory('Combine.xcframework').path,
          ],
        ),
      ]);
      await BuildFrameworkCommand.produceXCFramework(
        <Directory>[frameworkA, frameworkB],
        'Combine',
        output,
        fakeProcessManager,
        'Apple Development: Company (TEAM_ID)',
        BuildMode.debug,
      );
      expect(fakeProcessManager, hasNoRemainingExpectations);
    });

    test('created with symbols', () async {
      final Directory parentA = fileSystem.directory('FrameworkA')..createSync();
      final File dSYMA = parentA.childFile('FrameworkA.framework.dSYM')..createSync();
      final Directory frameworkA = parentA.childDirectory('FrameworkA.framework')..createSync();
      // Flutter.framework.dSYM should be correctly filtered out.
      parentA.childFile('Flutter.framework.dSYM').createSync();

      final Directory parentB = fileSystem.directory('FrameworkB')..createSync();
      final File dSYMB = parentB.childFile('FrameworkB.framework.dSYM')..createSync();
      final Directory frameworkB = parentB.childDirectory('FrameworkB.framework')..createSync();
      final Directory output = fileSystem.directory('output');

      fakeProcessManager.addCommand(
        FakeCommand(
          command: <String>[
            'xcrun',
            'xcodebuild',
            '-create-xcframework',
            '-framework',
            frameworkA.path,
            '-debug-symbols',
            dSYMA.path,
            '-framework',
            frameworkB.path,
            '-debug-symbols',
            dSYMB.path,
            '-output',
            output.childDirectory('Combine.xcframework').path,
          ],
        ),
      );
      await BuildFrameworkCommand.produceXCFramework(
        <Directory>[frameworkA, frameworkB],
        'Combine',
        output,
        fakeProcessManager,
        null,
        BuildMode.debug,
      );
      expect(fakeProcessManager, hasNoRemainingExpectations);
    });
  });

  group('profile mode warning', () {
    Future<(BufferLogger, FakeProcessManager, Directory)> runFrameworkBuild({
      required FlutterDarwinPlatform platform,
      required List<String> modes,
      List<String> extraArgs = const <String>[],
    }) async {
      final artifactPrefix = platform == .ios
          ? 'Artifact.flutterXcframework.TargetPlatform.ios'
          : 'Artifact.flutterMacOSXcframework.TargetPlatform.darwin';
      final fakeFlutterVersion = FakeFlutterVersion(
        frameworkVersion: '1.13.11',
        gitTagVersion: const GitTagVersion(
          x: 1,
          y: 13,
          z: 11,
          commits: 0,
          hash: 'abcdef',
          gitTag: '1.13.11',
        ),
      );
      final cache = Cache.test(
        rootOverride: memoryFileSystem.directory('cache'),
        platform: fakePlatform,
        fileSystem: memoryFileSystem,
        processManager: FakeProcessManager.any(),
      );
      final Directory projectDir = memoryFileSystem.directory('project')..createSync();
      projectDir.childDirectory(platform.name).createSync(recursive: true);
      if (platform == .ios) {
        final Directory ephemeral = projectDir
            .childDirectory('ios')
            .childDirectory('Flutter')
            .childDirectory('ephemeral');
        ephemeral.childFile('flutter_lldbinit').createSync(recursive: true);
        ephemeral.childFile('flutter_lldb_helper.py').createSync(recursive: true);
      }
      projectDir.childDirectory('lib').childFile('main.dart').createSync(recursive: true);
      writePackageConfigFiles(directory: projectDir, mainLibName: 'project');
      projectDir.childFile('pubspec.yaml').writeAsStringSync('name: project');
      projectDir.childFile('.metadata').createSync();
      memoryFileSystem.currentDirectory = projectDir;

      for (final mode in const <String>['debug', 'profile', 'release']) {
        memoryFileSystem.directory('$artifactPrefix.$mode').createSync(recursive: true);
      }

      final Directory frameworkOutput = memoryFileSystem.directory('/output');
      final fakeProcessManager = FakeProcessManager.empty();
      for (final mode in modes) {
        final Directory modeDir = frameworkOutput.childDirectory(mode);
        final command = <String>[
          'xcrun',
          'xcodebuild',
          '-create-xcframework',
          if (platform == .ios) ...<String>[
            '-framework',
            modeDir.childDirectory('iphoneos').childDirectory('App.framework').path,
            if (mode == 'Profile') ...<String>[
              '-debug-symbols',
              modeDir.childDirectory('iphoneos').childDirectory('App.framework.dSYM').path,
            ],
            '-framework',
            modeDir.childDirectory('iphonesimulator').childDirectory('App.framework').path,
          ] else ...<String>[
            '-framework',
            modeDir.childDirectory('macos').childDirectory('App.framework').path,
            if (mode == 'Profile') ...<String>[
              '-debug-symbols',
              modeDir.childDirectory('macos').childDirectory('App.framework.dSYM').path,
            ],
          ],
          '-output',
          modeDir.childDirectory('App.xcframework').path,
        ];
        fakeProcessManager.addCommand(
          FakeCommand(
            command: command,
            onRun: (_) {
              modeDir.childDirectory('App.xcframework').createSync(recursive: true);
            },
          ),
        );
      }

      final logger = BufferLogger.test();
      final buildSystem = TestBuildSystem.all(BuildResult(success: true), (
        Target target,
        Environment environment,
      ) {
        final Directory output = environment.outputDir;
        output.childDirectory('App.framework').childFile('App').createSync(recursive: true);
        if (target.name == 'profile_ios_bundle_flutter_assets' ||
            target.name == 'profile_macos_bundle_flutter_assets') {
          output.childDirectory('App.framework.dSYM').createSync(recursive: true);
        }
      });

      final BuildFrameworkCommand command = platform == .ios
          ? createBuildIOSFrameworkCommand(
              artifacts: Artifacts.test(fileSystem: memoryFileSystem),
              fileSystem: memoryFileSystem,
              logger: logger,
              processManager: fakeProcessManager,
              buildSystem: buildSystem,
              platform: fakePlatform,
              flutterVersion: fakeFlutterVersion,
              cache: cache,
              codesign: FakeDarwinAddToAppCodesigning(),
            )
          : createBuildMacOSFrameworkCommand(
              artifacts: Artifacts.test(fileSystem: memoryFileSystem),
              fileSystem: memoryFileSystem,
              logger: logger,
              processManager: fakeProcessManager,
              buildSystem: buildSystem,
              platform: fakePlatform,
              flutterVersion: fakeFlutterVersion,
              cache: cache,
              codesign: FakeDarwinAddToAppCodesigning(),
            );

      await createTestCommandRunner(command).run(<String>[
        '${platform.name}-framework',
        '--no-pub',
        '--no-plugins',
        '--output=${frameworkOutput.path}',
        ...extraArgs,
      ]);
      return (logger, fakeProcessManager, frameworkOutput);
    }

    for (final platform in const <FlutterDarwinPlatform>[.ios, .macos]) {
      test('build ${platform.name}-framework prints profile warning and skips VMService.xcframework', () async {
        final (
          BufferLogger logger,
          FakeProcessManager fakeProcessManager,
          Directory frameworkOutput,
        ) = await runFrameworkBuild(
          platform: platform,
          modes: const <String>['Debug', 'Profile', 'Release'],
        );

        expect(fakeProcessManager, hasNoRemainingExpectations);
        expect(
          logger.warningText,
          contains(
            'Profile mode is not supported by "flutter build ${platform.name}-framework". '
            'Please migrate to "flutter build swift-package --platform ${platform.name}" to use profile mode.',
          ),
        );
        final expectedFlutterArtifact = platform == .ios
            ? 'Artifact.flutterXcframework.TargetPlatform.ios.profile'
            : 'Artifact.flutterMacOSXcframework.TargetPlatform.darwin.profile';
        expect(
          frameworkOutput.childDirectory('Profile').childDirectory('App.xcframework').existsSync(),
          isTrue,
        );
        expect(
          frameworkOutput
              .childDirectory('Profile')
              .childDirectory(expectedFlutterArtifact)
              .existsSync(),
          isTrue,
        );
        for (final mode in const <String>['Debug', 'Profile', 'Release']) {
          expect(
            frameworkOutput
                .childDirectory(mode)
                .childDirectory('VMService.xcframework')
                .existsSync(),
            isFalse,
          );
        }
      });

      test(
        'build ${platform.name}-framework omits profile warning when --no-profile is passed',
        () async {
          final (
            BufferLogger logger,
            FakeProcessManager fakeProcessManager,
            Directory frameworkOutput,
          ) = await runFrameworkBuild(
            platform: platform,
            modes: const <String>['Debug'],
            extraArgs: const <String>['--debug', '--no-profile', '--no-release'],
          );

          expect(fakeProcessManager, hasNoRemainingExpectations);
          expect(logger.warningText, isNot(contains('Profile mode is not supported')));
          expect(
            frameworkOutput.childDirectory('Debug').childDirectory('App.xcframework').existsSync(),
            isTrue,
          );
          expect(frameworkOutput.childDirectory('Profile').existsSync(), isFalse);
        },
      );
    }
  });

  group('findCodeAssetFrameworkNames', () {
    late MemoryFileSystem fileSystem;

    setUp(() {
      fileSystem = MemoryFileSystem.test();
    });

    test('finds frameworks in native_assets', () {
      final Directory output = fileSystem.directory('output')..createSync();
      final Directory nativeAssets = output.childDirectory('native_assets')..createSync();
      nativeAssets.childDirectory('foo.framework').createSync();
      nativeAssets.childDirectory('bar.framework').createSync();
      nativeAssets.childDirectory('baz.framework.dSYM').createSync(); // Should be ignored
      nativeAssets.childFile('something_else').createSync(); // Should be ignored

      final Iterable<String> names = BuildFrameworkCommand.findCodeAssetFrameworkNames(output);
      expect(names, unorderedEquals(<String>['foo.framework', 'bar.framework']));
    });

    test('returns empty if native_assets does not exist', () {
      final Directory output = fileSystem.directory('output')..createSync();
      final Iterable<String> names = BuildFrameworkCommand.findCodeAssetFrameworkNames(output);
      expect(names, isEmpty);
    });

    test('parseNativeAssetsManifest for iOS', () {
      final Directory output = fileSystem.directory('output')..createSync();
      final File manifest = output
          .childDirectory('App.framework')
          .childDirectory('flutter_assets')
          .childFile('NativeAssetsManifest.json');
      manifest.createSync(recursive: true);
      manifest.writeAsStringSync('''
{
  "format-version": [1, 0, 0],
  "native-assets": {
    "ios_arm64": {
      "package:project/asset1": ["absolute", "@rpath/Foo.framework/Foo"],
      "package:project/asset2": ["absolute", "@rpath/Bar.framework/Bar"],
      "package:project/asset3": ["system", "/usr/lib/libsqlite3.dylib"]
    },
    "ios_x64": {
      "package:project/asset1": ["absolute", "@rpath/Foo.framework/Foo"]
    }
  }
}
''');

      final Map<String, String> assets = DarwinAddToAppNativeAssets.parseNativeAssetsManifest(
        output,
        FlutterDarwinPlatform.ios,
      );
      // Bundled assets are recorded under their install name and come back as
      // the location within the bundle. An asset that is not bundled has no
      // install name to strip.
      expect(assets, <String, String>{
        'package:project/asset1': 'Foo.framework/Foo',
        'package:project/asset2': 'Bar.framework/Bar',
        'package:project/asset3': '/usr/lib/libsqlite3.dylib',
      });
    });

    test('parseNativeAssetsManifest for macOS', () {
      final Directory output = fileSystem.directory('output')..createSync();
      final File manifest = output
          .childDirectory('App.framework')
          .childDirectory('Resources')
          .childDirectory('flutter_assets')
          .childFile('NativeAssetsManifest.json');
      manifest.createSync(recursive: true);
      manifest.writeAsStringSync('''
{
  "format-version": [1, 0, 0],
  "native-assets": {
    "macos_x64": {
      "package:project/asset1": ["absolute", "@rpath/Foo.framework/Foo"],
      "package:project/asset2": ["absolute", "@rpath/Bar.framework/Bar"]
    },
    "macos_arm64": {
      "package:project/asset1": ["absolute", "@rpath/Foo.framework/Foo"]
    }
  }
}
''');

      final Map<String, String> assets = DarwinAddToAppNativeAssets.parseNativeAssetsManifest(
        output,
        FlutterDarwinPlatform.macos,
      );
      expect(assets, <String, String>{
        'package:project/asset1': 'Foo.framework/Foo',
        'package:project/asset2': 'Bar.framework/Bar',
      });
    });
  });

  group('parseVendoredFrameworksFromPbxproj', () {
    late MemoryFileSystem fileSystem;
    late BufferLogger logger;
    late FakePlistParser fakePlistParser;

    setUp(() {
      fileSystem = MemoryFileSystem.test();
      logger = BufferLogger.test();
      fakePlistParser = FakePlistParser();
    });

    test('returns empty list when project file does not exist', () {
      final File projectFile = fileSystem.file('/nonexistent/project.pbxproj');
      fakePlistParser.setJsonContent(projectFile.path, null);

      final List<String> result = parseVendoredFrameworksFromPbxproj(
        projectFile,
        fakePlistParser,
        logger,
      );

      expect(result, isEmpty);
    });

    test('returns empty list when no Frameworks group exists', () {
      final File projectFile = fileSystem.file('/test/project.pbxproj')
        ..createSync(recursive: true);
      fakePlistParser.setJsonContent(projectFile.path, '''
{
  "objects": {
    "ABC123": {
      "isa": "PBXGroup",
      "name": "Sources",
      "children": ["DEF456"]
    }
  }
}
''');

      final List<String> result = parseVendoredFrameworksFromPbxproj(
        projectFile,
        fakePlistParser,
        logger,
      );

      expect(result, isEmpty);
    });

    test('parses frameworks from Frameworks group', () {
      final File projectFile = fileSystem.file('/test/project.pbxproj')
        ..createSync(recursive: true);
      fakePlistParser.setJsonContent(projectFile.path, '''
{
  "objects": {
    "GROUP1": {
      "isa": "PBXGroup",
      "name": "Frameworks",
      "children": ["REF1", "REF2"]
    },
    "REF1": {
      "isa": "PBXFileReference",
      "path": "MySDK.xcframework"
    },
    "REF2": {
      "isa": "PBXFileReference",
      "path": "AnotherSDK.framework"
    }
  }
}
''');

      final List<String> result = parseVendoredFrameworksFromPbxproj(
        projectFile,
        fakePlistParser,
        logger,
      );

      expect(result, containsAll(<String>['MySDK.xcframework', 'AnotherSDK.framework']));
    });

    test('skips non-framework files in Frameworks group', () {
      final File projectFile = fileSystem.file('/test/project.pbxproj')
        ..createSync(recursive: true);
      fakePlistParser.setJsonContent(projectFile.path, '''
{
  "objects": {
    "GROUP1": {
      "isa": "PBXGroup",
      "name": "Frameworks",
      "children": ["REF1", "REF2", "REF3"]
    },
    "REF1": {
      "isa": "PBXFileReference",
      "path": "MySDK.xcframework"
    },
    "REF2": {
      "isa": "PBXFileReference",
      "path": "libsomething.a"
    },
    "REF3": {
      "isa": "PBXFileReference",
      "path": "something.dylib"
    }
  }
}
''');

      final List<String> result = parseVendoredFrameworksFromPbxproj(
        projectFile,
        fakePlistParser,
        logger,
      );

      expect(result, <String>['MySDK.xcframework']);
    });

    test('handles multiple Frameworks groups', () {
      final File projectFile = fileSystem.file('/test/project.pbxproj')
        ..createSync(recursive: true);
      fakePlistParser.setJsonContent(projectFile.path, '''
{
  "objects": {
    "GROUP1": {
      "isa": "PBXGroup",
      "name": "Frameworks",
      "children": ["REF1"]
    },
    "GROUP2": {
      "isa": "PBXGroup",
      "name": "Frameworks",
      "children": ["REF2"]
    },
    "REF1": {
      "isa": "PBXFileReference",
      "path": "SDK1.xcframework"
    },
    "REF2": {
      "isa": "PBXFileReference",
      "path": "SDK2.xcframework"
    }
  }
}
''');

      final List<String> result = parseVendoredFrameworksFromPbxproj(
        projectFile,
        fakePlistParser,
        logger,
      );

      expect(result, containsAll(<String>['SDK1.xcframework', 'SDK2.xcframework']));
    });

    test('handles invalid JSON gracefully', () {
      final File projectFile = fileSystem.file('/test/project.pbxproj')
        ..createSync(recursive: true);
      fakePlistParser.setJsonContent(projectFile.path, 'not valid json');

      final List<String> result = parseVendoredFrameworksFromPbxproj(
        projectFile,
        fakePlistParser,
        logger,
      );

      expect(result, isEmpty);
    });
  });

  group('copyVendoredFrameworks', () {
    late MemoryFileSystem fileSystem;
    late FakeProcessManager fakeProcessManager;
    late FakePlatform fakePlatform;
    late BufferLogger logger;
    late FakePlistParser fakePlistParser;
    late Directory modeDirectory;
    late Directory hostAppRoot;
    late Cache cache;

    setUp(() {
      fileSystem = MemoryFileSystem.test();
      fakeProcessManager = FakeProcessManager.empty();
      fakePlatform = FakePlatform(operatingSystem: 'macos');
      logger = BufferLogger.test();
      fakePlistParser = FakePlistParser();
      cache = Cache.test(fileSystem: fileSystem, processManager: FakeProcessManager.any());

      modeDirectory = fileSystem.directory('/output/Debug')..createSync(recursive: true);
      hostAppRoot = fileSystem.directory('/project/ios')..createSync(recursive: true);
    });

    test('does nothing when Pods.xcodeproj does not exist', () async {
      final BuildIOSFrameworkCommand command = createBuildIOSFrameworkCommand(
        fileSystem: fileSystem,
        processManager: fakeProcessManager,
        logger: logger,
        buildSystem: TestBuildSystem.all(BuildResult(success: true)),
        platform: fakePlatform,
        flutterVersion: FakeFlutterVersion(),
        cache: cache,
        codesign: FakeDarwinAddToAppCodesigning(),
      );

      await command.copyVendoredFrameworks(modeDirectory, hostAppRoot, fakePlistParser);

      // Should not create any frameworks in output
      expect(modeDirectory.listSync(), isEmpty);
    });

    test('does nothing when parseVendoredFrameworksFromPbxproj returns empty list', () async {
      // Create project.pbxproj but with no frameworks
      final File projectFile =
          hostAppRoot
              .childDirectory('Pods')
              .childDirectory('Pods.xcodeproj')
              .childFile('project.pbxproj')
            ..createSync(recursive: true);
      fakePlistParser.setJsonContent(projectFile.path, '''
{
  "objects": {
    "ABC123": {
      "isa": "PBXGroup",
      "name": "Sources",
      "children": []
    }
  }
}
''');

      final BuildIOSFrameworkCommand command = createBuildIOSFrameworkCommand(
        fileSystem: fileSystem,
        processManager: fakeProcessManager,
        logger: logger,
        buildSystem: TestBuildSystem.all(BuildResult(success: true)),
        platform: fakePlatform,
        flutterVersion: FakeFlutterVersion(),
        cache: cache,
        codesign: FakeDarwinAddToAppCodesigning(),
      );

      await command.copyVendoredFrameworks(modeDirectory, hostAppRoot, fakePlistParser);

      // Should not create any frameworks in output
      expect(modeDirectory.listSync(), isEmpty);
    });

    test('skips Flutter.framework, Flutter.xcframework, App.framework, App.xcframework', () async {
      final File projectFile =
          hostAppRoot
              .childDirectory('Pods')
              .childDirectory('Pods.xcodeproj')
              .childFile('project.pbxproj')
            ..createSync(recursive: true);
      fakePlistParser.setJsonContent(projectFile.path, '''
{
  "objects": {
    "GROUP1": {
      "isa": "PBXGroup",
      "name": "Frameworks",
      "children": ["REF1", "REF2", "REF3", "REF4"]
    },
    "REF1": {
      "isa": "PBXFileReference",
      "path": "some/path/Flutter.framework"
    },
    "REF2": {
      "isa": "PBXFileReference",
      "path": "some/path/Flutter.xcframework"
    },
    "REF3": {
      "isa": "PBXFileReference",
      "path": "some/path/App.framework"
    },
    "REF4": {
      "isa": "PBXFileReference",
      "path": "some/path/App.xcframework"
    }
  }
}
''');

      // Create the framework directories in Pods (though they should be skipped)
      final Directory podsDir = hostAppRoot.childDirectory('Pods');
      podsDir
          .childDirectory('some')
          .childDirectory('path')
          .childDirectory('Flutter.framework')
          .createSync(recursive: true);
      podsDir
          .childDirectory('some')
          .childDirectory('path')
          .childDirectory('Flutter.xcframework')
          .createSync(recursive: true);
      podsDir
          .childDirectory('some')
          .childDirectory('path')
          .childDirectory('App.framework')
          .createSync(recursive: true);
      podsDir
          .childDirectory('some')
          .childDirectory('path')
          .childDirectory('App.xcframework')
          .createSync(recursive: true);

      final BuildIOSFrameworkCommand command = createBuildIOSFrameworkCommand(
        fileSystem: fileSystem,
        processManager: fakeProcessManager,
        logger: logger,
        buildSystem: TestBuildSystem.all(BuildResult(success: true)),
        platform: fakePlatform,
        flutterVersion: FakeFlutterVersion(),
        cache: cache,
        codesign: FakeDarwinAddToAppCodesigning(),
      );

      await command.copyVendoredFrameworks(modeDirectory, hostAppRoot, fakePlistParser);

      // Should not copy any of the Flutter/App frameworks
      expect(modeDirectory.listSync(), isEmpty);
    });

    test('copies xcframework directly to output', () async {
      final File projectFile =
          hostAppRoot
              .childDirectory('Pods')
              .childDirectory('Pods.xcodeproj')
              .childFile('project.pbxproj')
            ..createSync(recursive: true);
      fakePlistParser.setJsonContent(projectFile.path, '''
{
  "objects": {
    "GROUP1": {
      "isa": "PBXGroup",
      "name": "Frameworks",
      "children": ["REF1"]
    },
    "REF1": {
      "isa": "PBXFileReference",
      "path": "MySDK.xcframework"
    }
  }
}
''');

      // Create the xcframework with some content
      final Directory xcframework =
          hostAppRoot.childDirectory('Pods').childDirectory('MySDK.xcframework')
            ..createSync(recursive: true);
      xcframework.childFile('Info.plist').writeAsStringSync('plist content');
      xcframework.childDirectory('ios-arm64').createSync();

      final BuildIOSFrameworkCommand command = createBuildIOSFrameworkCommand(
        fileSystem: fileSystem,
        processManager: fakeProcessManager,
        logger: logger,
        buildSystem: TestBuildSystem.all(BuildResult(success: true)),
        platform: fakePlatform,
        flutterVersion: FakeFlutterVersion(),
        cache: cache,
        codesign: FakeDarwinAddToAppCodesigning(),
      );

      await command.copyVendoredFrameworks(modeDirectory, hostAppRoot, fakePlistParser);

      // Should copy the xcframework
      expect(modeDirectory.childDirectory('MySDK.xcframework').existsSync(), isTrue);
      expect(
        modeDirectory.childDirectory('MySDK.xcframework').childFile('Info.plist').existsSync(),
        isTrue,
      );
    });

    test('copies .framework directly to output', () async {
      final File projectFile =
          hostAppRoot
              .childDirectory('Pods')
              .childDirectory('Pods.xcodeproj')
              .childFile('project.pbxproj')
            ..createSync(recursive: true);
      fakePlistParser.setJsonContent(projectFile.path, '''
{
  "objects": {
    "GROUP1": {
      "isa": "PBXGroup",
      "name": "Frameworks",
      "children": ["REF1"]
    },
    "REF1": {
      "isa": "PBXFileReference",
      "path": "MySDK.framework"
    }
  }
}
''');

      // Create the framework
      final Directory framework =
          hostAppRoot.childDirectory('Pods').childDirectory('MySDK.framework')
            ..createSync(recursive: true);
      framework.childFile('MySDK').writeAsStringSync('binary');

      final BuildIOSFrameworkCommand command = createBuildIOSFrameworkCommand(
        fileSystem: fileSystem,
        processManager: fakeProcessManager,
        logger: logger,
        buildSystem: TestBuildSystem.all(BuildResult(success: true)),
        platform: fakePlatform,
        flutterVersion: FakeFlutterVersion(),
        cache: cache,
        codesign: FakeDarwinAddToAppCodesigning(),
      );

      await command.copyVendoredFrameworks(modeDirectory, hostAppRoot, fakePlistParser);

      // Should copy the framework directly (not create xcframework)
      expect(modeDirectory.childDirectory('MySDK.framework').existsSync(), isTrue);
      expect(
        modeDirectory.childDirectory('MySDK.framework').childFile('MySDK').readAsStringSync(),
        'binary',
      );
    });

    test('skips framework that does not exist on disk', () async {
      final File projectFile =
          hostAppRoot
              .childDirectory('Pods')
              .childDirectory('Pods.xcodeproj')
              .childFile('project.pbxproj')
            ..createSync(recursive: true);
      fakePlistParser.setJsonContent(projectFile.path, '''
{
  "objects": {
    "GROUP1": {
      "isa": "PBXGroup",
      "name": "Frameworks",
      "children": ["REF1"]
    },
    "REF1": {
      "isa": "PBXFileReference",
      "path": "NonExistent.xcframework"
    }
  }
}
''');

      // Don't create the framework - it should be skipped

      final BuildIOSFrameworkCommand command = createBuildIOSFrameworkCommand(
        fileSystem: fileSystem,
        processManager: fakeProcessManager,
        logger: logger,
        buildSystem: TestBuildSystem.all(BuildResult(success: true)),
        platform: fakePlatform,
        flutterVersion: FakeFlutterVersion(),
        cache: cache,
        codesign: FakeDarwinAddToAppCodesigning(),
      );

      await command.copyVendoredFrameworks(modeDirectory, hostAppRoot, fakePlistParser);

      // Should not create anything in output
      expect(modeDirectory.listSync(), isEmpty);
      // Should log trace message
      expect(logger.traceText, contains('Vendored framework not found'));
    });

    test('skips duplicate frameworks with same binary name', () async {
      final File projectFile =
          hostAppRoot
              .childDirectory('Pods')
              .childDirectory('Pods.xcodeproj')
              .childFile('project.pbxproj')
            ..createSync(recursive: true);
      fakePlistParser.setJsonContent(projectFile.path, '''
{
  "objects": {
    "GROUP1": {
      "isa": "PBXGroup",
      "name": "Frameworks",
      "children": ["REF1", "REF2"]
    },
    "REF1": {
      "isa": "PBXFileReference",
      "path": "path1/MySDK.xcframework"
    },
    "REF2": {
      "isa": "PBXFileReference",
      "path": "path2/MySDK.xcframework"
    }
  }
}
''');

      // Create both xcframeworks
      final Directory podsDir = hostAppRoot.childDirectory('Pods');
      final Directory xcframework1 =
          podsDir.childDirectory('path1').childDirectory('MySDK.xcframework')
            ..createSync(recursive: true);
      xcframework1.childFile('Info.plist').writeAsStringSync('plist1');

      final Directory xcframework2 =
          podsDir.childDirectory('path2').childDirectory('MySDK.xcframework')
            ..createSync(recursive: true);
      xcframework2.childFile('Info.plist').writeAsStringSync('plist2');

      final BuildIOSFrameworkCommand command = createBuildIOSFrameworkCommand(
        fileSystem: fileSystem,
        processManager: fakeProcessManager,
        logger: logger,
        buildSystem: TestBuildSystem.all(BuildResult(success: true)),
        platform: fakePlatform,
        flutterVersion: FakeFlutterVersion(),
        cache: cache,
        codesign: FakeDarwinAddToAppCodesigning(),
      );

      await command.copyVendoredFrameworks(modeDirectory, hostAppRoot, fakePlistParser);

      // Should only copy once
      expect(modeDirectory.childDirectory('MySDK.xcframework').existsSync(), isTrue);
      // Content should be from first one
      expect(
        modeDirectory
            .childDirectory('MySDK.xcframework')
            .childFile('Info.plist')
            .readAsStringSync(),
        'plist1',
      );
    });

    test('does not re-copy xcframework if already exists in output', () async {
      final File projectFile =
          hostAppRoot
              .childDirectory('Pods')
              .childDirectory('Pods.xcodeproj')
              .childFile('project.pbxproj')
            ..createSync(recursive: true);
      fakePlistParser.setJsonContent(projectFile.path, '''
{
  "objects": {
    "GROUP1": {
      "isa": "PBXGroup",
      "name": "Frameworks",
      "children": ["REF1"]
    },
    "REF1": {
      "isa": "PBXFileReference",
      "path": "MySDK.xcframework"
    }
  }
}
''');

      // Create the source xcframework
      final Directory xcframework =
          hostAppRoot.childDirectory('Pods').childDirectory('MySDK.xcframework')
            ..createSync(recursive: true);
      xcframework.childFile('Info.plist').writeAsStringSync('source plist');

      // Create existing xcframework in output with different content
      final Directory existingXcframework = modeDirectory.childDirectory('MySDK.xcframework')
        ..createSync(recursive: true);
      existingXcframework.childFile('Info.plist').writeAsStringSync('existing plist');

      final BuildIOSFrameworkCommand command = createBuildIOSFrameworkCommand(
        fileSystem: fileSystem,
        processManager: fakeProcessManager,
        logger: logger,
        buildSystem: TestBuildSystem.all(BuildResult(success: true)),
        platform: fakePlatform,
        flutterVersion: FakeFlutterVersion(),
        cache: cache,
        codesign: FakeDarwinAddToAppCodesigning(),
      );

      await command.copyVendoredFrameworks(modeDirectory, hostAppRoot, fakePlistParser);

      // Should not overwrite existing
      expect(
        modeDirectory
            .childDirectory('MySDK.xcframework')
            .childFile('Info.plist')
            .readAsStringSync(),
        'existing plist',
      );
    });

    test('does not skip frameworks whose names contain Flutter or App as a substring', () async {
      final File projectFile =
          hostAppRoot
              .childDirectory('Pods')
              .childDirectory('Pods.xcodeproj')
              .childFile('project.pbxproj')
            ..createSync(recursive: true);
      fakePlistParser.setJsonContent(projectFile.path, '''
{
  "objects": {
    "GROUP1": {
      "isa": "PBXGroup",
      "name": "Frameworks",
      "children": ["REF1", "REF2"]
    },
    "REF1": {
      "isa": "PBXFileReference",
      "path": "FairDynamicFlutter.framework"
    },
    "REF2": {
      "isa": "PBXFileReference",
      "path": "AppAuth.xcframework"
    }
  }
}
''');

      // Create the frameworks
      final Directory podsDir = hostAppRoot.childDirectory('Pods');
      final Directory fairFramework = podsDir.childDirectory('FairDynamicFlutter.framework')
        ..createSync(recursive: true);
      fairFramework.childFile('FairDynamicFlutter').writeAsStringSync('binary');

      final Directory appAuthFramework = podsDir.childDirectory('AppAuth.xcframework')
        ..createSync(recursive: true);
      appAuthFramework.childFile('Info.plist').writeAsStringSync('plist');

      final BuildIOSFrameworkCommand command = createBuildIOSFrameworkCommand(
        fileSystem: fileSystem,
        processManager: fakeProcessManager,
        logger: logger,
        buildSystem: TestBuildSystem.all(BuildResult(success: true)),
        platform: fakePlatform,
        flutterVersion: FakeFlutterVersion(),
        cache: cache,
        codesign: FakeDarwinAddToAppCodesigning(),
      );

      await command.copyVendoredFrameworks(modeDirectory, hostAppRoot, fakePlistParser);

      // Both should be copied, not skipped
      expect(modeDirectory.childDirectory('FairDynamicFlutter.framework').existsSync(), isTrue);
      expect(modeDirectory.childDirectory('AppAuth.xcframework').existsSync(), isTrue);
    });

    test('resolves paths with ../../../ prefix from CocoaPods virtual groups', () async {
      final File projectFile =
          hostAppRoot
              .childDirectory('Pods')
              .childDirectory('Pods.xcodeproj')
              .childFile('project.pbxproj')
            ..createSync(recursive: true);
      fakePlistParser.setJsonContent(projectFile.path, '''
{
  "objects": {
    "GROUP1": {
      "isa": "PBXGroup",
      "name": "Frameworks",
      "children": ["REF1"]
    },
    "REF1": {
      "isa": "PBXFileReference",
      "path": "../../../SomePlugin/Frameworks/MySDK.xcframework"
    }
  }
}
''');

      // Create the framework at the resolved path (Pods/SomePlugin/Frameworks/MySDK.xcframework)
      final Directory podsDir = hostAppRoot.childDirectory('Pods');
      final Directory xcframework =
          podsDir
              .childDirectory('SomePlugin')
              .childDirectory('Frameworks')
              .childDirectory('MySDK.xcframework')
            ..createSync(recursive: true);
      xcframework.childFile('Info.plist').writeAsStringSync('resolved plist');

      final BuildIOSFrameworkCommand command = createBuildIOSFrameworkCommand(
        fileSystem: fileSystem,
        processManager: fakeProcessManager,
        logger: logger,
        buildSystem: TestBuildSystem.all(BuildResult(success: true)),
        platform: fakePlatform,
        flutterVersion: FakeFlutterVersion(),
        cache: cache,
        codesign: FakeDarwinAddToAppCodesigning(),
      );

      await command.copyVendoredFrameworks(modeDirectory, hostAppRoot, fakePlistParser);

      expect(modeDirectory.childDirectory('MySDK.xcframework').existsSync(), isTrue);
      expect(
        modeDirectory
            .childDirectory('MySDK.xcframework')
            .childFile('Info.plist')
            .readAsStringSync(),
        'resolved plist',
      );
    });

    test('handles nested framework paths', () async {
      final File projectFile =
          hostAppRoot
              .childDirectory('Pods')
              .childDirectory('Pods.xcodeproj')
              .childFile('project.pbxproj')
            ..createSync(recursive: true);
      fakePlistParser.setJsonContent(projectFile.path, '''
{
  "objects": {
    "GROUP1": {
      "isa": "PBXGroup",
      "name": "Frameworks",
      "children": ["REF1"]
    },
    "REF1": {
      "isa": "PBXFileReference",
      "path": "SomePlugin/Frameworks/Vendored/MySDK.xcframework"
    }
  }
}
''');

      // Create the nested xcframework
      final Directory podsDir = hostAppRoot.childDirectory('Pods');
      final Directory xcframework =
          podsDir
              .childDirectory('SomePlugin')
              .childDirectory('Frameworks')
              .childDirectory('Vendored')
              .childDirectory('MySDK.xcframework')
            ..createSync(recursive: true);
      xcframework.childFile('Info.plist').writeAsStringSync('nested plist');

      final BuildIOSFrameworkCommand command = createBuildIOSFrameworkCommand(
        fileSystem: fileSystem,
        processManager: fakeProcessManager,
        logger: logger,
        buildSystem: TestBuildSystem.all(BuildResult(success: true)),
        platform: fakePlatform,
        flutterVersion: FakeFlutterVersion(),
        cache: cache,
        codesign: FakeDarwinAddToAppCodesigning(),
      );

      await command.copyVendoredFrameworks(modeDirectory, hostAppRoot, fakePlistParser);

      // Should copy the xcframework to output
      expect(modeDirectory.childDirectory('MySDK.xcframework').existsSync(), isTrue);
      expect(
        modeDirectory
            .childDirectory('MySDK.xcframework')
            .childFile('Info.plist')
            .readAsStringSync(),
        'nested plist',
      );
    });
  });
}

/// A fake PlistParser for testing that returns pre-configured JSON content.
class FakePlistParser extends PlistParser {
  FakePlistParser()
    : super(
        fileSystem: MemoryFileSystem.test(),
        logger: BufferLogger.test(),
        processManager: FakeProcessManager.any(),
      );

  final Map<String, String?> _jsonContentByPath = <String, String?>{};

  void setJsonContent(String path, String? content) {
    _jsonContentByPath[path] = content;
  }

  @override
  String? plistJsonContent(String filePath) {
    return _jsonContentByPath[filePath];
  }
}

class FakePub extends Fake implements Pub {
  @override
  Future<void> get({
    required PubContext context,
    required FlutterProject project,
    bool checkUpToDate = false,
    bool enforceLockfile = false,
    String? flutterRootOverride,
    bool offline = false,
    PubOutputMode outputMode = PubOutputMode.all,
    bool shouldSkipThirdPartyGenerator = true,
    bool upgrade = false,
  }) async {}
}

class FakeDarwinAddToAppCodesigning extends Fake implements DarwinAddToAppCodesigning {
  @override
  Future<String?> getCodesignIdentity({
    required BuildInfo buildInfo,
    required bool codesignEnabled,
    required String? codesignIdentityOption,
    required File identityFile,
    required XcodeBasedProject xcodeProject,
  }) async {
    return null;
  }
}

BuildIOSFrameworkCommand createBuildIOSFrameworkCommand({
  AppleContext? appleContext,
  Artifacts? artifacts,
  BuildSystem? buildSystem,
  Cache? cache,
  DarwinAddToAppCodesigning? codesign,
  FileSystem? fileSystem,
  FlutterVersion? flutterVersion,
  Logger? logger,
  Platform? platform,
  ProcessManager? processManager,
  Pub? pub,
  bool verboseHelp = false,
}) {
  final Platform effectivePlatform =
      platform ??
      FakePlatform(
        operatingSystem: 'macos',
        environment: const <String, String>{
          'FLUTTER_STORAGE_BASE_URL': 'https://fake.googleapis.com',
        },
      );
  final FileSystem effectiveFileSystem = fileSystem ?? MemoryFileSystem.test();
  final Logger effectiveLogger = logger ?? BufferLogger.test();
  final ProcessManager effectiveProcessManager = processManager ?? FakeProcessManager.any();
  final Cache effectiveCache =
      cache ??
      Cache.test(
        processManager: effectiveProcessManager,
        fileSystem: effectiveFileSystem,
        platform: effectivePlatform,
      );
  final AppleContext effectiveAppleContext = appleContext ?? FakeAppleContext();
  return BuildIOSFrameworkCommand(
    codesign: codesign ?? FakeDarwinAddToAppCodesigning(),
    context: TestBuildCommandContext(
      appleContext: effectiveAppleContext,
      buildSystem: buildSystem ?? TestBuildSystem.all(BuildResult(success: true)),
      pub: pub,
      templateRenderer: const MustacheTemplateRenderer(),
      toolContext: FakeToolContext(
        artifacts: artifacts,
        flutterVersion: flutterVersion,
        cache: effectiveCache,
        fs: effectiveFileSystem,
        logger: effectiveLogger,
        platform: effectivePlatform,
        processManager: effectiveProcessManager,
      ),
    ),
    verboseHelp: verboseHelp,
  );
}

BuildMacOSFrameworkCommand createBuildMacOSFrameworkCommand({
  AppleContext? appleContext,
  Artifacts? artifacts,
  BuildSystem? buildSystem,
  Cache? cache,
  DarwinAddToAppCodesigning? codesign,
  FileSystem? fileSystem,
  FlutterVersion? flutterVersion,
  Logger? logger,
  Platform? platform,
  ProcessManager? processManager,
  bool verboseHelp = false,
}) {
  final Platform effectivePlatform =
      platform ??
      FakePlatform(
        operatingSystem: 'macos',
        environment: const <String, String>{
          'FLUTTER_STORAGE_BASE_URL': 'https://fake.googleapis.com',
        },
      );
  final FileSystem effectiveFileSystem = fileSystem ?? MemoryFileSystem.test();
  final Logger effectiveLogger = logger ?? BufferLogger.test();
  final ProcessManager effectiveProcessManager = processManager ?? FakeProcessManager.any();
  final Cache effectiveCache =
      cache ??
      Cache.test(
        processManager: effectiveProcessManager,
        fileSystem: effectiveFileSystem,
        platform: effectivePlatform,
      );
  final AppleContext effectiveAppleContext = appleContext ?? FakeAppleContext();
  return BuildMacOSFrameworkCommand(
    codesign: codesign ?? FakeDarwinAddToAppCodesigning(),
    context: TestBuildCommandContext(
      appleContext: effectiveAppleContext,
      buildSystem: buildSystem ?? TestBuildSystem.all(BuildResult(success: true)),
      templateRenderer: const MustacheTemplateRenderer(),
      toolContext: FakeToolContext(
        artifacts: artifacts,
        flutterVersion: flutterVersion,
        cache: effectiveCache,
        fs: effectiveFileSystem,
        logger: effectiveLogger,
        platform: effectivePlatform,
        processManager: effectiveProcessManager,
      ),
    ),
    verboseHelp: verboseHelp,
  );
}
