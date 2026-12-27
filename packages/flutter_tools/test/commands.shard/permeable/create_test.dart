// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:args/command_runner.dart';
import 'package:file/memory.dart';
import 'package:file_testing/file_testing.dart';
import 'package:flutter_tools/src/android/gradle_utils.dart'
    show
        GradleUtils,
        templateAndroidGradlePluginVersion,
        templateAndroidGradlePluginVersionForModule,
        templateDefaultGradleVersion;
import 'package:flutter_tools/src/android/java.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/bot_detector.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/net.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/template.dart';
import 'package:flutter_tools/src/base/version.dart' as software;
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/create.dart';
import 'package:flutter_tools/src/commands/create_base.dart';
import 'package:flutter_tools/src/context/android_context.dart';
import 'package:flutter_tools/src/context/apple_context.dart';
import 'package:flutter_tools/src/context/tool_context.dart';
import 'package:flutter_tools/src/dart/pub.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/flutter_project_metadata.dart';
import 'package:flutter_tools/src/ios/plist_parser.dart';
import 'package:flutter_tools/src/isolated/mustache_template.dart';
import 'package:flutter_tools/src/macos/cocoapods.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:flutter_tools/src/version.dart';
import 'package:process/process.dart';
import 'package:pub_semver/pub_semver.dart';
import 'package:pubspec_parse/pubspec_parse.dart';
import 'package:unified_analytics/unified_analytics.dart';
import 'package:uuid/uuid.dart';
import 'package:yaml/yaml.dart';

import '../../src/common.dart';
import '../../src/contexts.dart';
import '../../src/fake_http_client.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';
import '../../src/pubspec_schema.dart';
import '../../src/test_flutter_command_runner.dart';
import 'utils/project_testing_utils.dart';

const _kNoPlatformsMessage =
    "You've created a plugin project that doesn't yet support any platforms.\n";
const frameworkRevision = '12345678';
const frameworkChannel = 'omega';
const _kDisabledPlatformRequestedMessage = 'currently not supported on your local environment.';
const _kIncompatibleJavaVersionMessage =
    'The configured version of Java detected may conflict with the';
final String _kIncompatibleAgpVersionForModule =
    Version.parse(templateAndroidGradlePluginVersion) <
        Version.parse(templateAndroidGradlePluginVersionForModule)
    ? templateAndroidGradlePluginVersionForModule
    : templateAndroidGradlePluginVersion;

// This needs to be created from the local platform due to re-entrant flutter calls made in this test.
FakePlatform _kNoColorTerminalPlatform() =>
    FakePlatform.fromPlatform(const LocalPlatform())..stdoutSupportsAnsi = false;
FakePlatform _kNoColorTerminalMacOSPlatform() => FakePlatform.fromPlatform(const LocalPlatform())
  ..stdoutSupportsAnsi = false
  ..operatingSystem = 'macos';

/// A [FakeFlutterVersion] whose [FakeFlutterVersion.frameworkRevision] can be
/// changed between `flutter create` runs, to simulate re-creating a platform
/// with a newer Flutter SDK revision.
class _MutableFakeFlutterVersion extends FakeFlutterVersion {
  _MutableFakeFlutterVersion(String revision, String branch)
    : _frameworkRevision = revision,
      super(frameworkRevision: revision, branch: branch);

  String _frameworkRevision;

  @override
  String get frameworkRevision => _frameworkRevision;

  set frameworkRevision(String value) {
    _frameworkRevision = value;
  }
}

const samplesIndexJson = '''
[
  { "id": "sample1" },
  { "id": "sample2" }
]''';

/// These files are generated for all project types.
const flutterPluginsIgnores = <String>['.flutter-plugins-dependencies'];

final localFs = LocalFileSystem.test(signals: FakeSignals());
const Platform localPlatform = LocalPlatform();
const ProcessManager localProcessManager = LocalProcessManager();
const BotDetector fakeBotDetector = FakeBotDetector(true);
late FakeFlutterVersion fakeFlutterVersion;
late BufferLogger logger;
late FakeStdio mockStdio;

CachedArtifacts _createLocalArtifacts({Platform? platform}) {
  final Platform resolvedPlatform = platform ?? localPlatform;
  final String flutterRoot = getFlutterRoot();
  final cache = Cache.test(
    flutterRoot: flutterRoot,
    rootOverride: localFs.directory(flutterRoot),
    fileSystem: localFs,
    logger: logger,
    platform: resolvedPlatform,
    processManager: localProcessManager,
  );
  return CachedArtifacts(
    fileSystem: localFs,
    platform: resolvedPlatform,
    cache: cache,
    operatingSystemUtils: FakeOperatingSystemUtils(),
  );
}

ToolContext _createToolContext({
  FileSystem? fs,
  FlutterVersion? flutterVersion,
  Platform? platform,
  ProcessManager? processManager,
}) {
  final FileSystem resolvedFs = fs ?? localFs;
  final Platform resolvedPlatform = platform ?? localPlatform;
  final ProcessManager resolvedProcessManager = processManager ?? localProcessManager;
  final String flutterRoot = getFlutterRoot();
  final cache = Cache.test(
    flutterRoot: flutterRoot,
    rootOverride: resolvedFs.directory(flutterRoot),
    fileSystem: resolvedFs,
    logger: logger,
    platform: resolvedPlatform,
    processManager: resolvedProcessManager,
  );
  return FakeToolContext(
    artifacts: CachedArtifacts(
      fileSystem: resolvedFs,
      platform: resolvedPlatform,
      cache: cache,
      operatingSystemUtils: FakeOperatingSystemUtils(),
    ),
    botDetector: fakeBotDetector,
    cache: cache,
    flutterVersion: flutterVersion ?? fakeFlutterVersion,
    fs: resolvedFs,
    logger: logger,
    platform: resolvedPlatform,
    processManager: resolvedProcessManager,
    stdio: mockStdio,
  );
}

void main() {
  late Directory tempDir;
  late Directory projectDir;
  late LoggingProcessManager loggingProcessManager;
  late FakeProcessManager fakeProcessManager;
  late FakeAnalytics fakeAnalytics;

  setUpAll(() async {
    Cache.disableLocking();
    await ensureFlutterToolsSnapshot();
  });

  setUp(() {
    loggingProcessManager = LoggingProcessManager();
    logger = BufferLogger.test();
    tempDir = localFs.systemTempDirectory.createTempSync('flutter_tools_create_test.');
    projectDir = tempDir.childDirectory('flutter_project');
    fakeFlutterVersion = FakeFlutterVersion(
      frameworkRevision: frameworkRevision,
      branch: frameworkChannel,
    );
    fakeProcessManager = FakeProcessManager.empty();
    mockStdio = FakeStdio();
    fakeAnalytics = getInitializedFakeAnalyticsInstance(
      fs: MemoryFileSystem.test(),
      fakeFlutterVersion: fakeFlutterVersion,
    );
  });

  tearDown(() {
    tryToDelete(tempDir);
  });

  tearDownAll(() async {
    await localFs.dispose();
    await restoreFlutterToolsSnapshot();
  });

  test('createAndroidIdentifier emits a valid identifier', () {
    final String identifier = CreateBase.createAndroidIdentifier('42org', '8project');
    expect(identifier.contains('.'), isTrue);

    final startsWithLetter = RegExp(r'^[a-zA-Z][\w]*$');
    final List<String> segments = identifier.split('.');
    for (final segment in segments) {
      expect(startsWithLetter.hasMatch(segment), isTrue);
    }
  });

  test('createUTIIdentifier emits a valid identifier', () {
    final String identifier = CreateBase.createUTIIdentifier('org@', 'project');
    expect(identifier.contains('.'), isTrue);
    expect(identifier.contains('@'), isFalse);
  });

  test('createWindowsIdentifier emits a GUID', () {
    final String identifier = CreateBase.createWindowsIdentifier('org', 'project');
    expect(Uuid.isValidUUID(fromString: identifier), isTrue);
  });

  test(
    'tool exits on Windows if given a drive letter without a path',
    () async {
      // Must use LocalFileSystem as it is dependent on dart:io handling of
      // Windows paths, which the MemoryFileSystem does not implement
      final Directory workingDir = localFs.directory(r'X:\path\to\working\dir');
      // Must use [io.IOOverrides] as directory.absolute depends on Directory.current
      // from dart:io.
      await io.IOOverrides.runZoned<Future<void>>(() async {
        // Verify IOOverrides is working
        expect(io.Directory.current, workingDir);
        final CreateCommand command = createCreateCommand();
        final CommandRunner<void> runner = _createCommandRunner(command);
        const driveName = 'X:';
        await expectToolExitLater(
          runner.run(<String>['create', '--project-name', 'test_app', '--offline', driveName]),
          contains('You attempted to create a flutter project at the path "$driveName"'),
        );
      }, getCurrentDirectory: () => workingDir);
    },
    skip: !io.Platform.isWindows, // [intended] relies on Windows file system
  );

  // Verify that we create a default project ('app') that is
  // well-formed.
  test('can create a default project', () async {
    await _createAndAnalyzeProject(
      projectDir,
      <String>['-a', 'java'],
      <String>[
        'analysis_options.yaml',
        'android/app/src/main/java/com/example/flutter_project/MainActivity.java',
        'android/app/src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java',
        'flutter_project.iml',
        'ios/Flutter/AppFrameworkInfo.plist',
        'ios/Runner/AppDelegate.swift',
        'ios/Runner/GeneratedPluginRegistrant.h',
        'ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-1024x1024@1x.png',
        'ios/Runner/Assets.xcassets/LaunchImage.imageset/LaunchImage.png',
        'lib/main.dart',
      ],
      analytics: fakeAnalytics,
      expectedGitignoreLines: flutterPluginsIgnores,
    );
    expect(logger.statusText, contains('In order to run your application, type:'));
    // Check that we're telling them about documentation
    expect(logger.statusText, contains('https://docs.flutter.dev/'));
    expect(logger.statusText, contains('https://api.flutter.dev/'));

    // Check for usage values sent in analytics
    expect(
      fakeAnalytics.sentEvents,
      contains(
        Event.commandUsageValues(
          workflow: 'create',
          commandHasTerminal: false,
          createAndroidLanguage: 'java',
        ),
      ),
    );

    // Check that the tests run clean
    return _runFlutterTest(projectDir);
  });

  test('can create a default project if empty directory exists', () async {
    await projectDir.create(recursive: true);
    await _createAndAnalyzeProject(
      projectDir,
      <String>['-a', 'java'],
      <String>[
        'analysis_options.yaml',
        'android/app/src/main/java/com/example/flutter_project/MainActivity.java',
        'android/app/src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java',
        'flutter_project.iml',
        'ios/Flutter/AppFrameworkInfo.plist',
        'ios/Runner/AppDelegate.swift',
        'ios/Runner/GeneratedPluginRegistrant.h',
      ],
    );
  });

  test('creates a module project correctly', () async {
    await _createAndAnalyzeProject(
      projectDir,
      <String>['--template=module'],
      <String>[
        '.android/app/',
        '.gitignore',
        'ios/Flutter',
        'ios/Runner/AppDelegate.swift',
        'ios/Runner/GeneratedPluginRegistrant.h',
        '.metadata',
        'analysis_options.yaml',
        'lib/main.dart',
        'pubspec.yaml',
        'README.md',
        'test/widget_test.dart',
      ],
      unexpectedPaths: <String>['android/', '.ios/'],
      expectedGitignoreLines: flutterPluginsIgnores,
    );
    expect(
      projectDir.childFile('pubspec.yaml').readAsStringSync(),
      contains('iosEphemeral: false'),
    );
    return _runFlutterTest(projectDir);
  });

  test('creates a module project correctly when iosEphemeral is not included', () async {
    // Generate a default module pubspec.yaml, remove iosEphemeral, and recreate
    // the project from only that pubspec.yaml to simulate an existing module
    // without iosEphemeral.
    await _createProject(projectDir, <String>['--template=module', '--no-pub'], <String>[]);
    final File pubspec = projectDir.childFile('pubspec.yaml');
    final String pubspecContent = pubspec.readAsStringSync();
    expect(pubspecContent, contains('iosEphemeral: false'));
    projectDir.deleteSync(recursive: true);
    projectDir.createSync(recursive: true);
    pubspec.writeAsStringSync(_removeIosEphemeralLine(pubspecContent));

    await _createAndAnalyzeProject(
      projectDir,
      <String>['--template=module'],
      <String>[
        '.android/app/',
        '.gitignore',
        '.ios/Flutter',
        '.ios/Runner/AppDelegate.h',
        '.ios/Runner/AppDelegate.m',
        '.metadata',
        'analysis_options.yaml',
        'lib/main.dart',
        'pubspec.yaml',
        'README.md',
        'test/widget_test.dart',
      ],
      unexpectedPaths: <String>['android/', 'ios/'],
      expectedGitignoreLines: flutterPluginsIgnores,
    );
    expect(
      projectDir.childFile('pubspec.yaml').readAsStringSync(),
      isNot(contains('iosEphemeral')),
    );
    return _runFlutterTest(projectDir);
  });

  test(
    'cannot create a project if non-empty non-project directory exists with .metadata',
    () async {
      await projectDir.absolute.childDirectory('blag').create(recursive: true);
      await projectDir.absolute.childFile('.metadata').writeAsString('project_type: blag\n');
      expect(
        () async => _createAndAnalyzeProject(
          projectDir,
          <String>[],
          <String>[],
          unexpectedPaths: <String>['android/', 'ios/', '.android/', '.ios/'],
          platform: _kNoColorTerminalPlatform(),
        ),
        throwsToolExit(message: 'Sorry, unable to detect the type of project to recreate'),
      );
    },
  );

  test('cannot create a project in flutter root', () async {
    final String flutterBin = localFs.path.join(
      getFlutterRoot(),
      'bin',
      localPlatform.isWindows ? 'flutter.bat' : 'flutter',
    );
    final ProcessResult exec = await Process.run(flutterBin, <String>[
      'create',
      'flutter_project',
    ], workingDirectory: getFlutterRoot());
    expect(exec.exitCode, 2);
    expect(exec.stderr, contains('Cannot create a project within the Flutter SDK'));
  });

  for (final (String description, List<String> examplesPath) in [
    ('examples', ['examples']),
    ('engine examples', ['engine', 'src', 'flutter', 'examples']),
    ('package examples', ['packages', 'flutter', 'examples']),
    ('dev', ['dev']),
  ]) {
    test('can create a project in the $description directory', () async {
      final String flutterBin = localFs.path.join(
        getFlutterRoot(),
        'bin',
        localPlatform.isWindows ? 'flutter.bat' : 'flutter',
      );
      final String examplesDirectory = localFs.path.joinAll([getFlutterRoot(), ...examplesPath]);
      const projectName = 'flutter_project';
      final ProcessResult exec = await Process.run(flutterBin, <String>[
        'create',
        projectName,
      ], workingDirectory: examplesDirectory);
      expect(exec.exitCode, 0);
      localFs.file(localFs.path.join(examplesDirectory, projectName)).deleteSync(recursive: true);
    });
  }

  test(
    'Will create an app project if non-empty non-project directory exists without .metadata',
    () async {
      await projectDir.absolute.childDirectory('blag').create(recursive: true);
      await projectDir.absolute.childDirectory('.idea').create(recursive: true);
      await _createAndAnalyzeProject(
        projectDir,
        <String>['-a', 'java'],
        <String>[
          'android/app/src/main/java/com/example/flutter_project/MainActivity.java',
          'android/app/src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java',
          'flutter_project.iml',
          'ios/Flutter/AppFrameworkInfo.plist',
          'ios/Runner/AppDelegate.swift',
          'ios/Runner/GeneratedPluginRegistrant.h',
        ],
        unexpectedPaths: <String>['.android/', '.ios/'],
      );
    },
  );

  test('detects and recreates an app project correctly', () async {
    await projectDir.absolute.childDirectory('lib').create(recursive: true);
    await projectDir.absolute.childDirectory('ios').create(recursive: true);
    await _createAndAnalyzeProject(
      projectDir,
      <String>['-a', 'java'],
      <String>[
        'android/app/src/main/java/com/example/flutter_project/MainActivity.java',
        'android/app/src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java',
        'flutter_project.iml',
        'ios/Flutter/AppFrameworkInfo.plist',
        'ios/Runner/AppDelegate.swift',
        'ios/Runner/GeneratedPluginRegistrant.h',
      ],
      unexpectedPaths: <String>['.android/', '.ios/'],
    );
  });

  test('detects and recreates a plugin project correctly', () async {
    await projectDir.create(recursive: true);
    await projectDir.absolute.childFile('.metadata').writeAsString('project_type: plugin\n');
    await _createAndAnalyzeProject(
      projectDir,
      <String>[],
      <String>['example/lib/main.dart', 'flutter_project.iml', 'lib/flutter_project.dart'],
      unexpectedPaths: <String>[
        'android/app/src/main/java/com/example/flutter_project/MainActivity.java',
        'android/src/main/java/com/example/flutter_project/FlutterProjectPlugin.java',
        'example/android/app/src/main/java/com/example/flutter_project_example/MainActivity.java',
      ],
    );
  });

  test('detects and recreates a package project correctly', () async {
    await projectDir.create(recursive: true);
    await projectDir.absolute.childFile('.metadata').writeAsString('project_type: package\n');
    return _createAndAnalyzeProject(
      projectDir,
      <String>[],
      <String>[
        'example/analysis_options.yaml',
        'example/ios/Runner/AppDelegate.swift',
        'example/lib/main.dart',
        'example/pubspec.yaml',
        'lib/flutter_project.dart',
        'test/flutter_project_test.dart',
      ],
      unexpectedPaths: <String>[
        'android/app/src/main/java/com/example/flutter_project/MainActivity.java',
        'android/src/main/java/com/example/flutter_project/FlutterProjectPlugin.java',
        'example/android/app/src/main/java/com/example/flutter_project_example/MainActivity.java',
        'example/ios/Runner/AppDelegate.h',
        'example/ios/Runner/main.m',
        'ios/Classes/FlutterProjectPlugin.h',
        'ios/Classes/FlutterProjectPlugin.m',
        'ios/Runner/AppDelegate.h',
        'ios/Runner/AppDelegate.swift',
        'ios/Runner/main.m',
        'lib/main.dart',
        'test/widget_test.dart',
      ],
    );
  });

  test('kotlin legacy app project', () async {
    return _createProject(
      projectDir,
      <String>['--no-pub', '--template=app', '--android-language=kotlin'],
      <String>[
        'android/app/src/main/kotlin/com/example/flutter_project/MainActivity.kt',
        'ios/Runner/AppDelegate.swift',
        'ios/Runner/Runner-Bridging-Header.h',
        'lib/main.dart',
        '.idea/libraries/KotlinJavaRuntime.xml',
      ],
      unexpectedPaths: <String>[
        'android/app/src/main/java/com/example/flutter_project/MainActivity.java',
        'ios/Runner/AppDelegate.h',
        'ios/Runner/AppDelegate.m',
        'ios/Runner/main.m',
      ],
    );
  });

  test('can create a package project', () async {
    await _createAndAnalyzeProject(
      projectDir,
      <String>['--template=package', '-a', 'java'],
      <String>[
        'analysis_options.yaml',
        'example/analysis_options.yaml',
        'example/android/app/src/main/java/com/example/flutter_project_example/MainActivity.java',
        'example/lib/main.dart',
        'example/pubspec.yaml',
        'lib/flutter_project.dart',
        'pubspec.yaml',
        'test/flutter_project_test.dart',
      ],
      unexpectedPaths: <String>[
        'android/app/src/main/java/com/example/flutter_project/MainActivity.java',
        'android/src/main/java/com/example/flutter_project/FlutterProjectPlugin.java',
        'android/app/src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java',
        'ios/Classes/FlutterProjectPlugin.h',
        'ios/Classes/FlutterProjectPlugin.m',
        'ios/Runner/AppDelegate.h',
        'ios/Runner/AppDelegate.m',
        'ios/Runner/GeneratedPluginRegistrant.h',
        'ios/Runner/GeneratedPluginRegistrant.m',
        'ios/Runner/main.m',
        'lib/main.dart',
        'test/widget_test.dart',
        'windows/flutter/generated_plugin_registrant.cc',
        'windows/flutter/generated_plugin_registrant.h',
        'windows/flutter/generated_plugins.cmake',
        'linux/flutter/generated_plugin_registrant.cc',
        'linux/flutter/generated_plugin_registrant.h',
        'linux/flutter/generated_plugins.cmake',
        'macos/Flutter/GeneratedPluginRegistrant.swift',
      ],
      expectedGitignoreLines: flutterPluginsIgnores,
    );
    return _runFlutterTest(projectDir);
  });

  Future<Map<String, VersionConstraint?>> createAndReadFlutterBounds(
    String frameworkVersion,
  ) async {
    final boundsByTemplate = <String, VersionConstraint?>{};
    for (final template in const <String>['package', 'plugin']) {
      final CreateCommand command = createCreateCommand(
        toolContext: _createToolContext(
          flutterVersion: FakeFlutterVersion(frameworkVersion: frameworkVersion),
        ),
      );
      final CommandRunner<void> runner = _createCommandRunner(command);
      final Directory targetDir = projectDir.childDirectory(template);
      await runner.run(<String>['create', '--template=$template', '--no-pub', targetDir.path]);
      final String rawPubspec = await targetDir.childFile('pubspec.yaml').readAsString();
      boundsByTemplate[template] = Pubspec.parse(rawPubspec).environment['flutter'];
    }
    return boundsByTemplate;
  }

  test('package and plugin projects set dynamic flutter SDK version bounds', () async {
    const expectedFlutterVersion = '3.13.0';
    final Map<String, VersionConstraint?> bounds = await createAndReadFlutterBounds(
      expectedFlutterVersion,
    );
    for (final VersionConstraint? constraint in bounds.values) {
      expect(constraint, VersionConstraint.parse('>=$expectedFlutterVersion'));
    }
  });

  test('strips pre-release commit count suffix from dynamic flutter SDK version bounds', () async {
    final Map<String, VersionConstraint?> bounds = await createAndReadFlutterBounds(
      '3.28.0-1.0.pre-42',
    );
    for (final VersionConstraint? constraint in bounds.values) {
      expect(constraint, VersionConstraint.parse('>=3.28.0-1.0.pre'));
      expect(constraint!.allows(Version.parse('3.28.0-1.0.pre-100')), isTrue);
    }
  });

  test('omits flutter SDK version bounds when framework version is unknown', () async {
    final Map<String, VersionConstraint?> bounds = await createAndReadFlutterBounds(
      kUnknownFrameworkVersion,
    );
    for (final VersionConstraint? constraint in bounds.values) {
      expect(constraint, isNull);
    }
  });

  test('can create a plugin project', () async {
    await _createAndAnalyzeProject(
      projectDir,
      <String>['--template=plugin', '-a', 'java'],
      <String>[
        'analysis_options.yaml',
        'LICENSE',
        'README.md',
        'example/lib/main.dart',
        'flutter_project.iml',
        'lib/flutter_project.dart',
      ],
      unexpectedPaths: <String>[
        'android/src/main/java/com/example/flutter_project/FlutterProjectPlugin.java',
        'example/android/app/src/main/java/com/example/flutter_project_example/MainActivity.java',
        'lib/flutter_project_web.dart',
      ],
      expectedGitignoreLines: flutterPluginsIgnores,
    );
    return _runFlutterTest(projectDir.childDirectory('example'));
  });

  test('plugin project supports web', () async {
    await _createAndAnalyzeProject(
      projectDir,
      <String>['--template=plugin', '--platform=web'],
      <String>['lib/flutter_project.dart', 'lib/flutter_project_web.dart'],
      featureFlags: TestFeatureFlags(isWebEnabled: true),
    );
    final String rawPubspec = await projectDir.childFile('pubspec.yaml').readAsString();
    final pubspec = Pubspec.parse(rawPubspec);
    // Expect the dependency on flutter_web_plugins exists
    expect(pubspec.dependencies, contains('flutter_web_plugins'));
    // The platform is correctly registered
    final web = ((pubspec.flutter!['plugin'] as YamlMap)['platforms'] as YamlMap)['web'] as YamlMap;
    expect(web['pluginClass'], 'FlutterProjectWeb');
    expect(web['fileName'], 'flutter_project_web.dart');
    expect(logger.errorText, isNot(contains(_kNoPlatformsMessage)));
  });

  test('plugin example app depends on plugin', () async {
    await _createProject(
      projectDir,
      <String>['--template=plugin', '-a', 'java'],
      <String>['example/pubspec.yaml'],
    );
    final String rawPubspec = await projectDir
        .childDirectory('example')
        .childFile('pubspec.yaml')
        .readAsString();
    final pubspec = Pubspec.parse(rawPubspec);
    final String pluginName = projectDir.basename;
    expect(pubspec.dependencies, contains(pluginName));
    expect(pubspec.dependencies[pluginName] is PathDependency, isTrue);
    final pathDependency = pubspec.dependencies[pluginName]! as PathDependency;
    expect(pathDependency.path, '../');
  });

  test('plugin example app includes an integration test', () async {
    await _createAndAnalyzeProject(
      projectDir,
      <String>['--template=plugin'],
      <String>['example/integration_test/plugin_integration_test.dart'],
    );
    return _runFlutterTest(projectDir.childDirectory('example'));
  });

  test('plugin project supports both SwiftPM and CocoaPods', () async {
    return _createProject(
      projectDir,
      <String>['--no-pub', '--template=plugin', '-a', 'kotlin', '--platforms', 'android,ios,macos'],
      <String>[
        'analysis_options.yaml',
        'android/src/main/kotlin/com/example/flutter_project/FlutterProjectPlugin.kt',
        'example/android/app/src/main/kotlin/com/example/flutter_project_example/MainActivity.kt',
        'example/ios/Runner/AppDelegate.swift',
        'example/ios/Runner/Runner-Bridging-Header.h',
        'example/lib/main.dart',
        'ios/flutter_project/Package.swift',
        'ios/flutter_project/Sources/flutter_project/FlutterProjectPlugin.swift',
        'ios/flutter_project/Sources/flutter_project/PrivacyInfo.xcprivacy',
        'macos/flutter_project/Package.swift',
        'macos/flutter_project/Sources/flutter_project/FlutterProjectPlugin.swift',
        'macos/flutter_project/Sources/flutter_project/PrivacyInfo.xcprivacy',
        'ios/flutter_project.podspec',
        'macos/flutter_project.podspec',
        'lib/flutter_project.dart',
      ],
      // Even with Swift Package Manager feature flag disabled, plugins use SwiftPM structure.
      featureFlags: TestFeatureFlags(isMacOSEnabled: true),
      unexpectedPaths: <String>[
        'android/src/main/java/com/example/flutter_project/FlutterProjectPlugin.java',
        'example/android/app/src/main/java/com/example/flutter_project_example/MainActivity.java',
        'example/ios/Runner/AppDelegate.h',
        'example/ios/Runner/AppDelegate.m',
        'example/ios/Runner/main.m',
        'ios/Classes/FlutterProjectPlugin.h',
        'ios/Classes/FlutterProjectPlugin.m',
        // No duplicate Classes/ since code is in SwiftPM structure
        'ios/Classes/FlutterProjectPlugin.swift',
        'macos/Classes/FlutterProjectPlugin.swift',
      ],
    );
  });

  test('plugin project supports both SwiftPM and CocoaPods when SwiftPM enabled', () async {
    return _createProject(
      projectDir,
      <String>['--no-pub', '--template=plugin', '--platforms', 'ios,macos'],
      <String>[
        'ios/flutter_project/Package.swift',
        'ios/flutter_project/Sources/flutter_project/FlutterProjectPlugin.swift',
        'ios/flutter_project/Sources/flutter_project/PrivacyInfo.xcprivacy',
        'macos/flutter_project/Package.swift',
        'macos/flutter_project/Sources/flutter_project/FlutterProjectPlugin.swift',
        'macos/flutter_project/Sources/flutter_project/PrivacyInfo.xcprivacy',
        'ios/flutter_project.podspec',
        'macos/flutter_project.podspec',
      ],
      featureFlags: TestFeatureFlags(isSwiftPackageManagerEnabled: true, isMacOSEnabled: true),
      unexpectedPaths: <String>[
        'ios/Classes/FlutterProjectPlugin.swift',
        'macos/Classes/FlutterProjectPlugin.swift',
        'ios/Classes/FlutterProjectPlugin.h',
        'ios/Classes/FlutterProjectPlugin.m',
        'ios/Assets/.gitkeep',
        'macos/Assets/.gitkeep',
      ],
    );
  });

  test('plugin project with custom org', () async {
    return _createProject(
      projectDir,
      <String>[
        '--no-pub',
        '--template=plugin',
        '--org',
        'com.bar.foo',
        '-a',
        'java',
        '--platform',
        'android',
      ],
      <String>[
        'android/src/main/java/com/bar/foo/flutter_project/FlutterProjectPlugin.java',
        'example/android/app/src/main/java/com/bar/foo/flutter_project_example/MainActivity.java',
      ],
      unexpectedPaths: <String>[
        'android/src/main/java/com/example/flutter_project/FlutterProjectPlugin.java',
        'example/android/app/src/main/java/com/example/flutter_project_example/MainActivity.java',
      ],
    );
  });

  test('plugin project with valid custom project name', () async {
    return _createProject(
      projectDir,
      <String>[
        '--no-pub',
        '--template=plugin',
        '--project-name',
        'xyz',
        '-a',
        'java',
        '--platforms',
        'android,ios',
      ],
      <String>[
        'android/src/main/java/com/example/xyz/XyzPlugin.java',
        'example/android/app/src/main/java/com/example/xyz_example/MainActivity.java',
      ],
      unexpectedPaths: <String>[
        'android/src/main/java/com/example/flutter_project/FlutterProjectPlugin.java',
        'example/android/app/src/main/java/com/example/flutter_project_example/MainActivity.java',
      ],
    );
  });

  test('plugin project with invalid custom project name', () async {
    expect(
      () => _createProject(projectDir, <String>[
        '--no-pub',
        '--template=plugin',
        '--project-name',
        'xyz-xyz',
        '--platforms',
        'android,ios',
      ], <String>[]),
      throwsToolExit(
        message:
            '"xyz-xyz" is not a valid Dart package name. Try "xyz_xyz" instead.\n'
            '\n'
            'The name should consist of lowercase words separated by underscores, '
            '"like_this". Use only basic Latin letters and Arabic digits: [a-z0-9_], '
            'and ensure the name is a valid Dart identifier (i.e. it does not start '
            'with a digit and is not a reserved word).\n'
            '\n'
            'See https://dart.dev/tools/pub/pubspec#name for more information.',
      ),
    );
  });

  test('recreating project uses pubspec name as project name fallback', () async {
    final Directory outputDirectory = tempDir.childDirectory('invalid-name');

    // Create the new project with a valid project name,
    // but with a directory name that would be an invalid project name.
    await _createProject(outputDirectory, <String>[
      '--no-pub',
      '--template=app',
      '--project-name',
      'valid_name',
      '--platforms',
      'android',
    ], <String>[]);

    // Now amend a new platform to the project, but omit the project name, so the fallback project name is used.
    await _createProject(
      outputDirectory,
      <String>['--no-pub', '--template=app', '--platforms', 'web'],
      <String>[],
      featureFlags: TestFeatureFlags(isWebEnabled: true),
    );

    // Verify that the pubspec name was used as project name for the web project.
    final File webOutputFile = outputDirectory.childDirectory('web').childFile('index.html');

    expect(webOutputFile.readAsStringSync(), contains('<title>valid_name</title>'));
  });

  test('module project with pub', () async {
    return _createProject(
      projectDir,
      <String>['--template=module'],
      <String>[
        '.android/build.gradle',
        '.android/Flutter/build.gradle',
        '.android/Flutter/flutter.iml',
        '.android/Flutter/src/main/AndroidManifest.xml',
        '.android/Flutter/src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java',
        '.android/gradle.properties',
        '.android/gradle/wrapper/gradle-wrapper.jar',
        '.android/gradle/wrapper/gradle-wrapper.properties',
        '.android/gradlew',
        '.android/gradlew.bat',
        '.android/include_flutter.groovy',
        '.android/local.properties',
        '.android/settings.gradle',
        '.gitignore',
        '.metadata',
        '.dart_tool/package_config.json',
        'analysis_options.yaml',
        'ios/Runner/AppDelegate.swift',
        'ios/Runner/GeneratedPluginRegistrant.h',
        'lib/main.dart',
        'pubspec.lock',
        'pubspec.yaml',
        'README.md',
        'test/widget_test.dart',
      ],
      unexpectedPaths: <String>[
        'android/',
        '.ios/',
        '.android/Flutter/src/main/java/io/flutter/facade/FlutterFragment.java',
        '.android/Flutter/src/main/java/io/flutter/facade/Flutter.java',
      ],
    );
  });

  test('new apps enable native build caches by default', () async {
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(isMacOSEnabled: true),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);
    await runner.run(<String>[
      'create',
      '--no-pub',
      '--platforms=android,ios,macos',
      projectDir.path,
    ]);

    final File properties = projectDir.childDirectory('android').childFile('gradle.properties');
    expect(properties.readAsLinesSync(), contains('org.gradle.caching=true'));

    for (final platform in <String>['ios', 'macos']) {
      final File project = projectDir
          .childDirectory(platform)
          .childDirectory('Runner.xcodeproj')
          .childFile('project.pbxproj');
      final Iterable<String> settings = project.readAsLinesSync().where(
        (String line) => line.trim() == 'COMPILATION_CACHE_ENABLE_CACHING = YES;',
      );
      expect(settings, hasLength(3), reason: 'Expected Debug, Profile and Release on $platform');
    }
  });

  test('androidx is used by default in an app project', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>['create', '--no-pub', projectDir.path]);

    void expectExists(String relPath) {
      expect(localFs.isFileSync('${projectDir.path}/$relPath'), true);
    }

    expectExists('android/gradle.properties');

    final String actualContents = await localFs
        .file('${projectDir.path}/android/gradle.properties')
        .readAsString();

    expect(actualContents.contains('useAndroidX'), true);
  });

  test('flutter create --platforms appends platforms to existing .metadata', () async {
    // The revisions written to .metadata must look like git hashes; a purely
    // numeric revision would be parsed back as a number by YAML and rejected
    // by the migrate config validation.
    final mutableFlutterVersion = _MutableFakeFlutterVersion(
      'abcdef1234567890abcdef1234567890abcdef12',
      frameworkChannel,
    );
    fakeFlutterVersion = mutableFlutterVersion;

    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    // Create the project with only the android platform enabled.
    await runner.run(<String>['create', '--no-pub', '--platforms=android', projectDir.path]);

    final File metadataFile = projectDir.childFile('.metadata');
    expect(metadataFile.existsSync(), isTrue);

    // .metadata is a YAML file, so read it back through FlutterProjectMetadata.
    // Besides the requested platforms it always tracks a 'root' entry that
    // records the revisions for the project itself.
    final initialMetadata = FlutterProjectMetadata(metadataFile, logger);
    const initialRevision = 'abcdef1234567890abcdef1234567890abcdef12';
    expect(
      initialMetadata.migrateConfig.platformConfigs.keys,
      unorderedEquals(<SupportedPlatform>[SupportedPlatform.root, SupportedPlatform.android]),
    );
    expect(
      initialMetadata.migrateConfig.platformConfigs[SupportedPlatform.android]!.createRevision,
      initialRevision,
    );
    expect(
      initialMetadata.migrateConfig.platformConfigs[SupportedPlatform.android]!.baseRevision,
      initialRevision,
    );

    // Append the ios platform to the existing project, simulating a later
    // run with a newer Flutter SDK revision. The platforms already recorded
    // in the existing .metadata (android) must be preserved instead of being
    // dropped.
    // See https://github.com/flutter/flutter/issues/191567.
    mutableFlutterVersion.frameworkRevision = 'fedcba9876543210fedcba9876543210fedcba98';
    await runner.run(<String>['create', '--no-pub', '--platforms=ios', projectDir.path]);

    final updatedMetadata = FlutterProjectMetadata(metadataFile, logger);
    expect(
      updatedMetadata.migrateConfig.platformConfigs.keys,
      unorderedEquals(<SupportedPlatform>[
        SupportedPlatform.root,
        SupportedPlatform.android,
        SupportedPlatform.ios,
      ]),
    );
    // Appending a new platform must not overwrite the revisions recorded for
    // platforms that are not part of this run: the android entry keeps the
    // revisions of the run that created it.
    expect(
      updatedMetadata.migrateConfig.platformConfigs[SupportedPlatform.android]!.createRevision,
      initialRevision,
    );
    expect(
      updatedMetadata.migrateConfig.platformConfigs[SupportedPlatform.android]!.baseRevision,
      initialRevision,
    );
    // The root platform is part of every create run, so its entry reflects
    // the most recent run, as does the newly added ios entry.
    const latestRevision = 'fedcba9876543210fedcba9876543210fedcba98';
    expect(
      updatedMetadata.migrateConfig.platformConfigs[SupportedPlatform.root]!.createRevision,
      latestRevision,
    );
    expect(
      updatedMetadata.migrateConfig.platformConfigs[SupportedPlatform.root]!.baseRevision,
      latestRevision,
    );
    expect(
      updatedMetadata.migrateConfig.platformConfigs[SupportedPlatform.ios]!.createRevision,
      latestRevision,
    );
    expect(
      updatedMetadata.migrateConfig.platformConfigs[SupportedPlatform.ios]!.baseRevision,
      latestRevision,
    );
  });

  test('androidx is used by default in a module project', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>['create', '--template=module', '--no-pub', projectDir.path]);

    final FlutterProject project = _createToolContext().projectFactory.fromDirectory(projectDir);
    expect(project.usesAndroidX, true);
  });

  test('creating a new project should create v2 embedding and never show an Android v1 deprecation warning', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>['create', '--no-pub', '--platform', 'android', projectDir.path]);

    final String androidManifest = await localFs
        .file('${projectDir.path}/android/app/src/main/AndroidManifest.xml')
        .readAsString();
    expect(androidManifest.contains('android:name="flutterEmbedding"'), true);
    expect(androidManifest.contains('android:value="2"'), true);

    final String mainActivity = await localFs
        .file(
          '${projectDir.path}/android/app/src/main/kotlin/com/example/flutter_project/MainActivity.kt',
        )
        .readAsString();
    // Import for the new embedding class.
    expect(mainActivity.contains('import io.flutter.embedding.android.FlutterActivity'), true);

    expect(
      logger.statusText,
      isNot(
        contains(
          'https://github.com/flutter/flutter/blob/main/docs/platforms/android/Upgrading-pre-1.12-Android-projects.md',
        ),
      ),
    );
  });

  test('app supports android and ios by default', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>['create', '--no-pub', projectDir.path]);

    expect(projectDir.childDirectory('android'), exists);
    expect(projectDir.childDirectory('ios'), exists);
  });

  const descAndroid = 'app does not include android if disabled in config';
  test(descAndroid, () async {
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(isAndroidEnabled: false),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>['create', '--no-pub', projectDir.path]);

    expect(projectDir.childDirectory('android'), isNot(exists));
  });

  const descIos = 'app does not include ios if disabled in config';
  test(descIos, () async {
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(isIOSEnabled: false),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>['create', '--no-pub', projectDir.path]);

    expect(projectDir.childDirectory('ios'), isNot(exists));
  });

  const descDesktopWeb = 'app does not include desktop or web by default';
  test(descDesktopWeb, () async {
    final CreateCommand command = createCreateCommand(featureFlags: TestFeatureFlags());
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>['create', '--no-pub', projectDir.path]);

    expect(projectDir.childDirectory('linux'), isNot(exists));
    expect(projectDir.childDirectory('macos'), isNot(exists));
    expect(projectDir.childDirectory('windows'), isNot(exists));
    expect(projectDir.childDirectory('web'), isNot(exists));
  });

  const descPluginDesktopWeb = 'plugin does not include desktop or web by default';
  test(descPluginDesktopWeb, () async {
    final CreateCommand command = createCreateCommand(featureFlags: TestFeatureFlags());
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>['create', '--no-pub', '--template=plugin', projectDir.path]);

    expect(projectDir.childDirectory('linux'), isNot(exists));
    expect(projectDir.childDirectory('macos'), isNot(exists));
    expect(projectDir.childDirectory('windows'), isNot(exists));
    expect(projectDir.childDirectory('web'), isNot(exists));
    expect(projectDir.childDirectory('example').childDirectory('linux'), isNot(exists));
    expect(projectDir.childDirectory('example').childDirectory('macos'), isNot(exists));
    expect(projectDir.childDirectory('example').childDirectory('windows'), isNot(exists));
    expect(projectDir.childDirectory('example').childDirectory('web'), isNot(exists));
  });

  const descAppLinux = 'app supports Linux if requested';
  test(descAppLinux, () async {
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(isLinuxEnabled: true),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>['create', '--no-pub', '--platform=linux', projectDir.path]);

    expect(projectDir.childDirectory('linux').childFile('CMakeLists.txt'), exists);
    expect(projectDir.childDirectory('android'), isNot(exists));
    expect(projectDir.childDirectory('ios'), isNot(exists));
    expect(projectDir.childDirectory('windows'), isNot(exists));
    expect(projectDir.childDirectory('macos'), isNot(exists));
    expect(projectDir.childDirectory('web'), isNot(exists));
    expect(logger.errorText, isNot(contains(_kNoPlatformsMessage)));
  });

  const descPluginLinux = 'plugin supports Linux if requested';
  test(descPluginLinux, () async {
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(isLinuxEnabled: true),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--platform=linux',
      projectDir.path,
    ]);

    expect(projectDir.childDirectory('linux').childFile('CMakeLists.txt'), exists);
    expect(projectDir.childDirectory('example').childDirectory('linux'), exists);
    expect(projectDir.childDirectory('example').childDirectory('android'), isNot(exists));
    expect(projectDir.childDirectory('example').childDirectory('ios'), isNot(exists));
    expect(projectDir.childDirectory('example').childDirectory('windows'), isNot(exists));
    expect(projectDir.childDirectory('example').childDirectory('macos'), isNot(exists));
    expect(projectDir.childDirectory('example').childDirectory('web'), isNot(exists));
    validatePubspecForPlugin(
      projectDir: projectDir.absolute.path,
      expectedPlatforms: const <String>['linux'],
      pluginClass: 'FlutterProjectPlugin',
      unexpectedPlatforms: <String>['some_platform'],
    );
    expect(logger.errorText, isNot(contains(_kNoPlatformsMessage)));
  });

  const descAppMacos = 'app supports macOS if requested';
  test(descAppMacos, () async {
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(isMacOSEnabled: true),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>['create', '--no-pub', '--platform=macos', projectDir.path]);

    expect(projectDir.childDirectory('macos').childDirectory('Runner.xcworkspace'), exists);
    expect(projectDir.childDirectory('android'), isNot(exists));
    expect(projectDir.childDirectory('ios'), isNot(exists));
    expect(projectDir.childDirectory('linux'), isNot(exists));
    expect(projectDir.childDirectory('windows'), isNot(exists));
    expect(projectDir.childDirectory('web'), isNot(exists));
    expect(logger.errorText, isNot(contains(_kNoPlatformsMessage)));
  });

  const descPluginMacos = 'plugin supports macOS if requested';
  test(descPluginMacos, () async {
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(isMacOSEnabled: true),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--platform=macos',
      projectDir.path,
    ]);

    expect(projectDir.childDirectory('macos').childFile('flutter_project.podspec'), exists);
    expect(projectDir.childDirectory('example').childDirectory('macos'), exists);
    expect(projectDir.childDirectory('example').childDirectory('linux'), isNot(exists));
    expect(projectDir.childDirectory('example').childDirectory('android'), isNot(exists));
    expect(projectDir.childDirectory('example').childDirectory('ios'), isNot(exists));
    expect(projectDir.childDirectory('example').childDirectory('windows'), isNot(exists));
    expect(projectDir.childDirectory('example').childDirectory('web'), isNot(exists));
    validatePubspecForPlugin(
      projectDir: projectDir.absolute.path,
      expectedPlatforms: const <String>['macos'],
      pluginClass: 'FlutterProjectPlugin',
      unexpectedPlatforms: <String>['some_platform'],
    );
    expect(logger.errorText, isNot(contains(_kNoPlatformsMessage)));
  });

  test('app supports Windows if requested', () async {
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(isWindowsEnabled: true),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>['create', '--no-pub', '--platform=windows', projectDir.path]);

    expect(projectDir.childDirectory('windows').childFile('CMakeLists.txt'), exists);
    expect(projectDir.childDirectory('android'), isNot(exists));
    expect(projectDir.childDirectory('ios'), isNot(exists));
    expect(projectDir.childDirectory('linux'), isNot(exists));
    expect(projectDir.childDirectory('macos'), isNot(exists));
    expect(projectDir.childDirectory('web'), isNot(exists));
    expect(logger.errorText, isNot(contains(_kNoPlatformsMessage)));
  });

  test('Windows has correct VERSIONINFO', () async {
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(isWindowsEnabled: true),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>['create', '--no-pub', '--org', 'com.foo.bar', projectDir.path]);

    final File resourceFile = projectDir
        .childDirectory('windows')
        .childDirectory('runner')
        .childFile('Runner.rc');
    expect(resourceFile, exists);
    final String contents = resourceFile.readAsStringSync();
    expect(contents, contains('"CompanyName", "com.foo.bar"'));
    expect(contents, contains('"FileDescription", "flutter_project"'));
    expect(contents, contains('"ProductName", "flutter_project"'));
  });

  test('plugin supports Windows if requested', () async {
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(isWindowsEnabled: true),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--platform=windows',
      projectDir.path,
    ]);

    expect(projectDir.childDirectory('windows').childFile('CMakeLists.txt'), exists);
    expect(projectDir.childDirectory('example').childDirectory('windows'), exists);
    expect(projectDir.childDirectory('example').childDirectory('android'), isNot(exists));
    expect(projectDir.childDirectory('example').childDirectory('ios'), isNot(exists));
    expect(projectDir.childDirectory('example').childDirectory('linux'), isNot(exists));
    expect(projectDir.childDirectory('example').childDirectory('macos'), isNot(exists));
    expect(projectDir.childDirectory('example').childDirectory('web'), isNot(exists));
    validatePubspecForPlugin(
      projectDir: projectDir.absolute.path,
      expectedPlatforms: const <String>['windows'],
      pluginClass: 'FlutterProjectPluginCApi',
      unexpectedPlatforms: <String>['some_platform'],
    );
    expect(logger.errorText, isNot(contains(_kNoPlatformsMessage)));
  });

  test('app supports web if requested', () async {
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(isWebEnabled: true),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>['create', '--no-pub', '--platform=web', projectDir.path]);

    expect(projectDir.childDirectory('web').childFile('index.html'), exists);
    expect(projectDir.childDirectory('android'), isNot(exists));
    expect(projectDir.childDirectory('ios'), isNot(exists));
    expect(projectDir.childDirectory('linux'), isNot(exists));
    expect(projectDir.childDirectory('macos'), isNot(exists));
    expect(projectDir.childDirectory('windows'), isNot(exists));
    expect(logger.errorText, isNot(contains(_kNoPlatformsMessage)));
  });

  test('app creates maskable icons for web', () async {
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(isWebEnabled: true),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>['create', '--no-pub', '--platform=web', projectDir.path]);

    final Directory iconsDir = projectDir.childDirectory('web').childDirectory('icons');

    expect(iconsDir.childFile('Icon-maskable-192.png'), exists);
    expect(iconsDir.childFile('Icon-maskable-512.png'), exists);
  });

  test('plugin uses new platform schema', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>['create', '--no-pub', '--template=plugin', projectDir.path]);

    final String pubspecContents = await localFs
        .directory(projectDir.path)
        .childFile('pubspec.yaml')
        .readAsString();

    expect(pubspecContents.contains('platforms:'), true);
  });

  test('has correct content and formatting with module template', () async {
    final Platform platform = _kNoColorTerminalPlatform();
    final Artifacts artifacts = _createLocalArtifacts(platform: platform);
    final CreateCommand command = createCreateCommand(
      toolContext: _createToolContext(platform: platform),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--template=module',
      '--no-pub',
      '--org',
      'com.foo.bar',
      projectDir.path,
    ]);

    void expectExists(String relPath, [bool expectation = true]) {
      expect(localFs.isFileSync('${projectDir.path}/$relPath'), expectation);
    }

    expectExists('lib/main.dart');
    expectExists('test/widget_test.dart');

    final String actualContents = await localFs
        .file('${projectDir.path}/test/widget_test.dart')
        .readAsString();

    expect(actualContents.contains('flutter_test.dart'), true);

    for (final FileSystemEntity file in projectDir.listSync(recursive: true)) {
      if (file is File && file.path.endsWith('.dart')) {
        final String original = file.readAsStringSync();

        final Process process = await Process.start(
          artifacts.getArtifactPath(Artifact.engineDartBinary),
          <String>['format', '--output=show', file.path],
          workingDirectory: projectDir.path,
        );
        final String formatted = await process.stdout.transform(utf8.decoder).join();

        expect(formatted, contains(original), reason: file.path);
      }
    }

    await _runFlutterTest(
      projectDir,
      target: localFs.path.join(projectDir.path, 'test', 'widget_test.dart'),
    );

    // Generated Xcode settings
    final String xcodeConfigPath = localFs.path.join('ios', 'Flutter', 'Generated.xcconfig');
    expectExists(xcodeConfigPath);
    final File xcodeConfigFile = localFs.file(localFs.path.join(projectDir.path, xcodeConfigPath));
    final String xcodeConfig = xcodeConfigFile.readAsStringSync();
    expect(xcodeConfig, contains('FLUTTER_ROOT='));
    expect(xcodeConfig, contains('FLUTTER_APPLICATION_PATH='));
    expect(xcodeConfig, contains('FLUTTER_TARGET='));
    expect(xcodeConfig, contains('COCOAPODS_PARALLEL_CODE_SIGN=true'));
    expect(xcodeConfig, contains('EXCLUDED_ARCHS[sdk=iphoneos*]=armv7'));
    // Avoid legacy build locations to support Swift Package Manager.
    expect(xcodeConfig, isNot(contains('SYMROOT')));

    // Generated export environment variables script
    final String buildPhaseScriptPath = localFs.path.join(
      'ios',
      'Flutter',
      'flutter_export_environment.sh',
    );
    expectExists(buildPhaseScriptPath);
    final File buildPhaseScriptFile = localFs.file(
      localFs.path.join(projectDir.path, buildPhaseScriptPath),
    );
    final String buildPhaseScript = buildPhaseScriptFile.readAsStringSync();
    expect(buildPhaseScript, contains('FLUTTER_ROOT='));
    expect(buildPhaseScript, contains('FLUTTER_APPLICATION_PATH='));
    expect(buildPhaseScript, contains('FLUTTER_TARGET='));
    expect(buildPhaseScript, contains('COCOAPODS_PARALLEL_CODE_SIGN=true'));
    // Do not override host app build settings.
    expect(buildPhaseScript, isNot(contains('SYMROOT')));

    // App identification
    final String xcodeProjectPath = localFs.path.join('ios', 'Runner.xcodeproj', 'project.pbxproj');
    expectExists(xcodeProjectPath);
    final File xcodeProjectFile = localFs.file(
      localFs.path.join(projectDir.path, xcodeProjectPath),
    );
    final String xcodeProject = xcodeProjectFile.readAsStringSync();
    expect(xcodeProject, contains('PRODUCT_BUNDLE_IDENTIFIER = com.foo.bar.flutterProject'));
    expect(xcodeProject, contains('LastUpgradeCheck = 1510;'));
    // Xcode workspace shared data
    final Directory workspaceSharedData = localFs.directory(
      localFs.path.join('ios', 'Runner.xcworkspace', 'xcshareddata'),
    );
    expectExists(workspaceSharedData.childFile('WorkspaceSettings.xcsettings').path);
    expectExists(workspaceSharedData.childFile('IDEWorkspaceChecks.plist').path);
    // Xcode project shared data
    final Directory projectSharedData = localFs.directory(
      localFs.path.join('ios', 'Runner.xcodeproj', 'project.xcworkspace', 'xcshareddata'),
    );
    expectExists(projectSharedData.childFile('WorkspaceSettings.xcsettings').path);
    expectExists(projectSharedData.childFile('IDEWorkspaceChecks.plist').path);

    final String versionPath = localFs.path.join('.metadata');
    expectExists(versionPath);
    final String version = localFs
        .file(localFs.path.join(projectDir.path, versionPath))
        .readAsStringSync();
    expect(version, contains('version:'));
    expect(version, contains('revision: "12345678"'));
    expect(version, contains('channel: "omega"'));

    // IntelliJ metadata
    final String intelliJSdkMetadataPath = localFs.path.join('.idea', 'libraries', 'Dart_SDK.xml');
    expectExists(intelliJSdkMetadataPath);
    final String sdkMetaContents = localFs
        .file(localFs.path.join(projectDir.path, intelliJSdkMetadataPath))
        .readAsStringSync();
    expect(sdkMetaContents, contains('<root url="file:/'));
    expect(sdkMetaContents, contains('/bin/cache/dart-sdk/lib/core"'));
  });

  test('has correct default content and formatting with app template', () async {
    final Platform platform = _kNoColorTerminalPlatform();
    final Artifacts artifacts = _createLocalArtifacts(platform: platform);
    final CreateCommand command = createCreateCommand(
      toolContext: _createToolContext(platform: platform),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--template=app',
      '--no-pub',
      '--org',
      'com.foo.bar',
      projectDir.path,
    ]);

    void expectExists(String relPath) {
      expect(localFs.file('${projectDir.path}/$relPath'), exists);
    }

    expectExists('lib/main.dart');
    expectExists('test/widget_test.dart');

    for (final FileSystemEntity file in projectDir.listSync(recursive: true)) {
      if (file is File && file.path.endsWith('.dart')) {
        final String original = file.readAsStringSync();

        final Process process = await Process.start(
          artifacts.getArtifactPath(Artifact.engineDartBinary),
          <String>['format', '--output=show', file.path],
          workingDirectory: projectDir.path,
        );
        final String formatted = await process.stdout.transform(utf8.decoder).join();

        expect(formatted, contains(original), reason: file.path);
      }
    }

    // Regression test for https://github.com/flutter/flutter/issues/195412.
    projectDir.childDirectory('test').childFile('theme_mode_test.dart').writeAsStringSync('''
import 'package:flutter_project/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('uses light and dark themes based on system brightness', (
    WidgetTester tester,
  ) async {
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);

    tester.platformDispatcher.platformBrightnessTestValue = .light;
    await tester.pumpWidget(const MyApp());

    expect(Theme.of(tester.element(find.byType(Scaffold))).brightness, Brightness.light);

    tester.platformDispatcher.platformBrightnessTestValue = .dark;
    await tester.pumpAndSettle();

    expect(Theme.of(tester.element(find.byType(Scaffold))).brightness, Brightness.dark);
    await expectLater(tester, meetsGuideline(textContrastGuideline));
  });
}
''');

    await _runFlutterTest(projectDir);

    // Generated Xcode settings
    final String xcodeConfigPath = localFs.path.join('ios', 'Flutter', 'Generated.xcconfig');
    expectExists(xcodeConfigPath);
    final File xcodeConfigFile = localFs.file(localFs.path.join(projectDir.path, xcodeConfigPath));
    final String xcodeConfig = xcodeConfigFile.readAsStringSync();
    expect(xcodeConfig, contains('FLUTTER_ROOT='));
    expect(xcodeConfig, contains('FLUTTER_APPLICATION_PATH='));
    expect(xcodeConfig, contains('COCOAPODS_PARALLEL_CODE_SIGN=true'));
    expect(xcodeConfig, contains('EXCLUDED_ARCHS[sdk=iphoneos*]=armv7'));
    // Xcode project
    final String xcodeProjectPath = localFs.path.join('ios', 'Runner.xcodeproj', 'project.pbxproj');
    expectExists(xcodeProjectPath);
    final File xcodeProjectFile = localFs.file(
      localFs.path.join(projectDir.path, xcodeProjectPath),
    );
    final String xcodeProject = xcodeProjectFile.readAsStringSync();
    expect(xcodeProject, contains('PRODUCT_BUNDLE_IDENTIFIER = com.foo.bar.flutterProject'));
    expect(xcodeProject, contains('LastUpgradeCheck = 1510;'));
    // Xcode workspace shared data
    final Directory workspaceSharedData = localFs.directory(
      localFs.path.join('ios', 'Runner.xcworkspace', 'xcshareddata'),
    );
    expectExists(workspaceSharedData.childFile('WorkspaceSettings.xcsettings').path);
    expectExists(workspaceSharedData.childFile('IDEWorkspaceChecks.plist').path);
    // Xcode project shared data
    final Directory projectSharedData = localFs.directory(
      localFs.path.join('ios', 'Runner.xcodeproj', 'project.xcworkspace', 'xcshareddata'),
    );
    expectExists(projectSharedData.childFile('WorkspaceSettings.xcsettings').path);
    expectExists(projectSharedData.childFile('IDEWorkspaceChecks.plist').path);

    final String versionPath = localFs.path.join('.metadata');
    expectExists(versionPath);
    final String version = localFs
        .file(localFs.path.join(projectDir.path, versionPath))
        .readAsStringSync();
    expect(version, contains('version:'));
    expect(version, contains('revision: "12345678"'));
    expect(version, contains('channel: "omega"'));

    // IntelliJ metadata
    final String intelliJSdkMetadataPath = localFs.path.join('.idea', 'libraries', 'Dart_SDK.xml');
    expectExists(intelliJSdkMetadataPath);
    final String sdkMetaContents = localFs
        .file(localFs.path.join(projectDir.path, intelliJSdkMetadataPath))
        .readAsStringSync();
    expect(sdkMetaContents, contains('<root url="file:/'));
    expect(sdkMetaContents, contains('/bin/cache/dart-sdk/lib/core"'));
  });

  test('has correct content and formatting with plugin template', () async {
    final Platform platform = _kNoColorTerminalPlatform();
    final Artifacts artifacts = _createLocalArtifacts(platform: platform);
    final CreateCommand command = createCreateCommand(
      toolContext: _createToolContext(platform: platform),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--template=plugin',
      '--no-pub',
      '--org',
      'com.foo.bar',
      projectDir.path,
    ]);

    // The generated plugin and its example app should already be formatted, so
    // `flutter create -t plugin` output passes `dart format` out of the box.
    // Regression test for https://github.com/flutter/flutter/issues/175960.
    for (final FileSystemEntity file in projectDir.listSync(recursive: true)) {
      if (file is File &&
          file.path.endsWith('.dart') &&
          // Skip Pigeon-generated files, as they are intentionally not autoformatted
          // to minimize diffs when developers re-run Pigeon generation.
          !file.path.endsWith('.g.dart')) {
        final String original = file.readAsStringSync();

        final Process process = await Process.start(
          artifacts.getArtifactPath(Artifact.engineDartBinary),
          <String>['format', '--output=show', file.path],
          workingDirectory: projectDir.path,
        );
        final String formatted = await process.stdout.transform(utf8.decoder).join();

        expect(formatted, contains(original), reason: file.path);
      }
    }
  });

  test('has iOS development team with app template', () async {
    final completer = Completer<void>();
    final controller = StreamController<List<int>>();
    const certificates = '''
1) 86f7e437faa5a7fce15d1ddcb9eaeaea377667b8 "iPhone Developer: Profile 1 (1111AAAA11)"
    1 valid identities found''';
    fakeProcessManager.addCommands(<FakeCommand>[
      const FakeCommand(command: <String>['which', 'security']),
      const FakeCommand(command: <String>['which', 'openssl']),
      const FakeCommand(
        command: <String>['security', 'find-identity', '-p', 'codesigning', '-v'],
        stdout: certificates,
      ),
      const FakeCommand(
        command: <String>['security', 'find-certificate', '-c', '1111AAAA11', '-p'],
        stdout: 'This is a fake certificate',
      ),
      FakeCommand(
        command: const <String>['openssl', 'x509', '-subject'],
        stdin: IOSink(controller.sink),
        stdout:
            'subject= /CN=iPhone Developer: Profile 1 (1111AAAA11)/OU=3333CCCC33/O=My Team/C=US',
      ),
    ]);

    controller.stream.listen((List<int> chunk) {
      completer.complete();
    });

    final CreateCommand command = createCreateCommand(
      toolContext: _createToolContext(
        platform: _kNoColorTerminalMacOSPlatform(),
        processManager: fakeProcessManager,
      ),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--template=app',
      '--no-pub',
      '--org',
      'com.foo.bar',
      projectDir.path,
    ]);

    final String xcodeProjectPath = localFs.path.join('ios', 'Runner.xcodeproj', 'project.pbxproj');
    final File xcodeProjectFile = localFs.file(
      localFs.path.join(projectDir.path, xcodeProjectPath),
    );
    expect(xcodeProjectFile, exists);
    final String xcodeProject = xcodeProjectFile.readAsStringSync();
    expect(xcodeProject, contains('DEVELOPMENT_TEAM = 3333CCCC33;'));
  });

  test('flutter create --platforms overwrites the .metadata entry when the same platform is created twice', () async {
    // The revisions written to .metadata must look like git hashes; a
    // purely numeric revision would be parsed back as a number by YAML and
    // rejected by the migrate config validation.
    final mutableFlutterVersion = _MutableFakeFlutterVersion(
      'abcdef1234567890abcdef1234567890abcdef12',
      frameworkChannel,
    );
    fakeFlutterVersion = mutableFlutterVersion;
    final Directory tempDir = localFs.systemTempDirectory.createTempSync(
      'flutter_create_overwrite_platform_',
    );
    final Directory projectDir = tempDir.childDirectory('myapp');

    try {
      final Platform platform = _kNoColorTerminalPlatform();
      // Create a project that supports the android platform.
      final CreateCommand command = createCreateCommand(
        toolContext: _createToolContext(platform: platform),
      );
      final CommandRunner<void> runner = _createCommandRunner(command);
      await runner.run(<String>['create', '--no-pub', '--platforms=android', projectDir.path]);

      // Re-create the same android platform, simulating a later run with a
      // newer Flutter SDK revision.
      mutableFlutterVersion.frameworkRevision = 'fedcba9876543210fedcba9876543210fedcba98';
      final CreateCommand repeatCommand = createCreateCommand(
        toolContext: _createToolContext(platform: platform),
      );
      final CommandRunner<void> repeatRunner = _createCommandRunner(repeatCommand);
      await repeatRunner.run(<String>[
        'create',
        '--no-pub',
        '--platforms=android',
        projectDir.path,
      ]);

      // Parse the migration section of the .metadata file with loadYaml,
      // the same parser the tool uses when reading the file back.
      final File metadataFile = projectDir.childFile('.metadata');
      expect(metadataFile, exists);

      final yamlMap = loadYaml(metadataFile.readAsStringSync()) as YamlMap;
      final migration = yamlMap['migration'] as YamlMap;
      final platforms = migration['platforms'] as YamlList;
      final List<YamlMap> platformEntries = platforms.whereType<YamlMap>().toList();

      // Each entry in the platforms list is a map that tracks the platform
      // name along with the revisions it was created at; extract the names.
      final actualPlatforms = <String>[
        for (final YamlMap platform in platformEntries) platform['platform'] as String,
      ];

      // Creating the same platform twice must not add a duplicate entry:
      // the root platform and the android platform each appear exactly once.
      expect(actualPlatforms, unorderedEquals(<String>['root', 'android']));

      // The existing android entry is overwritten with the revisions of the
      // most recent create run instead of keeping the old ones.
      const latestRevision = 'fedcba9876543210fedcba9876543210fedcba98';
      final YamlMap androidEntry = platformEntries.singleWhere(
        (YamlMap platform) => platform['platform'] == 'android',
      );
      expect(androidEntry['create_revision'], latestRevision);
      expect(androidEntry['base_revision'], latestRevision);

      // The root platform is always part of every create run, so its entry
      // is overwritten the same way.
      final YamlMap rootEntry = platformEntries.singleWhere(
        (YamlMap platform) => platform['platform'] == 'root',
      );
      expect(rootEntry['create_revision'], latestRevision);
      expect(rootEntry['base_revision'], latestRevision);
    } finally {
      tryToDelete(tempDir);
    }
  });

  test('Correct info.plist key-value pairs for project.', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--template=app',
      '--no-pub',
      '--org',
      'com.foo.bar',
      '--project-name=my_project',
      projectDir.path,
    ]);

    final String plistPath = localFs.path.join('ios', 'Runner', 'Info.plist');
    final File plistFile = localFs.file(localFs.path.join(projectDir.path, plistPath));
    expect(plistFile, exists);
    final bool disabled = _getBooleanValueFromPlist(
      plistFile: plistFile,
      key: 'CADisableMinimumFrameDurationOnPhone',
    );
    expect(disabled, isTrue);
    final bool indirectInput = _getBooleanValueFromPlist(
      plistFile: plistFile,
      key: 'UIApplicationSupportsIndirectInputEvents',
    );
    expect(indirectInput, isTrue);
    final String displayName = _getStringValueFromPlist(
      plistFile: plistFile,
      key: 'CFBundleDisplayName',
    );
    expect(displayName, 'My Project');
  });

  test('Correct info.plist key-value pairs for iOS module.', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--template=module',
      '--org',
      'com.foo.bar',
      '--project-name=my_project',
      projectDir.path,
    ]);

    final String plistPath = localFs.path.join('ios', 'Runner', 'Info.plist');
    final File plistFile = localFs.file(localFs.path.join(projectDir.path, plistPath));
    expect(plistFile, exists);
    final bool disabled = _getBooleanValueFromPlist(
      plistFile: plistFile,
      key: 'CADisableMinimumFrameDurationOnPhone',
    );
    expect(disabled, isTrue);
    final bool indirectInput = _getBooleanValueFromPlist(
      plistFile: plistFile,
      key: 'UIApplicationSupportsIndirectInputEvents',
    );
    expect(indirectInput, isTrue);
    final String displayName = _getStringValueFromPlist(
      plistFile: plistFile,
      key: 'CFBundleDisplayName',
    );
    expect(displayName, 'My Project');
  });

  test('Correct info.plist key-value pairs for iOS plugin.', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--template=plugin',
      '--no-pub',
      '--org',
      'com.foo.bar',
      '--platforms=ios',
      '--project-name=my_project',
      projectDir.path,
    ]);

    final String plistPath = localFs.path.join('example', 'ios', 'Runner', 'Info.plist');
    final File plistFile = localFs.file(localFs.path.join(projectDir.path, plistPath));
    expect(plistFile, exists);
    final bool disabled = _getBooleanValueFromPlist(
      plistFile: plistFile,
      key: 'CADisableMinimumFrameDurationOnPhone',
    );
    expect(disabled, isTrue);
    final bool indirectInput = _getBooleanValueFromPlist(
      plistFile: plistFile,
      key: 'UIApplicationSupportsIndirectInputEvents',
    );
    expect(indirectInput, isTrue);
    final String displayName = _getStringValueFromPlist(
      plistFile: plistFile,
      key: 'CFBundleDisplayName',
    );
    expect(displayName, 'My Project');
  });

  test('should show --ios-language deprecation warning for all templates', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>['create', '--no-pub', '--ios-language=swift', projectDir.path]);
    expect(
      logger.warningText,
      contains(
        'The "--ios-language" option is deprecated and no longer has any effect. '
        'Swift is always used for iOS-specific code. '
        'This flag will be removed in a future version of Flutter.',
      ),
    );
  });

  test('has correct content and formatting with macOS app template', () async {
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(isMacOSEnabled: true),
      toolContext: _createToolContext(platform: _kNoColorTerminalPlatform()),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--template=app',
      '--platforms=macos',
      '--no-pub',
      '--org',
      'com.foo.bar',
      projectDir.path,
    ]);

    void expectExists(String relPath) {
      expect(localFs.isFileSync('${projectDir.path}/$relPath'), true);
    }

    // Generated Xcode settings
    final String macosXcodeConfigPath = localFs.path.join(
      'macos',
      'Runner',
      'Configs',
      'AppInfo.xcconfig',
    );
    expectExists(macosXcodeConfigPath);
    final File macosXcodeConfigFile = localFs.file(
      localFs.path.join(projectDir.path, macosXcodeConfigPath),
    );
    final String macosXcodeConfig = macosXcodeConfigFile.readAsStringSync();
    expect(macosXcodeConfig, contains('PRODUCT_NAME = flutter_project'));
    expect(macosXcodeConfig, contains('PRODUCT_BUNDLE_IDENTIFIER = com.foo.bar.flutterProject'));
    expect(macosXcodeConfig, contains('PRODUCT_COPYRIGHT ='));

    // Xcode project
    final String xcodeProjectPath = localFs.path.join(
      'macos',
      'Runner.xcodeproj',
      'project.pbxproj',
    );
    expectExists(xcodeProjectPath);
    final File xcodeProjectFile = localFs.file(
      localFs.path.join(projectDir.path, xcodeProjectPath),
    );
    final String xcodeProject = xcodeProjectFile.readAsStringSync();
    expect(xcodeProject, contains('path = "flutter_project.app";'));
    expect(xcodeProject, contains('LastUpgradeCheck = 1510;'));

    // Xcode workspace shared data
    final Directory workspaceSharedData = localFs.directory(
      localFs.path.join('macos', 'Runner.xcworkspace', 'xcshareddata'),
    );
    expectExists(workspaceSharedData.childFile('IDEWorkspaceChecks.plist').path);
    // Xcode project shared data
    final Directory projectSharedData = localFs.directory(
      localFs.path.join('macos', 'Runner.xcodeproj', 'project.xcworkspace', 'xcshareddata'),
    );
    expectExists(projectSharedData.childFile('IDEWorkspaceChecks.plist').path);
  });

  test(
    'has correct application id for android, bundle id for ios and application id for Linux',
    () async {
      final ToolContext toolContext = _createToolContext(platform: _kNoColorTerminalPlatform());
      final FlutterProjectFactory projectFactory = toolContext.projectFactory;
      final CreateCommand command = createCreateCommand(
        featureFlags: TestFeatureFlags(isLinuxEnabled: true),
        toolContext: toolContext,
      );
      final CommandRunner<void> runner = _createCommandRunner(command);

      String tmpProjectDir = localFs.path.join(tempDir.path, 'hello_flutter');
      await runner.run(<String>[
        'create',
        '--template=app',
        '--no-pub',
        '--org',
        'com.example',
        tmpProjectDir,
      ]);
      FlutterProject project = projectFactory.fromDirectory(localFs.directory(tmpProjectDir));
      expect(
        await project.ios.productBundleIdentifier(BuildInfo.debug),
        'com.example.helloFlutter',
      );
      expect(
        await project.ios.productBundleIdentifier(BuildInfo.profile),
        'com.example.helloFlutter',
      );
      expect(
        await project.ios.productBundleIdentifier(BuildInfo.release),
        'com.example.helloFlutter',
      );
      expect(await project.ios.productBundleIdentifier(null), 'com.example.helloFlutter');
      expect(project.android.applicationId, 'com.example.hello_flutter');
      expect(project.linux.applicationId, 'com.example.hello_flutter');

      tmpProjectDir = localFs.path.join(tempDir.path, 'test_abc');
      await runner.run(<String>[
        'create',
        '--template=app',
        '--no-pub',
        '--org',
        'abc^*.1#@',
        tmpProjectDir,
      ]);
      project = projectFactory.fromDirectory(localFs.directory(tmpProjectDir));
      expect(await project.ios.productBundleIdentifier(BuildInfo.debug), 'abc.1.testAbc');
      expect(project.android.applicationId, 'abc.u1.test_abc');

      tmpProjectDir = localFs.path.join(tempDir.path, 'flutter_project');
      await runner.run(<String>[
        'create',
        '--template=app',
        '--no-pub',
        '--org',
        '#+^%',
        tmpProjectDir,
      ]);
      project = projectFactory.fromDirectory(localFs.directory(tmpProjectDir));
      expect(await project.ios.productBundleIdentifier(BuildInfo.debug), 'flutterProject.untitled');
      expect(project.android.applicationId, 'flutter_project.untitled');
      expect(project.linux.applicationId, 'flutter_project.untitled');
    },
  );

  test('can re-gen default template over existing project', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>['create', '--no-pub', projectDir.path]);

    await runner.run(<String>['create', '--no-pub', projectDir.path]);

    final String metadata = localFs
        .file(localFs.path.join(projectDir.path, '.metadata'))
        .readAsStringSync();
    expect(LineSplitter.split(metadata), contains('project_type: app'));
  });

  test(
    'can re-gen default template over existing app project with no metadata and detect the type',
    () async {
      final CreateCommand command = createCreateCommand();
      final CommandRunner<void> runner = _createCommandRunner(command);

      await runner.run(<String>['create', '--no-pub', '--template=app', projectDir.path]);

      // Remove the .metadata to simulate an older instantiation that didn't generate those.
      localFs.file(localFs.path.join(projectDir.path, '.metadata')).deleteSync();

      await runner.run(<String>['create', '--no-pub', projectDir.path]);

      final String metadata = localFs
          .file(localFs.path.join(projectDir.path, '.metadata'))
          .readAsStringSync();
      expect(LineSplitter.split(metadata), contains('project_type: app'));
    },
  );

  test('can re-gen app template over existing app project and detect the type', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>['create', '--no-pub', '--template=app', projectDir.path]);

    await runner.run(<String>['create', '--no-pub', projectDir.path]);

    final String metadata = localFs
        .file(localFs.path.join(projectDir.path, '.metadata'))
        .readAsStringSync();
    expect(LineSplitter.split(metadata), contains('project_type: app'));
  });

  test('can re-gen template over existing module project and detect the type', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>['create', '--no-pub', '--template=module', projectDir.path]);

    await runner.run(<String>['create', '--no-pub', projectDir.path]);

    final String metadata = localFs
        .file(localFs.path.join(projectDir.path, '.metadata'))
        .readAsStringSync();
    expect(LineSplitter.split(metadata), contains('project_type: module'));
  });

  test('can re-gen default template over existing plugin project and detect the type', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>['create', '--no-pub', '--template=plugin', projectDir.path]);

    await runner.run(<String>['create', '--no-pub', projectDir.path]);

    final String metadata = localFs
        .file(localFs.path.join(projectDir.path, '.metadata'))
        .readAsStringSync();
    expect(LineSplitter.split(metadata), contains('project_type: plugin'));
  });

  test('can re-gen default template over existing package project and detect the type', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>['create', '--no-pub', '--template=package', projectDir.path]);

    await runner.run(<String>['create', '--no-pub', projectDir.path]);

    final String metadata = localFs
        .file(localFs.path.join(projectDir.path, '.metadata'))
        .readAsStringSync();
    expect(LineSplitter.split(metadata), contains('project_type: package'));
  });

  test('can re-gen module .android/ folder, reusing custom org', () async {
    await _createProject(projectDir, <String>[
      '--template=module',
      '--org',
      'com.bar.foo',
    ], <String>[]);
    projectDir.childDirectory('.android').deleteSync(recursive: true);
    return _createProject(projectDir, <String>[], <String>[
      '.android/app/src/main/java/com/bar/foo/flutter_project/host/MainActivity.java',
    ]);
  });

  test('can re-gen ephemeral module .ios/ folder, reusing custom org', () async {
    await _createProject(projectDir, <String>[
      '--template=module',
      '--org',
      'com.bar.foo',
    ], <String>[]);
    final File pubspec = projectDir.childFile('pubspec.yaml');
    pubspec.writeAsStringSync(_removeIosEphemeralLine(pubspec.readAsStringSync()));
    projectDir.childDirectory('ios').deleteSync(recursive: true);
    await _createProject(
      projectDir,
      <String>[],
      <String>['.ios/Flutter'],
      unexpectedPaths: <String>['ios/', 'android/'],
    );
    projectDir.childDirectory('.ios').deleteSync(recursive: true);
    await _createProject(
      projectDir,
      <String>[],
      <String>['.ios/Flutter'],
      unexpectedPaths: <String>['ios/', 'android/'],
    );
    final FlutterProject project = _createToolContext().projectFactory.fromDirectory(projectDir);
    expect(
      await project.ios.productBundleIdentifier(BuildInfo.debug),
      'com.bar.foo.flutterProject',
    );
  });

  test('migrates ephemeral module to non-ephemeral module when iosEphemeral is false', () async {
    await _createProject(projectDir, <String>[
      '--template=module',
      '--org',
      'com.bar.foo',
    ], <String>[]);
    final File pubspec = projectDir.childFile('pubspec.yaml');
    final String originalPubspec = pubspec.readAsStringSync();
    // Simulate a legacy ephemeral module without iosEphemeral: false.
    pubspec.writeAsStringSync(_removeIosEphemeralLine(originalPubspec));
    projectDir.childDirectory('ios').deleteSync(recursive: true);
    await _createProject(
      projectDir,
      <String>[],
      <String>['.ios/Flutter', '.android/app/'],
      unexpectedPaths: <String>['ios/', 'android/'],
    );

    // Migrate to non-ephemeral by setting iosEphemeral: false and re-running create.
    pubspec.writeAsStringSync(originalPubspec);
    await _createProject(
      projectDir,
      <String>[],
      <String>[
        'ios/Flutter',
        'ios/Runner/AppDelegate.swift',
        'ios/Runner.xcodeproj/project.pbxproj',
        '.android/app/',
      ],
      unexpectedPaths: <String>['.ios/', 'android/'],
    );
    final FlutterProject project = _createToolContext().projectFactory.fromDirectory(projectDir);
    expect(project.ios.isEphemeralModule, isFalse);
    expect(
      await project.ios.productBundleIdentifier(BuildInfo.debug),
      'com.bar.foo.flutterProject',
    );
  });

  test('can re-gen app android/ folder, reusing custom org', () async {
    await _createProject(projectDir, <String>[
      '--no-pub',
      '--template=app',
      '--org',
      'com.bar.foo',
      '-a',
      'java',
    ], <String>[]);
    projectDir.childDirectory('android').deleteSync(recursive: true);
    return _createProject(
      projectDir,
      <String>['--no-pub', '-a', 'java'],
      <String>['android/app/src/main/java/com/bar/foo/flutter_project/MainActivity.java'],
      unexpectedPaths: <String>[
        'android/app/src/main/java/com/example/flutter_project/MainActivity.java',
      ],
    );
  });

  test('can re-gen app ios/ folder, reusing custom org', () async {
    await _createProject(projectDir, <String>[
      '--no-pub',
      '--template=app',
      '--org',
      'com.bar.foo',
    ], <String>[]);
    projectDir.childDirectory('ios').deleteSync(recursive: true);
    await _createProject(projectDir, <String>['--no-pub'], <String>[]);
    final FlutterProject project = _createToolContext().projectFactory.fromDirectory(projectDir);
    expect(
      await project.ios.productBundleIdentifier(BuildInfo.debug),
      'com.bar.foo.flutterProject',
    );
  });

  test('can re-gen plugin ios/ and example/ folders, reusing custom org', () async {
    // Even with SwiftPM feature flag disabled, plugins use SwiftPM structure.
    final featureFlags = TestFeatureFlags();
    await _createProject(
      projectDir,
      <String>[
        '--no-pub',
        '--template=plugin',
        '--org',
        'com.bar.foo',
        '-a',
        'java',
        '--platforms',
        'ios,android',
      ],
      <String>[],
      featureFlags: featureFlags,
    );
    projectDir.childDirectory('example').deleteSync(recursive: true);
    projectDir.childDirectory('ios').deleteSync(recursive: true);
    await _createProject(
      projectDir,
      <String>['--no-pub', '--template=plugin', '-a', 'java', '--platforms', 'ios,android'],
      <String>[
        'example/android/app/src/main/java/com/bar/foo/flutter_project_example/MainActivity.java',
        'ios/flutter_project/Sources/flutter_project/FlutterProjectPlugin.swift',
        'ios/flutter_project/Package.swift',
        'ios/flutter_project.podspec',
      ],
      featureFlags: featureFlags,
      unexpectedPaths: <String>[
        'example/android/app/src/main/java/com/example/flutter_project_example/MainActivity.java',
        'android/src/main/java/com/example/flutter_project/FlutterProjectPlugin.java',
        'ios/Classes/FlutterProjectPlugin.swift',
      ],
    );
    final FlutterProject project = _createToolContext().projectFactory.fromDirectory(projectDir);
    expect(
      await project.example.ios.productBundleIdentifier(BuildInfo.debug),
      'com.bar.foo.flutterProjectExample',
    );
  });

  test(
    'can re-gen plugin ios/ and example/ folders, reusing custom org, with SwiftPM enabled',
    () async {
      final featureFlags = TestFeatureFlags(isSwiftPackageManagerEnabled: true);
      await _createProject(
        projectDir,
        <String>[
          '--no-pub',
          '--template=plugin',
          '--org',
          'com.bar.foo',
          '-a',
          'java',
          '--platforms',
          'ios,android',
        ],
        <String>[],
        featureFlags: featureFlags,
      );
      projectDir.childDirectory('example').deleteSync(recursive: true);
      projectDir.childDirectory('ios').deleteSync(recursive: true);
      await _createProject(
        projectDir,
        <String>['--no-pub', '--template=plugin', '-a', 'java', '--platforms', 'ios,android'],
        <String>[
          'example/android/app/src/main/java/com/bar/foo/flutter_project_example/MainActivity.java',
          'ios/flutter_project/Sources/flutter_project/FlutterProjectPlugin.swift',
          'ios/flutter_project/Package.swift',
          'ios/flutter_project.podspec',
        ],
        featureFlags: featureFlags,
        unexpectedPaths: <String>[
          'example/android/app/src/main/java/com/example/flutter_project_example/MainActivity.java',
          'android/src/main/java/com/example/flutter_project/FlutterProjectPlugin.java',
          'ios/Classes/FlutterProjectPlugin.swift',
        ],
      );
      final FlutterProject project = _createToolContext().projectFactory.fromDirectory(projectDir);
      expect(
        await project.example.ios.productBundleIdentifier(BuildInfo.debug),
        'com.bar.foo.flutterProjectExample',
      );
    },
  );

  test('can re-gen plugin preserving existing CocoaPods structure', () async {
    await _createProject(
      projectDir,
      <String>['--no-pub', '--template=plugin', '--platforms', 'ios'],
      <String>[
        'ios/flutter_project/Sources/flutter_project/FlutterProjectPlugin.swift',
        'ios/flutter_project/Package.swift',
        'ios/flutter_project.podspec',
      ],
    );

    final Directory iosDir = projectDir.childDirectory('ios');
    final Directory sourcesDir = iosDir
        .childDirectory('flutter_project')
        .childDirectory('Sources')
        .childDirectory('flutter_project');
    final File swiftFile = sourcesDir.childFile('FlutterProjectPlugin.swift');
    final String swiftContent = swiftFile.readAsStringSync();

    final Directory classesDir = iosDir.childDirectory('Classes');
    classesDir.createSync(recursive: true);
    classesDir.childFile('FlutterProjectPlugin.swift').writeAsStringSync(swiftContent);

    // Delete SwiftPM structure and re-generate the plugin. It should preserve CocoaPods structure..
    iosDir.childDirectory('flutter_project').deleteSync(recursive: true);

    await _createProject(
      projectDir,
      <String>['--no-pub', '--template=plugin', '--platforms', 'ios'],
      <String>['ios/Classes/FlutterProjectPlugin.swift', 'ios/flutter_project.podspec'],
      unexpectedPaths: <String>[
        'ios/flutter_project/Sources/flutter_project/FlutterProjectPlugin.swift',
        'ios/flutter_project/Package.swift',
      ],
    );
  });

  test('fails to re-gen without specified org when org is ambiguous', () async {
    await _createProject(projectDir, <String>[
      '--no-pub',
      '--template=app',
      '--org',
      'com.bar.foo',
    ], <String>[]);
    localFs.directory(localFs.path.join(projectDir.path, 'ios')).deleteSync(recursive: true);
    await _createProject(projectDir, <String>[
      '--no-pub',
      '--template=app',
      '--org',
      'com.bar.baz',
    ], <String>[]);
    expect(
      () => _createProject(projectDir, <String>[], <String>[]),
      throwsToolExit(message: 'Ambiguous organization'),
    );
  });

  test('fails when file exists where output directory should be', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);
    final File existingFile = localFs.file(localFs.path.join(projectDir.path, 'bad'));
    if (!existingFile.existsSync()) {
      existingFile.createSync(recursive: true);
    }
    expect(
      runner.run(<String>['create', existingFile.path]),
      throwsToolExit(message: 'existing file'),
    );
  });

  test('fails overwrite when file exists where output directory should be', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);
    final File existingFile = localFs.file(localFs.path.join(projectDir.path, 'bad'));
    if (!existingFile.existsSync()) {
      existingFile.createSync(recursive: true);
    }
    expect(
      runner.run(<String>['create', '--overwrite', existingFile.path]),
      throwsToolExit(message: 'existing file'),
    );
  });

  test('overwrites existing directory when requested', () async {
    final Directory existingDirectory = localFs.directory(
      localFs.path.join(projectDir.path, 'bad'),
    );
    if (!existingDirectory.existsSync()) {
      existingDirectory.createSync(recursive: true);
    }
    final File existingFile = localFs.file(
      localFs.path.join(existingDirectory.path, 'lib', 'main.dart'),
    );
    existingFile.createSync(recursive: true);
    await _createProject(
      localFs.directory(existingDirectory.path),
      <String>['--overwrite', '-a', 'java'],
      <String>[
        'android/app/src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java',
        'lib/main.dart',
        'ios/Flutter/AppFrameworkInfo.plist',
        'ios/Runner/AppDelegate.swift',
        'ios/Runner/GeneratedPluginRegistrant.h',
      ],
    );
  });

  test('invokes pub in online and offline modes', () async {
    final CreateCommand command = createCreateCommand(
      toolContext: _createToolContext(processManager: loggingProcessManager),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);

    // Run pub online first in order to populate the pub cache.
    await runner.run(<String>['create', '--pub', projectDir.path]);
    final dartCommand = RegExp(r'dart-sdk[\\/]bin[\\/]dart');
    expect(
      loggingProcessManager.commands,
      contains(
        predicate(
          (List<String> c) =>
              dartCommand.hasMatch(c[0]) && c[1].contains('pub') && !c.contains('--offline'),
        ),
      ),
    );

    // Run pub offline.
    loggingProcessManager.clear();
    await runner.run(<String>['create', '--pub', '--offline', projectDir.path]);
    expect(
      loggingProcessManager.commands,
      contains(
        predicate(
          (List<String> c) =>
              dartCommand.hasMatch(c[0]) && c[1].contains('pub') && c.contains('--offline'),
        ),
      ),
    );
  });

  test('can create an empty application project', () async {
    await _createAndAnalyzeProject(
      projectDir,
      <String>['--no-pub', '--empty'],
      <String>[
        'lib/main.dart',
        'flutter_project.iml',
        'android/app/src/main/AndroidManifest.xml',
        'ios/Flutter/AppFrameworkInfo.plist',
      ],
      unexpectedPaths: <String>['test'],
      expectedGitignoreLines: flutterPluginsIgnores,
    );
    expect(
      projectDir.childDirectory('lib').childFile('main.dart').readAsStringSync(),
      contains("Text('Hello World!')"),
    );
    expect(
      projectDir.childDirectory('lib').childFile('main.dart').readAsStringSync(),
      isNot(contains('int _counter')),
    );
    expect(projectDir.childFile('analysis_options.yaml').readAsStringSync(), isNot(contains('#')));
    expect(
      projectDir.childFile('README.md').readAsStringSync(),
      isNot(contains('Getting Started')),
    );
  });

  test("can't create an empty non-application project", () async {
    final String outputDir = localFs.path.join(tempDir.path, 'test_project');
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);
    final args = <String>['create', '--no-pub', '--empty', '--template=plugin', outputDir];

    await expectLater(
      runner.run(args),
      throwsToolExit(message: 'The --empty flag is only supported for the app template.'),
    );
  });

  test('does not remove an existing test/ directory when recreating an application project with the --empty flag', () async {
    await _createProject(projectDir, <String>['--no-pub', '--empty'], <String>[]);

    projectDir.childDirectory('test').childFile('example_test.dart').createSync(recursive: true);

    await _createProject(
      projectDir,
      <String>['--no-pub', '--empty'],
      <String>['test/example_test.dart'],
    );

    expect(projectDir.childDirectory('test').childFile('example_test.dart'), exists);
  });

  test('does not create a test/ directory when creating a new application project with the --empty flag', () async {
    await _createProject(
      projectDir,
      <String>['--no-pub', '--empty'],
      <String>[],
      unexpectedPaths: <String>['test'],
    );

    expect(projectDir.childDirectory('test'), isNot(exists));
  });

  test("does not create a test/ directory, if it doesn't already exist, when recreating an application project with the --empty flag", () async {
    await _createProject(projectDir, <String>['--no-pub', '--empty'], <String>[]);

    await _createProject(
      projectDir,
      <String>['--no-pub', '--empty'],
      <String>[],
      unexpectedPaths: <String>['test'],
    );

    expect(projectDir.childDirectory('test'), isNot(exists));
  });

  test('can create a sample-based project', () async {
    await _createAndAnalyzeProject(
      projectDir,
      <String>['--no-pub', '--sample=foo.bar.Baz'],
      <String>[
        'lib/main.dart',
        'flutter_project.iml',
        'android/app/src/main/AndroidManifest.xml',
        'ios/Flutter/AppFrameworkInfo.plist',
      ],
      expectedGitignoreLines: flutterPluginsIgnores,
      httpClientFactory: () => FakeHttpClient.list(<FakeRequest>[
        FakeRequest(
          Uri.parse('https://main-api.flutter.dev/snippets/foo.bar.Baz.dart'),
          response: FakeResponse(body: utf8.encode('void main() {}')),
        ),
      ]),
      unexpectedPaths: <String>['test'],
    );
    expect(
      projectDir.childDirectory('lib').childFile('main.dart').readAsStringSync(),
      contains('void main() {}'),
    );
  });

  test('null-safe sample-based project have no analyzer errors', () async {
    await _createAndAnalyzeProject(
      projectDir,
      <String>['--no-pub', '--sample=foo.bar.Baz'],
      <String>['lib/main.dart'],
      httpClientFactory: () => FakeHttpClient.list(<FakeRequest>[
        FakeRequest(
          Uri.parse('https://main-api.flutter.dev/snippets/foo.bar.Baz.dart'),
          response: FakeResponse(
            body: utf8.encode('void main() { String? foo; print(foo); } // ignore: avoid_print'),
          ),
        ),
      ]),
    );
    expect(
      projectDir.childDirectory('lib').childFile('main.dart').readAsStringSync(),
      contains('String?'), // uses null-safe syntax
    );
  });

  test('can write samples index to disk', () async {
    final String outputFile = localFs.path.join(tempDir.path, 'flutter_samples.json');
    final CreateCommand command = createCreateCommand(
      httpClientFactory: () => FakeHttpClient.list(<FakeRequest>[
        FakeRequest(
          Uri.parse('https://main-api.flutter.dev/snippets/index.json'),
          response: FakeResponse(body: utf8.encode(samplesIndexJson)),
        ),
      ]),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);
    final args = <String>['create', '--list-samples', outputFile];

    await runner.run(args);
    final File expectedFile = localFs.file(outputFile);
    expect(expectedFile, exists);
    expect(expectedFile.readAsStringSync(), equals(samplesIndexJson));
  });

  test('Throws tool exit on empty samples index', () async {
    final String outputFile = localFs.path.join(tempDir.path, 'flutter_samples.json');
    final CreateCommand command = createCreateCommand(
      httpClientFactory: () => FakeHttpClient.list(<FakeRequest>[
        FakeRequest(Uri.parse('https://main-api.flutter.dev/snippets/index.json')),
      ]),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);
    final args = <String>['create', '--list-samples', outputFile];

    await expectLater(
      runner.run(args),
      throwsToolExit(exitCode: 2, message: 'Unable to download samples'),
    );
  });

  test('provides an error to the user if samples json download fails', () async {
    final String outputFile = localFs.path.join(tempDir.path, 'flutter_samples.json');
    final CreateCommand command = createCreateCommand(
      httpClientFactory: () => FakeHttpClient.list(<FakeRequest>[
        FakeRequest(
          Uri.parse('https://main-api.flutter.dev/snippets/index.json'),
          response: const FakeResponse(statusCode: HttpStatus.notFound),
        ),
      ]),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);
    final args = <String>['create', '--list-samples', outputFile];

    await expectLater(
      runner.run(args),
      throwsToolExit(exitCode: 2, message: 'Failed to write samples'),
    );
    expect(localFs.file(outputFile), isNot(exists));
  });

  test('plugin does not support any platform by default', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>['create', '--no-pub', '--template=plugin', projectDir.path]);

    expect(projectDir.childDirectory('ios'), isNot(exists));
    expect(projectDir.childDirectory('android'), isNot(exists));
    expect(projectDir.childDirectory('web'), isNot(exists));
    expect(projectDir.childDirectory('linux'), isNot(exists));
    expect(projectDir.childDirectory('windows'), isNot(exists));
    expect(projectDir.childDirectory('macos'), isNot(exists));

    expect(projectDir.childDirectory('example').childDirectory('ios'), isNot(exists));
    expect(projectDir.childDirectory('example').childDirectory('android'), isNot(exists));
    expect(projectDir.childDirectory('example').childDirectory('web'), isNot(exists));
    expect(projectDir.childDirectory('example').childDirectory('linux'), isNot(exists));
    expect(projectDir.childDirectory('example').childDirectory('windows'), isNot(exists));
    expect(projectDir.childDirectory('example').childDirectory('macos'), isNot(exists));
    validatePubspecForPlugin(
      projectDir: projectDir.absolute.path,
      expectedPlatforms: <String>['some_platform'],
      pluginClass: 'somePluginClass',
      unexpectedPlatforms: <String>['ios', 'android', 'web', 'linux', 'windows', 'macos'],
    );
  });

  test('plugin creates platform interface by default', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>['create', '--no-pub', '--template=plugin', projectDir.path]);

    expect(projectDir.childDirectory('lib').childFile('flutter_project_pigeon.dart'), exists);
    expect(
      projectDir.childDirectory('lib').childFile('flutter_project_platform_interface.dart'),
      exists,
    );
  });

  test('plugin passes analysis and unit tests', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>['create', '--no-pub', '--template=plugin', projectDir.path]);

    await _getPackages(projectDir);
    await analyzeProject(projectDir.path);
    await _runFlutterTest(projectDir);
  });

  test('plugin example passes analysis and unit tests', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>['create', '--no-pub', '--template=plugin', projectDir.path]);

    final Directory exampleDir = projectDir.childDirectory('example');

    await _getPackages(exampleDir);
    await analyzeProject(exampleDir.path);
    await _runFlutterTest(exampleDir);
  });

  test('plugin supports ios if requested', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--platform=ios',
      projectDir.path,
    ]);

    expect(projectDir.childDirectory('ios'), exists);
    expect(projectDir.childDirectory('example').childDirectory('ios'), exists);
    validatePubspecForPlugin(
      projectDir: projectDir.absolute.path,
      expectedPlatforms: <String>['ios'],
      pluginClass: 'FlutterProjectPlugin',
      unexpectedPlatforms: <String>['some_platform'],
    );
    expect(logger.errorText, isNot(contains(_kNoPlatformsMessage)));
  });

  test('plugin supports android if requested', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--platform=android',
      projectDir.path,
    ]);

    expect(projectDir.childDirectory('android'), exists);
    expect(projectDir.childDirectory('example').childDirectory('android'), exists);
    validatePubspecForPlugin(
      projectDir: projectDir.absolute.path,
      expectedPlatforms: const <String>['android'],
      pluginClass: 'FlutterProjectPlugin',
      unexpectedPlatforms: <String>['some_platform'],
      androidIdentifier: 'com.example.flutter_project',
    );
    expect(logger.errorText, isNot(contains(_kNoPlatformsMessage)));
  });

  test('plugin supports web if requested', () async {
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(isWebEnabled: true),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--platform=web',
      projectDir.path,
    ]);
    expect(projectDir.childDirectory('lib').childFile('flutter_project_web.dart'), exists);
    validatePubspecForPlugin(
      projectDir: projectDir.absolute.path,
      expectedPlatforms: const <String>['web'],
      pluginClass: 'FlutterProjectWeb',
      unexpectedPlatforms: <String>['some_platform'],
      androidIdentifier: 'com.example.flutter_project',
      webFileName: 'flutter_project_web.dart',
    );
    expect(logger.errorText, isNot(contains(_kNoPlatformsMessage)));

    await _getPackages(projectDir);
    await analyzeProject(projectDir.path);
    await _runFlutterTest(projectDir);
  });

  test('plugin does not support web if feature is not enabled', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--platform=web',
      projectDir.path,
    ]);
    expect(projectDir.childDirectory('lib').childFile('flutter_project_web.dart'), isNot(exists));
    validatePubspecForPlugin(
      projectDir: projectDir.absolute.path,
      expectedPlatforms: const <String>['some_platform'],
      pluginClass: 'somePluginClass',
      unexpectedPlatforms: <String>['web'],
    );
    expect(logger.errorText, contains(_kNoPlatformsMessage));
  });

  test('create an empty plugin, then add ios', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);
    await runner.run(<String>['create', '--no-pub', '--template=plugin', projectDir.path]);
    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--platform=ios',
      projectDir.path,
    ]);

    expect(projectDir.childDirectory('ios'), exists);
    expect(projectDir.childDirectory('example').childDirectory('ios'), exists);
  });

  test('create an empty plugin, then add android', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);
    await runner.run(<String>['create', '--no-pub', '--template=plugin', projectDir.path]);
    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--platform=android',
      projectDir.path,
    ]);

    expect(projectDir.childDirectory('android'), exists);
    expect(projectDir.childDirectory('example').childDirectory('android'), exists);
  });

  test('create an empty plugin, then add linux', () async {
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(isLinuxEnabled: true),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);
    await runner.run(<String>['create', '--no-pub', '--template=plugin', projectDir.path]);
    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--platform=linux',
      projectDir.path,
    ]);

    expect(projectDir.childDirectory('linux'), exists);
    expect(projectDir.childDirectory('example').childDirectory('linux'), exists);
  });

  test('create an empty plugin, then add macos', () async {
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(isMacOSEnabled: true),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);
    await runner.run(<String>['create', '--no-pub', '--template=plugin', projectDir.path]);
    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--platform=macos',
      projectDir.path,
    ]);

    expect(projectDir.childDirectory('macos'), exists);
    expect(projectDir.childDirectory('example').childDirectory('macos'), exists);
  });

  test('create an empty plugin, then add windows', () async {
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(isWindowsEnabled: true),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);
    await runner.run(<String>['create', '--no-pub', '--template=plugin', projectDir.path]);
    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--platform=windows',
      projectDir.path,
    ]);

    expect(projectDir.childDirectory('windows'), exists);
    expect(projectDir.childDirectory('example').childDirectory('windows'), exists);
  });

  test('create an empty plugin, then add web', () async {
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(isWebEnabled: true),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);
    await runner.run(<String>['create', '--no-pub', '--template=plugin', projectDir.path]);
    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--platform=web',
      projectDir.path,
    ]);

    expect(projectDir.childDirectory('lib').childFile('flutter_project_web.dart'), exists);
  });

  test('create a plugin with ios, then add macos', () async {
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(isMacOSEnabled: true),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);
    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--platform=ios',
      projectDir.path,
    ]);
    expect(projectDir.childDirectory('ios'), exists);
    expect(projectDir.childDirectory('example').childDirectory('ios'), exists);
    validatePubspecForPlugin(
      projectDir: projectDir.absolute.path,
      expectedPlatforms: const <String>['ios'],
      pluginClass: 'FlutterProjectPlugin',
      unexpectedPlatforms: <String>['some_platform'],
    );

    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--platform=macos',
      projectDir.path,
    ]);
    expect(projectDir.childDirectory('macos'), exists);
    expect(projectDir.childDirectory('example').childDirectory('macos'), exists);
    expect(projectDir.childDirectory('ios'), exists);
    expect(projectDir.childDirectory('example').childDirectory('ios'), exists);
  });

  test('create a plugin with ios and android', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);
    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--platforms=ios,android',
      projectDir.path,
    ]);
    expect(projectDir.childDirectory('ios'), exists);
    expect(projectDir.childDirectory('example').childDirectory('ios'), exists);

    expect(projectDir.childDirectory('android'), exists);
    expect(projectDir.childDirectory('example').childDirectory('android'), exists);
    expect(projectDir.childDirectory('ios'), exists);
    expect(projectDir.childDirectory('example').childDirectory('ios'), exists);
    validatePubspecForPlugin(
      projectDir: projectDir.absolute.path,
      expectedPlatforms: const <String>['ios', 'android'],
      pluginClass: 'FlutterProjectPlugin',
      unexpectedPlatforms: <String>['some_platform'],
      androidIdentifier: 'com.example.flutter_project',
    );
  });

  test('plugin includes native iOS unit tests', () async {
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(isMacOSEnabled: true),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--platforms=ios,macos',
      projectDir.path,
    ]);

    expect(
      projectDir
          .childDirectory('example')
          .childDirectory('ios')
          .childDirectory('RunnerTests')
          .childFile('RunnerTests.swift'),
      exists,
    );
    expect(
      projectDir
          .childDirectory('example')
          .childDirectory('macos')
          .childDirectory('RunnerTests')
          .childFile('RunnerTests.swift'),
      exists,
    );
  });

  test('plugin includes native Kotlin unit tests', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--org=com.example',
      '--platforms=android',
      projectDir.path,
    ]);

    expect(
      projectDir
          .childDirectory('android')
          .childDirectory('src')
          .childDirectory('test')
          .childDirectory('kotlin')
          .childDirectory('com')
          .childDirectory('example')
          .childDirectory('flutter_project')
          .childFile('FlutterProjectPluginTest.kt'),
      exists,
    );
  });

  test('plugin includes native Java unit tests', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--org=com.example',
      '--platforms=android',
      '-a',
      'java',
      projectDir.path,
    ]);

    expect(
      projectDir
          .childDirectory('android')
          .childDirectory('src')
          .childDirectory('test')
          .childDirectory('java')
          .childDirectory('com')
          .childDirectory('example')
          .childDirectory('flutter_project')
          .childFile('FlutterProjectPluginTest.java'),
      exists,
    );
  });

  test('plugin includes only setting.gradle.kts', () async {
    // Regression test for https://github.com/flutter/flutter/issues/181565.
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--org=com.example',
      '--platforms=android',
      projectDir.path,
    ]);

    expect(projectDir.childDirectory('android').childFile('settings.gradle.kts'), exists);
    expect(projectDir.childDirectory('android').childFile('settings.gradle'), isNot(exists));
  });

  test('plugin includes native Swift unit tests', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--platforms=ios',
      projectDir.path,
    ]);

    expect(
      projectDir
          .childDirectory('example')
          .childDirectory('ios')
          .childDirectory('RunnerTests')
          .childFile('RunnerTests.swift'),
      exists,
    );
  });

  test('plugin includes native Windows unit tests', () async {
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(isWindowsEnabled: true),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--platforms=windows',
      projectDir.path,
    ]);

    expect(
      projectDir
          .childDirectory('windows')
          .childDirectory('test')
          .childFile('flutter_project_plugin_test.cpp'),
      exists,
    );
  });

  test('plugin includes native Linux unit tests', () async {
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(isLinuxEnabled: true),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--platforms=linux',
      projectDir.path,
    ]);

    expect(
      projectDir
          .childDirectory('linux')
          .childDirectory('test')
          .childFile('flutter_project_plugin_test.cc'),
      exists,
    );
  });

  test('create a module with --platforms throws error.', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);
    await expectLater(
      runner.run(<String>[
        'create',
        '--no-pub',
        '--template=module',
        '--platform=ios',
        projectDir.path,
      ]),
      throwsToolExit(message: 'The "--platforms" argument is not supported', exitCode: 2),
    );
  });

  test('create a package with --platforms throws error.', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);
    await expectLater(
      runner.run(<String>[
        'create',
        '--no-pub',
        '--template=package',
        '--platform=ios',
        projectDir.path,
      ]),
      throwsToolExit(message: 'The "--platforms" argument is not supported', exitCode: 2),
    );
  });

  test('create an ffi package with --platforms throws error.', () async {
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(isNativeAssetsEnabled: true),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);
    await expectLater(
      runner.run(<String>[
        'create',
        '--no-pub',
        '--template=package_ffi',
        '--platform=ios',
        projectDir.path,
      ]),
      throwsToolExit(message: 'The "--platforms" argument is not supported', exitCode: 2),
    );
  });

  test('create a plugin with android, delete then re-create folders', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);
    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--platform=android',
      projectDir.path,
    ]);
    expect(projectDir.childDirectory('android'), exists);
    expect(projectDir.childDirectory('example').childDirectory('android'), exists);

    localFs.file(localFs.path.join(projectDir.path, 'android')).deleteSync(recursive: true);
    localFs.file(localFs.path.join(projectDir.path, 'example/android')).deleteSync(recursive: true);
    expect(projectDir.childDirectory('android'), isNot(exists));
    expect(projectDir.childDirectory('example').childDirectory('android'), isNot(exists));

    await runner.run(<String>['create', '--no-pub', projectDir.path]);

    expect(projectDir.childDirectory('android'), exists);
    expect(projectDir.childDirectory('example').childDirectory('android'), exists);
  });

  test(
    'create a plugin with android, delete then re-create folders while also adding windows',
    () async {
      final CreateCommand command = createCreateCommand(
        featureFlags: TestFeatureFlags(isWindowsEnabled: true),
      );
      final CommandRunner<void> runner = _createCommandRunner(command);
      await runner.run(<String>[
        'create',
        '--no-pub',
        '--template=plugin',
        '--platform=android',
        projectDir.path,
      ]);
      expect(projectDir.childDirectory('android'), exists);
      expect(projectDir.childDirectory('example').childDirectory('android'), exists);

      localFs.file(localFs.path.join(projectDir.path, 'android')).deleteSync(recursive: true);
      localFs
          .file(localFs.path.join(projectDir.path, 'example/android'))
          .deleteSync(recursive: true);
      expect(projectDir.childDirectory('android'), isNot(exists));
      expect(projectDir.childDirectory('example').childDirectory('android'), isNot(exists));

      await runner.run(<String>[
        'create',
        '--no-pub',
        '--template=plugin',
        '--platform=windows',
        projectDir.path,
      ]);

      expect(projectDir.childDirectory('android'), exists);
      expect(projectDir.childDirectory('example').childDirectory('android'), exists);
      expect(projectDir.childDirectory('windows'), exists);
      expect(projectDir.childDirectory('example').childDirectory('windows'), exists);
    },
  );

  test('flutter create . on and existing plugin does not add android folders if android is not supported in pubspec', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);
    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--platform=ios',
      projectDir.path,
    ]);

    await runner.run(<String>['create', '--no-pub', projectDir.path]);
    expect(projectDir.childDirectory('android'), isNot(exists));
    expect(projectDir.childDirectory('example').childDirectory('android'), isNot(exists));
  });

  test(
    'flutter create . on and existing plugin does not add windows folder even feature is enabled',
    () async {
      final CreateCommand command = createCreateCommand(
        featureFlags: TestFeatureFlags(isWindowsEnabled: true),
      );
      final CommandRunner<void> runner = _createCommandRunner(command);
      await runner.run(<String>[
        'create',
        '--no-pub',
        '--template=plugin',
        '--platform=android',
        projectDir.path,
      ]);

      await runner.run(<String>['create', '--no-pub', projectDir.path]);
      expect(projectDir.childDirectory('windows'), isNot(exists));
      expect(projectDir.childDirectory('example').childDirectory('windows'), isNot(exists));
    },
  );

  test(
    'flutter create . on and existing plugin does not add linux folder even feature is enabled',
    () async {
      final CreateCommand command = createCreateCommand(
        featureFlags: TestFeatureFlags(isLinuxEnabled: true),
      );
      final CommandRunner<void> runner = _createCommandRunner(command);
      await runner.run(<String>[
        'create',
        '--no-pub',
        '--template=plugin',
        '--platform=android',
        projectDir.path,
      ]);

      await runner.run(<String>['create', '--no-pub', projectDir.path]);
      expect(projectDir.childDirectory('linux'), isNot(exists));
      expect(projectDir.childDirectory('example').childDirectory('linux'), isNot(exists));
    },
  );

  test(
    'flutter create . on and existing plugin does not add web files even feature is enabled',
    () async {
      final CreateCommand command = createCreateCommand(
        featureFlags: TestFeatureFlags(isWebEnabled: true),
      );
      final CommandRunner<void> runner = _createCommandRunner(command);
      await runner.run(<String>[
        'create',
        '--no-pub',
        '--template=plugin',
        '--platform=android',
        projectDir.path,
      ]);

      await runner.run(<String>['create', '--no-pub', projectDir.path]);
      expect(projectDir.childDirectory('lib').childFile('flutter_project_web.dart'), isNot(exists));
    },
  );

  test(
    'flutter create . on and existing plugin does not add macos folder even feature is enabled',
    () async {
      final CreateCommand command = createCreateCommand(
        featureFlags: TestFeatureFlags(isMacOSEnabled: true),
      );
      final CommandRunner<void> runner = _createCommandRunner(command);
      await runner.run(<String>[
        'create',
        '--no-pub',
        '--template=plugin',
        '--platform=android',
        projectDir.path,
      ]);

      await runner.run(<String>['create', '--no-pub', projectDir.path]);
      expect(projectDir.childDirectory('macos'), isNot(exists));
      expect(projectDir.childDirectory('example').childDirectory('macos'), isNot(exists));
    },
  );

  test('flutter create . on and existing plugin should show "Your example app code in"', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);
    final String projectDirPath = localFs.path.normalize(projectDir.absolute.path);
    final String relativePluginPath = localFs.path.normalize(localFs.path.relative(projectDirPath));
    final String relativeExamplePath = localFs.path.normalize(
      localFs.path.join(relativePluginPath, 'example/lib/main.dart'),
    );

    await runner.run(<String>[
      'create',
      '--no-pub',
      '--org=com.example',
      '--template=plugin',
      '--platform=android',
      projectDir.path,
    ]);
    expect(logger.statusText, contains('Your example app code is in $relativeExamplePath.\n'));
    await runner.run(<String>[
      'create',
      '--no-pub',
      '--org=com.example',
      '--template=plugin',
      '--platform=ios',
      projectDir.path,
    ]);
    expect(logger.statusText, contains('Your example app code is in $relativeExamplePath.\n'));
    await runner.run(<String>['create', '--no-pub', projectDir.path]);
    expect(logger.statusText, contains('Your example app code is in $relativeExamplePath.\n'));
  });

  test(
    'flutter create -t plugin in an empty folder should not show pubspec.yaml updating suggestion',
    () async {
      final CreateCommand command = createCreateCommand();
      final CommandRunner<void> runner = _createCommandRunner(command);
      await runner.run(<String>[
        'create',
        '--no-pub',
        '--template=plugin',
        '--platform=android',
        projectDir.path,
      ]);
      final String projectDirPath = localFs.path.normalize(projectDir.absolute.path);
      final String relativePluginPath = localFs.path.normalize(
        localFs.path.relative(projectDirPath),
      );
      expect(
        logger.statusText,
        isNot(
          contains('You need to update $relativePluginPath/pubspec.yaml to support android.\n'),
        ),
      );
    },
  );

  test(
    'flutter create -t plugin in an existing plugin should show pubspec.yaml updating suggestion',
    () async {
      final CreateCommand command = createCreateCommand();
      final CommandRunner<void> runner = _createCommandRunner(command);
      final String projectDirPath = localFs.path.normalize(projectDir.absolute.path);
      final String relativePluginPath = localFs.path.normalize(
        localFs.path.relative(projectDirPath),
      );
      await runner.run(<String>[
        'create',
        '--no-pub',
        '--template=plugin',
        '--platform=ios',
        projectDir.path,
      ]);
      expect(
        logger.statusText,
        isNot(contains('You need to update $relativePluginPath/pubspec.yaml to support ios.\n')),
      );
      await runner.run(<String>[
        'create',
        '--no-pub',
        '--template=plugin',
        '--platform=android',
        projectDir.path,
      ]);
      expect(
        logger.statusText,
        contains('You need to update $relativePluginPath/pubspec.yaml to support android.\n'),
      );
    },
  );

  test('newly created iOS plugins has correct min iOS version', () async {
    final String flutterToolsAbsolutePath = localFs.path.join(
      getFlutterRoot(),
      'packages',
      'flutter_tools',
    );
    final iosPluginTemplates = <String>[
      localFs.path.join(
        flutterToolsAbsolutePath,
        'templates',
        'plugin',
        'ios.tmpl',
        'projectName.podspec.tmpl',
      ),
      localFs.path.join(
        flutterToolsAbsolutePath,
        'templates',
        'plugin_ffi',
        'ios.tmpl',
        'projectName.podspec.tmpl',
      ),
    ];

    for (final templatePath in iosPluginTemplates) {
      final String rawTemplate = localFs.file(templatePath).readAsStringSync();
      expect(rawTemplate, contains("s.platform = :ios, '15.0'"));
    }

    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);
    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--platform=ios',
      projectDir.path,
    ]);

    expect(projectDir.childDirectory('ios').childFile('flutter_project.podspec'), exists);
    final String rawPodSpec = await projectDir
        .childDirectory('ios')
        .childFile('flutter_project.podspec')
        .readAsString();
    expect(rawPodSpec, contains("s.platform = :ios, '15.0'"));
  });

  test('default app uses flutter default versions', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>['create', '--no-pub', projectDir.path]);

    expect(localFs.isFileSync('${projectDir.path}/android/app/build.gradle.kts'), true);

    final String buildContent = await localFs
        .file('${projectDir.path}/android/app/build.gradle.kts')
        .readAsString();

    expect(buildContent.contains('compileSdk = flutter.compileSdkVersion'), true);
    expect(buildContent.contains('ndkVersion = flutter.ndkVersion'), true);
    expect(buildContent.contains('minSdk = flutter.minSdkVersion'), true);
    expect(buildContent.contains('targetSdk = flutter.targetSdkVersion'), true);
  });

  test('Android Java plugin contains namespace', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--no-pub',
      '-t',
      'plugin',
      '--org',
      'com.bar.foo',
      '-a',
      'java',
      '--platforms=android',
      projectDir.path,
    ]);

    final File buildGradleFile = localFs.file('${projectDir.path}/android/build.gradle.kts');

    expect(buildGradleFile.existsSync(), true);

    final String buildGradleContent = await buildGradleFile.readAsString();

    expect(buildGradleContent.contains('namespace = "com.bar.foo.flutter_project"'), true);
  });

  test('Android FFI plugin contains namespace', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--no-pub',
      '-t',
      'plugin_ffi',
      '--org',
      'com.bar.foo',
      '--platforms=android',
      projectDir.path,
    ]);

    final File buildGradleFile = localFs.file('${projectDir.path}/android/build.gradle');

    expect(buildGradleFile.existsSync(), true);

    final String buildGradleContent = await buildGradleFile.readAsString();

    expect(buildGradleContent.contains('namespace = "com.bar.foo.flutter_project"'), true);
  });

  test('creates a plugin with shared darwin implementation', () async {
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(isMacOSEnabled: true),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--platforms=darwin',
      '--project-name=darwin_plugin',
      projectDir.path,
    ]);

    expect(
      projectDir.childDirectory('darwin').existsSync(),
      isTrue,
      reason: 'darwin directory should exist',
    );
    expect(
      projectDir.childDirectory('example').childDirectory('ios').existsSync(),
      isTrue,
      reason: 'example/ios directory should exist',
    );
    expect(
      projectDir.childDirectory('example').childDirectory('macos').existsSync(),
      isTrue,
      reason: 'example/macos directory should exist',
    );

    final File pubspec = projectDir.childFile('pubspec.yaml');
    final String pubspecContent = await pubspec.readAsString();
    expect(pubspecContent, contains('ios:'));
    expect(pubspecContent, contains('macos:'));
    expect(pubspecContent, contains('pluginClass: DarwinPlugin'));
    expect(pubspecContent, contains('sharedDarwinSource: true'));

    final File podspec = projectDir.childDirectory('darwin').childFile('darwin_plugin.podspec');
    final String podspecContent = await podspec.readAsString();
    expect(podspecContent, contains("s.ios.deployment_target = '15.0'"));
    expect(podspecContent, contains("s.osx.deployment_target = '12.0'"));

    final File swiftFile = projectDir
        .childDirectory('darwin')
        .childDirectory('darwin_plugin')
        .childDirectory('Sources')
        .childDirectory('darwin_plugin')
        .childFile('DarwinPlugin.swift');
    final String swiftContent = await swiftFile.readAsString();
    expect(swiftContent, contains('#if os(iOS)'));
    expect(swiftContent, contains('#elseif os(macOS)'));

    final File packageSwift = projectDir
        .childDirectory('darwin')
        .childDirectory('darwin_plugin')
        .childFile('Package.swift');
    expect(packageSwift.existsSync(), isTrue, reason: 'Package.swift should exist');
  });

  test('can create a darwin plugin project', () async {
    await _createAndAnalyzeProject(
      projectDir,
      <String>['--template=plugin', '--platforms=darwin'],
      <String>[
        'pubspec.yaml',
        'darwin/flutter_project.podspec',
        'darwin/flutter_project/Sources/flutter_project/FlutterProjectPlugin.swift',
        'darwin/flutter_project/Package.swift',
        'example/ios/Runner.xcworkspace',
        'example/macos/Runner.xcworkspace',
      ],
      featureFlags: TestFeatureFlags(isMacOSEnabled: true),
      unexpectedPaths: <String>[
        'ios/flutter_project.podspec',
        'macos/flutter_project.podspec',
        'darwin/Classes/FlutterProjectPlugin.swift',
      ],
    );
    final String rawPubspec = await projectDir.childFile('pubspec.yaml').readAsString();
    final pubspec = Pubspec.parse(rawPubspec);
    final platforms = (pubspec.flutter!['plugin'] as YamlMap)['platforms'] as YamlMap;

    expect(platforms, contains('ios'));
    expect(platforms, contains('macos'));
    expect((platforms['ios'] as YamlMap)['sharedDarwinSource'], true);
    expect((platforms['macos'] as YamlMap)['sharedDarwinSource'], true);
  });

  test(
    'creates a plugin with shared darwin implementation with both SwiftPM and CocoaPods',
    () async {
      // Even with SwiftPM feature flag disabled, plugins should support both.
      final CreateCommand command = createCreateCommand(
        featureFlags: TestFeatureFlags(isMacOSEnabled: true),
      );
      final CommandRunner<void> runner = _createCommandRunner(command);

      await runner.run(<String>[
        'create',
        '--no-pub',
        '--template=plugin',
        '--platforms=darwin',
        '--project-name=darwin_plugin',
        projectDir.path,
      ]);

      expect(
        projectDir.childDirectory('darwin').existsSync(),
        isTrue,
        reason: 'darwin directory should exist',
      );

      // Verify Package.swift content
      final File packageSwift = projectDir
          .childDirectory('darwin')
          .childDirectory('darwin_plugin')
          .childFile('Package.swift');
      final String packageSwiftContent = await packageSwift.readAsString();
      expect(packageSwiftContent, contains('.macOS("12.0")'));
      expect(packageSwiftContent, contains('.iOS("15.0")'));

      // Verify podspec exists (CocoaPods)
      final File podspec = projectDir.childDirectory('darwin').childFile('darwin_plugin.podspec');
      expect(podspec.existsSync(), isTrue, reason: 'podspec should exist for CocoaPods support');
    },
  );

  test('creates a plugin with shared darwin implementation with SwiftPM enabled', () async {
    // Ensure Swift Package Manager is enabled to test the SPM path
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(isSwiftPackageManagerEnabled: true, isMacOSEnabled: true),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--platforms=darwin',
      '--project-name=darwin_plugin',
      projectDir.path,
    ]);

    expect(
      projectDir.childDirectory('darwin').existsSync(),
      isTrue,
      reason: 'darwin directory should exist',
    );

    // Verify Package.swift content (SwiftPM)
    final File packageSwift = projectDir
        .childDirectory('darwin')
        .childDirectory('darwin_plugin')
        .childFile('Package.swift');
    final String packageSwiftContent = await packageSwift.readAsString();
    expect(packageSwiftContent, contains('.macOS("12.0")'));
    expect(packageSwiftContent, contains('.iOS("15.0")'));

    // Verify podspec exists (CocoaPods)
    final File podspec = projectDir.childDirectory('darwin').childFile('darwin_plugin.podspec');
    expect(podspec.existsSync(), isTrue, reason: 'podspec should exist for CocoaPods support');
  });

  test('should show warning when darwin is requested and macOS and iOS are disabled', () async {
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(isIOSEnabled: false),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--platforms=darwin',
      projectDir.path,
    ]);
    expect(
      logger.statusText,
      contains(
        'The darwin platform is currently not supported on your local environment.\n'
        'You must have a macOS host with Xcode installed to develop for iOS or macOS.\n',
      ),
    );
  });

  test(
    'should show warning when darwin is requested and ios is disabled, but still create macos',
    () async {
      final CreateCommand command = createCreateCommand(
        featureFlags: TestFeatureFlags(isIOSEnabled: false, isMacOSEnabled: true),
      );
      final CommandRunner<void> runner = _createCommandRunner(command);

      await runner.run(<String>[
        'create',
        '--no-pub',
        '--template=plugin',
        '--platforms=darwin,macos',
        projectDir.path,
      ]);
      expect(
        logger.warningText,
        contains('To use the "darwin" platform, you must have both iOS and macOS enabled.'),
      );
      expect(projectDir.childDirectory('darwin').existsSync(), isFalse);
      expect(projectDir.childDirectory('ios').existsSync(), isFalse);
      expect(projectDir.childDirectory('macos').existsSync(), isTrue);
      expect(projectDir.childDirectory('example').childDirectory('macos').existsSync(), isTrue);

      final String pubspec = await projectDir.childFile('pubspec.yaml').readAsString();
      expect(pubspec.contains('macos:'), isTrue);
      expect(pubspec.contains('ios:'), isFalse);
      expect(pubspec.contains('darwin:'), isFalse);
    },
  );

  test('Android FFI plugin contains 16kb page support', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--no-pub',
      '-t',
      'plugin_ffi',
      '--org',
      'com.bar.foo',
      '--platforms=android',
      projectDir.path,
    ]);

    final File cmakeLists = localFs.file('${projectDir.path}/src/CMakeLists.txt');

    expect(cmakeLists.existsSync(), true);

    final String cmakeListsContent = await cmakeLists.readAsString();
    // If we ever change the flags, this should be accounted for in the
    // migration as well:
    // lib/src/android/migrations/cmake_android_16k_pages_migration.dart
    const expected16KbFlags = 'PRIVATE "-Wl,-z,max-page-size=16384")';
    expect(cmakeListsContent, contains(expected16KbFlags));
  });

  test('Android Kotlin plugin contains namespace', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--no-pub',
      '-t',
      'plugin',
      '--org',
      'com.bar.foo',
      '-a',
      'kotlin',
      '--platforms=android',
      projectDir.path,
    ]);

    final File buildGradleFile = localFs.file('${projectDir.path}/android/build.gradle.kts');

    expect(buildGradleFile.existsSync(), true);

    final String buildGradleContent = await buildGradleFile.readAsString();

    expect(buildGradleContent.contains('namespace = "com.bar.foo.flutter_project"'), true);
  });

  test('Android Java plugin sets explicit compatibility version', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--no-pub',
      '-t',
      'plugin',
      '--org',
      'com.bar.foo',
      '-a',
      'java',
      '--platforms=android',
      projectDir.path,
    ]);

    final File buildGradleFile = localFs.file('${projectDir.path}/android/build.gradle.kts');

    expect(buildGradleFile.existsSync(), true);

    final String buildGradleContent = await buildGradleFile.readAsString();

    expect(buildGradleContent.contains('sourceCompatibility = JavaVersion.VERSION_'), true);
    expect(buildGradleContent.contains('targetCompatibility = JavaVersion.VERSION_'), true);
  });

  test('Android Kotlin plugin sets explicit compatibility version', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--no-pub',
      '-t',
      'plugin',
      '--org',
      'com.bar.foo',
      '-a',
      'kotlin',
      '--platforms=android',
      projectDir.path,
    ]);

    final File buildGradleFile = localFs.file('${projectDir.path}/android/build.gradle.kts');

    expect(buildGradleFile.existsSync(), true);

    final String buildGradleContent = await buildGradleFile.readAsString();

    expect(buildGradleContent.contains('sourceCompatibility = JavaVersion.VERSION_'), true);
    expect(buildGradleContent.contains('targetCompatibility = JavaVersion.VERSION_'), true);
    // jvmTarget should be set to the same value.
    expect(
      buildGradleContent.contains('jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17'),
      true,
    );
  });

  test('Flutter module Android project contains namespace', () async {
    const moduleBuildGradleFilePath = '.android/build.gradle';
    const moduleAppBuildGradleFlePath = '.android/app/build.gradle';
    const moduleFlutterBuildGradleFilePath = '.android/Flutter/build.gradle';
    await _createProject(
      projectDir,
      <String>['--template=module', '--org', 'com.bar.foo'],
      <String>[
        moduleBuildGradleFilePath,
        moduleAppBuildGradleFlePath,
        moduleFlutterBuildGradleFilePath,
      ],
    );

    final String moduleBuildGradleFileContent = await localFs
        .file(localFs.path.join(projectDir.path, moduleBuildGradleFilePath))
        .readAsString();
    final String moduleAppBuildGradleFileContent = await localFs
        .file(localFs.path.join(projectDir.path, moduleAppBuildGradleFlePath))
        .readAsString();
    final String moduleFlutterBuildGradleFileContent = await localFs
        .file(localFs.path.join(projectDir.path, moduleFlutterBuildGradleFilePath))
        .readAsString();

    // Each build file should contain the expected namespace.
    const expectedNameSpace = 'namespace = "com.bar.foo.flutter_project"';
    expect(moduleBuildGradleFileContent.contains(expectedNameSpace), true);
    expect(moduleFlutterBuildGradleFileContent.contains(expectedNameSpace), true);
    const expectedHostNameSpace = 'namespace = "com.bar.foo.flutter_project.host"';
    expect(moduleAppBuildGradleFileContent.contains(expectedHostNameSpace), true);
  });

  test('Linux plugins handle partially camel-case project names correctly', () async {
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(isLinuxEnabled: true),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);

    const projectName = 'foo_BarBaz';
    final Directory projectDir = tempDir.childDirectory(projectName);
    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--platform=linux',
      '--skip-name-checks',
      projectDir.path,
    ]);
    final Directory platformDir = projectDir.childDirectory('linux');

    const classFilenameBase = 'foo_bar_baz_plugin';
    const headerName = '$classFilenameBase.h';
    final File headerFile = platformDir
        .childDirectory('include')
        .childDirectory(projectName)
        .childFile(headerName);
    final File implFile = platformDir.childFile('$classFilenameBase.cc');
    // Ensure that the files have the right names.
    expect(headerFile, exists);
    expect(implFile, exists);
    // Ensure that the include is correct.
    expect(implFile.readAsStringSync(), contains(headerName));
    // Ensure that the CMake file has the right target and source values.
    final String cmakeContents = platformDir.childFile('CMakeLists.txt').readAsStringSync();
    expect(cmakeContents, contains('"$classFilenameBase.cc"'));
    expect(cmakeContents, contains('set(PLUGIN_NAME "foo_BarBaz_plugin")'));
  });

  test('Windows plugins handle partially camel-case project names correctly', () async {
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(isWindowsEnabled: true),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);

    const projectName = 'foo_BarBaz';
    final Directory projectDir = tempDir.childDirectory(projectName);
    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--platform=windows',
      '--skip-name-checks',
      projectDir.path,
    ]);
    final Directory platformDir = projectDir.childDirectory('windows');

    const classFilenameBase = 'foo_bar_baz_plugin';
    const cApiHeaderName = '${classFilenameBase}_c_api.h';
    const pluginClassHeaderName = '$classFilenameBase.h';
    final File cApiHeaderFile = platformDir
        .childDirectory('include')
        .childDirectory(projectName)
        .childFile(cApiHeaderName);
    final File cApiImplFile = platformDir.childFile('${classFilenameBase}_c_api.cpp');
    final File pluginClassHeaderFile = platformDir.childFile(pluginClassHeaderName);
    final File pluginClassImplFile = platformDir.childFile('$classFilenameBase.cpp');
    // Ensure that the files have the right names.
    expect(cApiHeaderFile, exists);
    expect(cApiImplFile, exists);
    expect(pluginClassHeaderFile, exists);
    expect(pluginClassImplFile, exists);
    // Ensure that the includes are correct.
    expect(
      cApiImplFile.readAsLinesSync(),
      containsAllInOrder(<Matcher>[
        contains('#include "include/$projectName/$cApiHeaderName"'),
        contains('#include "$pluginClassHeaderName"'),
      ]),
    );
    expect(pluginClassImplFile.readAsLinesSync(), contains('#include "$pluginClassHeaderName"'));
    // Ensure that the plugin target name matches the post-processed version.
    // Ensure that the CMake file has the right target and source values.
    final String cmakeContents = platformDir.childFile('CMakeLists.txt').readAsStringSync();
    expect(cmakeContents, contains('"$classFilenameBase.cpp"'));
    expect(cmakeContents, contains('"$classFilenameBase.h"'));
    expect(cmakeContents, contains('"${classFilenameBase}_c_api.cpp"'));
    expect(cmakeContents, contains('"include/$projectName/${classFilenameBase}_c_api.h"'));
    expect(cmakeContents, contains('set(PLUGIN_NAME "foo_BarBaz_plugin")'));
  });

  test('Linux plugins handle project names ending in _plugin correctly', () async {
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(isLinuxEnabled: true),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);

    const projectName = 'foo_bar_plugin';
    final Directory projectDir = tempDir.childDirectory(projectName);
    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--platform=linux',
      projectDir.path,
    ]);
    final Directory platformDir = projectDir.childDirectory('linux');

    // If the project already ends in _plugin, it shouldn't be added again.
    const classFilenameBase = projectName;
    const headerName = '$classFilenameBase.h';
    final File headerFile = platformDir
        .childDirectory('include')
        .childDirectory(projectName)
        .childFile(headerName);
    final File implFile = platformDir.childFile('$classFilenameBase.cc');
    // Ensure that the files have the right names.
    expect(headerFile, exists);
    expect(implFile, exists);
    // Ensure that the include is correct.
    expect(implFile.readAsStringSync(), contains(headerName));
    // Ensure that the CMake file has the right target and source values.
    final String cmakeContents = platformDir.childFile('CMakeLists.txt').readAsStringSync();
    expect(cmakeContents, contains('"$classFilenameBase.cc"'));
    // The "_plugin_plugin" suffix is intentional; because the target names must
    // be unique across the ecosystem, no canonicalization can be done,
    // otherwise plugins called "foo_bar" and "foo_bar_plugin" would collide in
    // builds.
    expect(cmakeContents, contains('set(PLUGIN_NAME "foo_bar_plugin_plugin")'));
  });

  test('Windows plugins handle project names ending in _plugin correctly', () async {
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(isWindowsEnabled: true),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);

    const projectName = 'foo_bar_plugin';
    final Directory projectDir = tempDir.childDirectory(projectName);
    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--platform=windows',
      projectDir.path,
    ]);
    final Directory platformDir = projectDir.childDirectory('windows');

    // If the project already ends in _plugin, it shouldn't be added again.
    const classFilenameBase = projectName;
    const cApiHeaderName = '${classFilenameBase}_c_api.h';
    const pluginClassHeaderName = '$classFilenameBase.h';
    final File cApiHeaderFile = platformDir
        .childDirectory('include')
        .childDirectory(projectName)
        .childFile(cApiHeaderName);
    final File cApiImplFile = platformDir.childFile('${classFilenameBase}_c_api.cpp');
    final File pluginClassHeaderFile = platformDir.childFile(pluginClassHeaderName);
    final File pluginClassImplFile = platformDir.childFile('$classFilenameBase.cpp');
    // Ensure that the files have the right names.
    expect(cApiHeaderFile, exists);
    expect(cApiImplFile, exists);
    expect(pluginClassHeaderFile, exists);
    expect(pluginClassImplFile, exists);
    // Ensure that the includes are correct.
    expect(
      cApiImplFile.readAsLinesSync(),
      containsAllInOrder(<Matcher>[
        contains('#include "include/$projectName/$cApiHeaderName"'),
        contains('#include "$pluginClassHeaderName"'),
      ]),
    );
    expect(pluginClassImplFile.readAsLinesSync(), contains('#include "$pluginClassHeaderName"'));
    // Ensure that the CMake file has the right target and source values.
    final String cmakeContents = platformDir.childFile('CMakeLists.txt').readAsStringSync();
    expect(cmakeContents, contains('"$classFilenameBase.cpp"'));
    // The "_plugin_plugin" suffix is intentional; because the target names must
    // be unique across the ecosystem, no canonicalization can be done,
    // otherwise plugins called "foo_bar" and "foo_bar_plugin" would collide in
    // builds.
    expect(cmakeContents, contains('set(PLUGIN_NAME "foo_bar_plugin_plugin")'));
  });

  test('created plugin supports no platforms should print `no platforms` message', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>['create', '--no-pub', '--template=plugin', projectDir.path]);
    expect(logger.errorText, contains(_kNoPlatformsMessage));
    expect(
      logger.statusText,
      contains(
        'To add platforms, run `flutter create -t plugin --platforms <platforms> .` under ${localFs.path.normalize(localFs.path.relative(projectDir.path))},\n'
        'then update pigeon/messages.dart and pubspec.yaml to include the new platforms.',
      ),
    );
    expect(
      logger.statusText,
      contains('For more information, see https://flutter.dev/to/pubspec-plugin-platforms.'),
    );
  });

  test('created FFI plugin supports no platforms should print `no platforms` message', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>['create', '--no-pub', '--template=plugin_ffi', projectDir.path]);
    expect(logger.errorText, contains(_kNoPlatformsMessage));
    expect(
      logger.statusText,
      contains(
        'To add platforms, run `flutter create -t plugin_ffi --platforms <platforms> .` under ${localFs.path.normalize(localFs.path.relative(projectDir.path))},\n'
        'then update pubspec.yaml to include the new platforms.',
      ),
    );
    expect(
      logger.statusText,
      contains('For more information, see https://flutter.dev/to/pubspec-plugin-platforms.'),
    );
  });

  test('created plugin with no --platforms flag should not print `no platforms` message if the existing plugin supports a platform.', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin',
      '--platform=ios',
      projectDir.path,
    ]);
    await runner.run(<String>['create', '--no-pub', '--template=plugin', projectDir.path]);
    expect(logger.errorText, isNot(contains(_kNoPlatformsMessage)));
  });

  test(
    'should show warning when disabled platforms are selected while creating a plugin',
    () async {
      final CreateCommand command = createCreateCommand();
      final CommandRunner<void> runner = _createCommandRunner(command);

      await runner.run(<String>[
        'create',
        '--no-pub',
        '--template=plugin',
        '--platforms=android,ios,web,windows,macos,linux',
        projectDir.path,
      ]);
      await runner.run(<String>['create', '--no-pub', '--template=plugin', projectDir.path]);
      expect(logger.statusText, contains(_kDisabledPlatformRequestedMessage));
    },
  );

  test(
    "shouldn't show warning when only enabled platforms are selected while creating a plugin",
    () async {
      final CreateCommand command = createCreateCommand(
        featureFlags: TestFeatureFlags(isWindowsEnabled: true),
      );
      final CommandRunner<void> runner = _createCommandRunner(command);

      await runner.run(<String>[
        'create',
        '--no-pub',
        '--template=plugin',
        '--platforms=android,ios,windows',
        projectDir.path,
      ]);
      await runner.run(<String>['create', '--no-pub', '--template=plugin', projectDir.path]);
      expect(logger.statusText, isNot(contains(_kDisabledPlatformRequestedMessage)));
    },
  );

  test('should show warning when disabled platforms are selected while creating a app', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--no-pub',
      '--platforms=android,ios,web,windows,macos,linux',
      projectDir.path,
    ]);
    await runner.run(<String>['create', '--no-pub', projectDir.path]);
    expect(logger.statusText, contains(_kDisabledPlatformRequestedMessage));
  });

  test(
    "shouldn't show warning when only enabled platforms are selected while creating a app",
    () async {
      final CreateCommand command = createCreateCommand(
        featureFlags: TestFeatureFlags(
          isWindowsEnabled: true,
          isAndroidEnabled: false,
          isIOSEnabled: false,
        ),
      );
      final CommandRunner<void> runner = _createCommandRunner(command);

      await runner.run(<String>[
        'create',
        '--no-pub',
        '--template=plugin',
        '--platform=windows',
        projectDir.path,
      ]);
      await runner.run(<String>['create', '--no-pub', '--template=plugin', projectDir.path]);
      expect(logger.statusText, isNot(contains(_kDisabledPlatformRequestedMessage)));
    },
  );

  test('default project has analysis_options.yaml set up correctly', () async {
    await _createProject(projectDir, <String>[], <String>['analysis_options.yaml']);
    final String dataPath = localFs.path.join(
      getFlutterRoot(),
      'packages',
      'flutter_tools',
      'test',
      'commands.shard',
      'permeable',
      'data',
    );
    final File toAnalyze = await localFs
        .file(localFs.path.join(dataPath, 'to_analyze.dart.test'))
        .copy(localFs.path.join(projectDir.path, 'lib', 'to_analyze.dart'));
    final String relativePath = localFs.path.join('lib', 'to_analyze.dart');
    final expectedFailures = <String>[
      '$relativePath:11:7: use_key_in_widget_constructors',
      '$relativePath:20:3: prefer_const_constructors_in_immutables',
      '$relativePath:31:26: use_full_hex_values_for_flutter_colors',
    ];
    expect(expectedFailures.length, '// LINT:'.allMatches(toAnalyze.readAsStringSync()).length);
    await analyzeProject(projectDir.path, expectedFailures: expectedFailures);
  });

  test('analysis_options.yaml only excludes platforms that were generated', () async {
    await _createProject(
      projectDir,
      <String>['--no-pub', '--platforms', 'android,ios'],
      <String>['analysis_options.yaml'],
    );

    final String analysisOptions = projectDir.childFile('analysis_options.yaml').readAsStringSync();
    expect(analysisOptions, contains('- build/**'));
    expect(analysisOptions, contains('- android/**'));
    expect(analysisOptions, contains('- ios/**'));
    expect(analysisOptions, isNot(contains('- web/**')));
    expect(analysisOptions, isNot(contains('- windows/**')));
    expect(analysisOptions, isNot(contains('- macos/**')));
    expect(analysisOptions, isNot(contains('- linux/**')));
  });

  test('should escape ":" in project description', () async {
    await _createProject(
      projectDir,
      <String>['--no-pub', '--description', 'a: b'],
      <String>['pubspec.yaml'],
    );

    final String rawPubspec = await projectDir.childFile('pubspec.yaml').readAsString();
    final pubspec = Pubspec.parse(rawPubspec);
    expect(pubspec.description, 'a: b');
  });

  test('should use caret syntax in SDK version', () async {
    await _createProject(projectDir, <String>['--no-pub'], <String>['pubspec.yaml']);

    final String rawPubspec = await projectDir.childFile('pubspec.yaml').readAsString();
    final pubspec = Pubspec.parse(rawPubspec);

    expect(
      pubspec.environment['sdk'].toString(),
      startsWith('^'),
      reason: 'The caret syntax is recommended over the traditional syntax.',
    );
  });

  test('show an error message for removed --template=skeleton', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);
    await expectLater(
      runner.run(<String>['create', '--no-pub', '--template=skeleton', projectDir.path]),
      throwsToolExit(message: 'The template skeleton is no longer available'),
    );
  });

  test('create an FFI plugin with ios, then add macos', () async {
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(isMacOSEnabled: true),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);
    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin_ffi',
      '--platform=ios',
      projectDir.path,
    ]);
    expect(projectDir.childDirectory('src'), exists);
    expect(projectDir.childDirectory('ios'), exists);
    expect(projectDir.childDirectory('example').childDirectory('ios'), exists);
    validatePubspecForPlugin(
      projectDir: projectDir.absolute.path,
      expectedPlatforms: const <String>['ios'],
      ffiPlugin: true,
      unexpectedPlatforms: <String>['some_platform'],
    );

    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin_ffi',
      '--platform=macos',
      projectDir.path,
    ]);
    expect(projectDir.childDirectory('macos'), exists);
    expect(projectDir.childDirectory('example').childDirectory('macos'), exists);
    expect(projectDir.childDirectory('ios'), exists);
    expect(projectDir.childDirectory('example').childDirectory('ios'), exists);
  });

  for (final template in <String>['package_ffi', 'plugin_ffi']) {
    test('$template error android language', () async {
      final CreateCommand command = createCreateCommand(
        featureFlags: TestFeatureFlags(isNativeAssetsEnabled: true),
      );
      final CommandRunner<void> runner = _createCommandRunner(command);
      final args = <String>[
        'create',
        '--no-pub',
        '--template=$template',
        '-a',
        'kotlin',
        if (template == 'plugin_ffi') '--platforms=android',
        projectDir.path,
      ];

      await expectLater(
        runner.run(args),
        throwsToolExit(
          message:
              'The "android-language" option is not supported with the $template template: the language will always be C or C++.',
        ),
      );
    });
  }

  test('FFI plugins error web platform', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);
    final args = <String>[
      'create',
      '--no-pub',
      '--template=plugin_ffi',
      '--platforms=web',
      projectDir.path,
    ];

    await expectLater(
      runner.run(args),
      throwsToolExit(message: 'The web platform is not supported in plugin_ffi template.'),
    );
  });

  test('plugin_ffi template shows deprecation warning', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>[
      'create',
      '--no-pub',
      '--template=plugin_ffi',
      '--platforms=android',
      projectDir.path,
    ]);
    expect(logger.warningText, contains('The "plugin_ffi" template is deprecated'));
    expect(logger.warningText, contains('Use the "package_ffi" template instead.'));
    expect(
      logger.warningText,
      contains('https://docs.flutter.dev/platform-integration/bind-native-code'),
    );
  });

  test(
    'should show warning when disabled platforms are selected while creating an FFI plugin',
    () async {
      final CreateCommand command = createCreateCommand();
      final CommandRunner<void> runner = _createCommandRunner(command);

      await runner.run(<String>[
        'create',
        '--no-pub',
        '--template=plugin_ffi',
        '--platforms=android,ios,windows,macos,linux',
        projectDir.path,
      ]);
      await runner.run(<String>['create', '--no-pub', '--template=plugin_ffi', projectDir.path]);
      expect(logger.statusText, contains(_kDisabledPlatformRequestedMessage));
    },
  );

  test('should not show warning for incompatible Java/template Gradle versions when Java version not found', () async {
    // createCreateCommand defaults java to null.
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>['create', '--no-pub', '--platforms=android', projectDir.path]);

    expect(logger.warningText, isNot(contains(_kIncompatibleJavaVersionMessage)));
  });

  test('should return correct warning for incompatible Gradle versions', () async {
    const projectType = 'app';
    final String gradleConflict = getIncompatibleJavaGradleAgpMessageHeader(
      false,
      templateDefaultGradleVersion,
      templateAndroidGradlePluginVersion,
      projectType,
    );

    expect(
      gradleConflict,
      contains('''
The configured version of Java detected may conflict with the Gradle version in your new Flutter $projectType.

To keep the default Gradle version $templateDefaultGradleVersion, download a compatible Java version
'''),
    );
  });

  test('should return correct warning for incompatible AGP versions', () async {
    const projectType = 'app';
    final String agpConflict = getIncompatibleJavaGradleAgpMessageHeader(
      true,
      templateDefaultGradleVersion,
      templateAndroidGradlePluginVersion,
      projectType,
    );

    expect(
      agpConflict,
      contains('''
The configured version of Java detected may conflict with the Android Gradle Plugin (AGP) version in your new Flutter $projectType.

To keep the default AGP version $templateAndroidGradlePluginVersion, download a compatible Java version
'''),
    );
  });

  test('should not show warning for incompatible Java/template Gradle versions when created project type is irrelevant', () async {
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(
        isLinuxEnabled: true,
        isMacOSEnabled: true,
        isWindowsEnabled: true,
      ),
      // Too high a version for template Gradle versions.
      java: FakeJava(version: const software.Version.withText(1000, 0, 0, '1000.0.0')),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);

    // Test not creating a project for Android.
    await runner.run(<String>[
      'create',
      '--no-pub',
      '--platforms=ios,windows,macos,linux',
      projectDir.path,
    ]);
    tryToDelete(projectDir);
    // Test creating a package (Dart-only code).
    await runner.run(<String>['create', '--no-pub', '--template=package', projectDir.path]);
    tryToDelete(projectDir);
    // Test creating project types without configured Gradle versions.
    await runner.run(<String>['create', '--no-pub', '--template=plugin', projectDir.path]);
    tryToDelete(projectDir);
    await runner.run(<String>['create', '--no-pub', '--template=plugin_ffi', projectDir.path]);

    expect(
      logger.warningText,
      isNot(
        contains(
          getIncompatibleJavaGradleAgpMessageHeader(
            false,
            templateDefaultGradleVersion,
            templateAndroidGradlePluginVersion,
            'app',
          ),
        ),
      ),
    );
    expect(
      logger.warningText,
      isNot(
        contains(
          getIncompatibleJavaGradleAgpMessageHeader(
            false,
            templateDefaultGradleVersion,
            templateAndroidGradlePluginVersion,
            'package',
          ),
        ),
      ),
    );
    expect(
      logger.warningText,
      isNot(
        contains(
          getIncompatibleJavaGradleAgpMessageHeader(
            false,
            templateDefaultGradleVersion,
            templateAndroidGradlePluginVersion,
            'plugin',
          ),
        ),
      ),
    );
    expect(
      logger.warningText,
      isNot(
        contains(
          getIncompatibleJavaGradleAgpMessageHeader(
            false,
            templateDefaultGradleVersion,
            templateAndroidGradlePluginVersion,
            'pluginFfi',
          ),
        ),
      ),
    );
  });

  test('should not show warning for incompatible Java/template AGP versions when project type unrelated', () async {
    final CreateCommand command = createCreateCommand(
      featureFlags: TestFeatureFlags(
        isLinuxEnabled: true,
        isMacOSEnabled: true,
        isWindowsEnabled: true,
      ),
      // Too low a version for template AGP versions.
      java: FakeJava(version: const software.Version.withText(0, 0, 0, '0.0.0')),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);

    // Test not creating a project for Android.
    await runner.run(<String>[
      'create',
      '--no-pub',
      '--platforms=ios,windows,macos,linux',
      projectDir.path,
    ]);
    tryToDelete(projectDir);
    // Test creating a package (Dart-only code).
    await runner.run(<String>['create', '--no-pub', '--template=package', projectDir.path]);

    expect(
      logger.warningText,
      isNot(
        contains(
          getIncompatibleJavaGradleAgpMessageHeader(
            false,
            templateDefaultGradleVersion,
            templateAndroidGradlePluginVersion,
            'app',
          ),
        ),
      ),
    );
    expect(
      logger.warningText,
      isNot(
        contains(
          getIncompatibleJavaGradleAgpMessageHeader(
            false,
            templateDefaultGradleVersion,
            templateAndroidGradlePluginVersion,
            'package',
          ),
        ),
      ),
    );
  });

  test('should show warning for incompatible Java/template Gradle versions when Java version is too high', () async {
    final CreateCommand command = createCreateCommand(
      // Too high a version for template Gradle versions.
      java: FakeJava(version: const software.Version.withText(500, 0, 0, '500.0.0')),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);
    final relevantProjectTypes = <FlutterTemplateType>[
      FlutterTemplateType.app,
      FlutterTemplateType.module,
    ];

    for (final projectType in relevantProjectTypes) {
      final String relevantAgpVersion = projectType == FlutterTemplateType.module
          ? _kIncompatibleAgpVersionForModule
          : templateAndroidGradlePluginVersion;
      final String expectedGradleMessage = getIncompatibleJavaGradleAgpMessageHeader(
        false,
        templateDefaultGradleVersion,
        relevantAgpVersion,
        projectType.cliName,
      );
      final String unexpectedAgpMessage = getIncompatibleJavaGradleAgpMessageHeader(
        true,
        templateDefaultGradleVersion,
        relevantAgpVersion,
        projectType.cliName,
      );

      await runner.run(<String>[
        'create',
        '--no-pub',
        '--template=${projectType.cliName}',
        if (projectType != FlutterTemplateType.module) '--platforms=android',
        projectDir.path,
      ]);

      // Check components of expected header warning message are printed.
      expect(logger.warningText, contains(expectedGradleMessage));
      expect(logger.warningText, isNot(contains(unexpectedAgpMessage)));
      expect(
        logger.warningText,
        contains('./gradlew wrapper --gradle-version=<COMPATIBLE_GRADLE_VERSION>'),
      );
      expect(
        logger.warningText,
        contains('https://docs.gradle.org/current/userguide/compatibility.html#java'),
      );

      // Check expected file for updating Gradle version is present.
      if (projectType == FlutterTemplateType.app) {
        expect(
          logger.warningText,
          contains(
            localFs.path.join(projectDir.path, 'android/gradle/wrapper/gradle-wrapper.properties'),
          ),
        );
      } else {
        // Project type is module.
        expect(
          logger.warningText,
          contains(
            localFs.path.join(projectDir.path, '.android/gradle/wrapper/gradle-wrapper.properties'),
          ),
        );
      }

      // Cleanup to reuse projectDir and logger checks.
      tryToDelete(projectDir);
      logger.clear();
    }
  });

  test('should show warning for incompatible Java/template Gradle versions when Java version is too high', () async {
    final CreateCommand command = createCreateCommand(
      // Too low a version for template Gradle versions.
      java: FakeJava(version: const software.Version.withText(1, 8, 0, '1.8.0')),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);
    final relevantProjectTypes = <FlutterTemplateType>[
      FlutterTemplateType.app,
      FlutterTemplateType.module,
    ];

    for (final projectType in relevantProjectTypes) {
      final String relevantAgpVersion = projectType == FlutterTemplateType.module
          ? _kIncompatibleAgpVersionForModule
          : templateAndroidGradlePluginVersion;
      final String expectedGradleMessage = getIncompatibleJavaGradleAgpMessageHeader(
        false,
        templateDefaultGradleVersion,
        relevantAgpVersion,
        projectType.cliName,
      );
      final String unexpectedAgpMessage = getIncompatibleJavaGradleAgpMessageHeader(
        true,
        templateDefaultGradleVersion,
        relevantAgpVersion,
        projectType.cliName,
      );

      await runner.run(<String>[
        'create',
        '--no-pub',
        '--template=${projectType.cliName}',
        if (projectType != FlutterTemplateType.module) '--platforms=android',
        projectDir.path,
      ]);

      // Check components of expected header warning message are printed.
      expect(logger.warningText, contains(expectedGradleMessage));
      expect(logger.warningText, isNot(contains(unexpectedAgpMessage)));
      expect(
        logger.warningText,
        contains('./gradlew wrapper --gradle-version=<COMPATIBLE_GRADLE_VERSION>'),
      );
      expect(
        logger.warningText,
        contains('https://docs.gradle.org/current/userguide/compatibility.html#java'),
      );

      // Check expected file for updating Gradle version is present.
      if (projectType == FlutterTemplateType.app) {
        expect(
          logger.warningText,
          contains(
            localFs.path.join(projectDir.path, 'android/gradle/wrapper/gradle-wrapper.properties'),
          ),
        );
      } else {
        // Project type is module.
        expect(
          logger.warningText,
          contains(
            localFs.path.join(projectDir.path, '.android/gradle/wrapper/gradle-wrapper.properties'),
          ),
        );
      }

      // Cleanup to reuse projectDir and logger checks.
      tryToDelete(projectDir);
      logger.clear();
    }
  });

  // The Java versions configured in the following tests will need updates as more Java versions are supported by AGP/Gradle:

  test(
    'should not show warning for incompatible Java/template AGP/Gradle versions when not detected',
    () async {
      final CreateCommand command = createCreateCommand(
        // Middle compatible Java version with current template AGP/Gradle versions.
        java: FakeJava(version: const software.Version.withText(20, 0, 0, '20.0.0')),
      );
      final CommandRunner<void> runner = _createCommandRunner(command);
      final relevantProjectTypes = <FlutterTemplateType>[
        FlutterTemplateType.app,
        FlutterTemplateType.pluginFfi,
        FlutterTemplateType.module,
        FlutterTemplateType.plugin,
      ];

      for (final projectType in relevantProjectTypes) {
        final String relevantAgpVersion = projectType == FlutterTemplateType.module
            ? _kIncompatibleAgpVersionForModule
            : templateAndroidGradlePluginVersion;
        final String unexpectedIncompatibleAgpMessage = getIncompatibleJavaGradleAgpMessageHeader(
          true,
          templateDefaultGradleVersion,
          relevantAgpVersion,
          projectType.cliName,
        );
        final String unexpectedIncompatibleGradleMessage =
            getIncompatibleJavaGradleAgpMessageHeader(
              false,
              templateDefaultGradleVersion,
              relevantAgpVersion,
              projectType.cliName,
            );

        await runner.run(<String>[
          'create',
          '--no-pub',
          '--template=${projectType.cliName}',
          if (projectType != FlutterTemplateType.module) '--platforms=android',
          projectDir.path,
        ]);

        // We do not expect warnings for incompatible Java/template AGP versions if they are in fact, compatible.
        expect(logger.warningText, isNot(contains(unexpectedIncompatibleAgpMessage)));
        expect(logger.warningText, isNot(contains(unexpectedIncompatibleGradleMessage)));

        // Cleanup to reuse projectDir and logger checks.
        tryToDelete(projectDir);
        logger.clear();
      }
    },
  );

  test('should not show warning for incompatible Java/template AGP/Gradle versions when not detected -- maximum compatible Java version', () async {
    final CreateCommand command = createCreateCommand(
      // Maximum compatible Java version with current template AGP/Gradle versions.
      java: FakeJava(version: const software.Version.withText(17, 0, 0, '22.0.0')),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);
    final relevantProjectTypes = <FlutterTemplateType>[
      FlutterTemplateType.app,
      FlutterTemplateType.pluginFfi,
      FlutterTemplateType.module,
      FlutterTemplateType.plugin,
    ];

    for (final projectType in relevantProjectTypes) {
      final String relevantAgpVersion = projectType == FlutterTemplateType.module
          ? _kIncompatibleAgpVersionForModule
          : templateAndroidGradlePluginVersion;
      final String unexpectedIncompatibleAgpMessage = getIncompatibleJavaGradleAgpMessageHeader(
        true,
        templateDefaultGradleVersion,
        relevantAgpVersion,
        projectType.cliName,
      );
      final String unexpectedIncompatibleGradleMessage = getIncompatibleJavaGradleAgpMessageHeader(
        false,
        templateDefaultGradleVersion,
        relevantAgpVersion,
        projectType.cliName,
      );

      await runner.run(<String>[
        'create',
        '--no-pub',
        '--template=${projectType.cliName}',
        if (projectType != FlutterTemplateType.module) '--platforms=android',
        projectDir.path,
      ]);

      // We do not expect warnings for incompatible Java/template AGP versions if they are in fact, compatible.
      expect(logger.warningText, isNot(contains(unexpectedIncompatibleAgpMessage)));
      expect(logger.warningText, isNot(contains(unexpectedIncompatibleGradleMessage)));

      // Cleanup to reuse projectDir and logger checks.
      tryToDelete(projectDir);
      logger.clear();
    }
  });

  test('should not show warning for incompatible Java/template AGP/Gradle versions when not detected -- minimum compatible Java version', () async {
    final CreateCommand command = createCreateCommand(
      // Minimum compatible Java version with current template AGP/Gradle versions.
      java: FakeJava(version: const software.Version.withText(17, 0, 0, '17.0.0')),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);
    final relevantProjectTypes = <FlutterTemplateType>[
      FlutterTemplateType.app,
      FlutterTemplateType.pluginFfi,
      FlutterTemplateType.module,
      FlutterTemplateType.plugin,
    ];

    for (final projectType in relevantProjectTypes) {
      final String relevantAgpVersion = projectType == FlutterTemplateType.module
          ? _kIncompatibleAgpVersionForModule
          : templateAndroidGradlePluginVersion;
      final String unexpectedIncompatibleAgpMessage = getIncompatibleJavaGradleAgpMessageHeader(
        true,
        templateDefaultGradleVersion,
        relevantAgpVersion,
        projectType.cliName,
      );
      final String unexpectedIncompatibleGradleMessage = getIncompatibleJavaGradleAgpMessageHeader(
        false,
        templateDefaultGradleVersion,
        relevantAgpVersion,
        projectType.cliName,
      );

      await runner.run(<String>[
        'create',
        '--no-pub',
        '--template=${projectType.cliName}',
        if (projectType != FlutterTemplateType.module) '--platforms=android',
        projectDir.path,
      ]);

      // We do not expect warnings for incompatible Java/template AGP versions if they are in fact, compatible.
      expect(logger.warningText, isNot(contains(unexpectedIncompatibleAgpMessage)));
      expect(logger.warningText, isNot(contains(unexpectedIncompatibleGradleMessage)));

      // Cleanup to reuse projectDir and logger checks.
      tryToDelete(projectDir);
      logger.clear();
    }
  });

  test('Does not double quote description in index.html on web', () async {
    await _createProject(
      projectDir,
      <String>['--no-pub', '--platforms=web'],
      <String>['pubspec.yaml', 'web/index.html'],
      featureFlags: TestFeatureFlags(isWebEnabled: true),
    );

    final String rawIndexHtml = await projectDir
        .childDirectory('web')
        .childFile('index.html')
        .readAsString();
    const expectedDescription = '<meta name="description" content="A new Flutter project.">';

    expect(rawIndexHtml.contains(expectedDescription), isTrue);
  });

  test('Does not double quote description in manifest.json on web', () async {
    await _createProject(
      projectDir,
      <String>['--no-pub', '--platforms=web'],
      <String>['pubspec.yaml', 'web/manifest.json'],
      featureFlags: TestFeatureFlags(isWebEnabled: true),
    );

    final String rawManifestJson = await projectDir
        .childDirectory('web')
        .childFile('manifest.json')
        .readAsString();
    const expectedDescription = '"description": "A new Flutter project."';

    expect(rawManifestJson.contains(expectedDescription), isTrue);
  });

  test('flutter create should tool exit if the template manifest cannot be read', () async {
    final fs = MemoryFileSystem.test(
      opHandle: (String context, FileSystemOp operation) {
        if (operation == FileSystemOp.read && context.contains('template_manifest.json')) {
          throw io.PathNotFoundException(context, const OSError(), 'Cannot open file');
        }
      },
    );
    fs
        .file(
          fs.path.join(
            getFlutterRoot(),
            'packages',
            'flutter_tools',
            'templates',
            'template_manifest.json',
          ),
        )
        .createSync(recursive: true);

    final CreateCommand command = createCreateCommand(
      toolContext: _createToolContext(fs: fs, processManager: fakeProcessManager),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);

    await expectLater(
      runner.run(<String>[
        'create',
        '--no-pub',
        '--template=plugin',
        '--project-name=test',
        'dev/test',
      ]),
      throwsToolExit(message: 'Unable to read the template manifest at path'),
    );
  });

  test('flutter create should show the incompatible java AGP message', () async {
    final CreateCommand command = createCreateCommand(
      // Too high a version for template Gradle versions.
      java: FakeJava(version: const software.Version.withText(500, 0, 0, '500.0.0')),
    );
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>['create', '--no-pub', '--platforms=android', projectDir.path]);

    final String expectedMessage = getIncompatibleJavaGradleAgpMessageHeader(
      false,
      templateDefaultGradleVersion,
      templateAndroidGradlePluginVersion,
      'app',
    );

    expect(logger.warningText, contains(expectedMessage));
  });

  test('flutter create --help hides --sample', () async {
    final CreateCommand command = createCreateCommand();
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>['create', '--help']);
    expect(logger.statusText, isNot(contains('--sample')));
  });

  test('flutter create --verbose --help shows --sample', () async {
    // Because this is an instrumented TestCommandRunner, verboseHelp is not
    // automatically populated like it would be for the main executable.
    final CreateCommand command = createCreateCommand(verboseHelp: true);
    final CommandRunner<void> runner = _createCommandRunner(command);

    await runner.run(<String>['create', '--verbose', '--help']);
    expect(logger.statusText, contains('--sample'));
  });

  test('suggests cd ... after creating a directory', () async {
    final CommandRunner<void> runner = _createCommandRunner(createCreateCommand());
    await runner.run(['create', '--no-pub', projectDir.path]);
    final cdLine = RegExp(r'^  \$ cd .*flutter_project$', multiLine: true);
    expect(cdLine.hasMatch(logger.statusText), isTrue);
  });

  test('omits suggesting cd ... if flutter create . was run', () async {
    final Directory tmp = localFs.systemTempDirectory.createTempSync('flutter_create_dot.');
    addTearDown(() => tryToDelete(tmp));
    final Directory out = tmp.childDirectory('project')..createSync(recursive: true);

    // This is messier than the above test because:
    // 1. We can't create into the flutter root (prohibited, for good reason)
    // 2. We want to pretend we're creating into a relative (not absolute) path
    // 3. It's non-trivial to use MemoryFileSystem.test(), we need real template files
    await io.IOOverrides.runZoned<Future<void>>(() async {
      final CommandRunner<void> runner = _createCommandRunner(createCreateCommand());
      await runner.run(<String>['create', '--no-pub', '.']);
    }, getCurrentDirectory: () => out);
    expect(logger.statusText, isNot(contains(r'  $ cd')));
  });

  test('default project locks known dependencies to known versions with pubspec.lock', () async {
    await _createProject(projectDir, <String>['--no-pub'], <String>['pubspec.lock']);

    final projectPubspecLock =
        jsonDecode(await projectDir.childFile('pubspec.lock').readAsString()) as Map;
    final projectPackages = projectPubspecLock['packages'] as Map;
    expect(projectPackages, isNotEmpty);

    final flutterPubspecLock = loadYaml(
      localFs.file(localFs.path.join(getFlutterRoot(), 'pubspec.lock')).readAsStringSync(),
    ) as YamlMap;
    final flutterPackages = flutterPubspecLock['packages'] as YamlMap;
    for (final MapEntry(:key, :value) in projectPackages.entries) {
      expect(flutterPackages[key], value);
    }
  });

  test('generated pubspec uses default build number (+1) for empty app', () async {
    await projectDir.create(recursive: true);

    await _createProject(
      projectDir,
      <String>['--no-pub', '--template=app', '--empty'],
      <String>['lib/main.dart', 'pubspec.yaml'],
    );

    final String pubspec = await projectDir.childFile('pubspec.yaml').readAsString();
    expect(pubspec, contains(RegExp(r'^version:\s*0\.1\.0\+1\s*$', multiLine: true)));
  });
}

Future<void> _createProject(
  Directory dir,
  List<String> createArgs,
  List<String> expectedPaths, {
  Analytics? analytics,
  List<String> expectedGitignoreLines = const <String>[],
  FeatureFlags? featureFlags,
  HttpClientFactory? httpClientFactory,
  Platform? platform,
  List<String> unexpectedPaths = const <String>[],
}) async {
  final CreateCommand command = createCreateCommand(
    analytics: analytics,
    featureFlags: featureFlags,
    httpClientFactory: httpClientFactory,
    toolContext: _createToolContext(platform: platform),
  );
  final CommandRunner<void> runner = _createCommandRunner(command, analytics: analytics);
  await runner.run(<String>['create', ...createArgs, dir.path]);

  bool pathExists(String path) {
    final String fullPath = localFs.path.join(dir.path, path);
    return localFs.typeSync(fullPath) != FileSystemEntityType.notFound;
  }

  final pathFailures = <String>[
    for (final String path in expectedPaths)
      if (!pathExists(path)) 'Path "$path" does not exist.',
    for (final String path in unexpectedPaths)
      if (pathExists(path)) 'Path "$path" exists when it shouldn\'t.',
  ];
  expect(pathFailures, isEmpty, reason: pathFailures.join('\n'));

  final String gitignorePath = localFs.path.join(dir.path, '.gitignore');
  final List<String> gitignore = localFs.file(gitignorePath).readAsLinesSync();

  final gitignoreFailures = <String>[
    for (final String line in expectedGitignoreLines)
      if (!gitignore.contains(line)) 'Expected .gitignore to contain "$line".',
  ];
  expect(gitignoreFailures, isEmpty, reason: gitignoreFailures.join('\n'));
}

Future<void> _createAndAnalyzeProject(
  Directory dir,
  List<String> createArgs,
  List<String> expectedPaths, {
  Analytics? analytics,
  List<String> expectedGitignoreLines = const <String>[],
  FeatureFlags? featureFlags,
  HttpClientFactory? httpClientFactory,
  Platform? platform,
  List<String> unexpectedPaths = const <String>[],
}) async {
  await _createProject(
    dir,
    createArgs,
    expectedPaths,
    analytics: analytics,
    expectedGitignoreLines: expectedGitignoreLines,
    featureFlags: featureFlags,
    httpClientFactory: httpClientFactory,
    platform: platform,
    unexpectedPaths: unexpectedPaths,
  );
  await analyzeProject(dir.path);
}

Future<void> _getPackages(Directory workingDir) async {
  final CachedArtifacts artifacts = _createLocalArtifacts();
  final String flutterToolsSnapshotPath = localFs.path.absolute(
    localFs.path.join('..', '..', 'bin', 'cache', 'flutter_tools.snapshot'),
  );

  // While flutter test does get packages, it doesn't write version
  // files anymore.
  await Process.run(artifacts.getArtifactPath(Artifact.engineDartBinary), <String>[
    flutterToolsSnapshotPath,
    'packages',
    'get',
  ], workingDirectory: workingDir.path);
}

Future<void> _runFlutterTest(Directory workingDir, {String? target}) async {
  final CachedArtifacts artifacts = _createLocalArtifacts();
  final String flutterToolsSnapshotPath = localFs.path.absolute(
    localFs.path.join('..', '..', 'bin', 'cache', 'flutter_tools.snapshot'),
  );

  await _getPackages(workingDir);

  final args = <String>[flutterToolsSnapshotPath, 'test', '--no-color', ?target];

  final ProcessResult exec = await Process.run(
    artifacts.getArtifactPath(Artifact.engineDartBinary),
    args,
    workingDirectory: workingDir.path,
  );
  printOnFailure('Output of running flutter test:');
  printOnFailure(exec.stdout.toString());
  printOnFailure(exec.stderr.toString());
  expect(exec.exitCode, 0);
}

String _removeIosEphemeralLine(String pubspecContent) {
  final List<String> lines = LineSplitter.split(pubspecContent).toList();
  expect(lines.remove('    iosEphemeral: false'), isTrue);
  return '${lines.join('\n')}\n';
}

String _getStringValueFromPlist({required File plistFile, String? key}) {
  final List<String> plist = plistFile.readAsLinesSync().map((String line) => line.trim()).toList();
  final int keyIndex = plist.indexOf('<key>$key</key>');
  assert(keyIndex > 0);
  return plist[keyIndex + 1].replaceAll('<string>', '').replaceAll('</string>', '');
}

bool _getBooleanValueFromPlist({required File plistFile, String? key}) {
  final List<String> plist = plistFile.readAsLinesSync().map((String line) => line.trim()).toList();
  final int keyIndex = plist.indexOf('<key>$key</key>');
  assert(keyIndex > 0);
  return plist[keyIndex + 1].replaceAll('<', '').replaceAll('/>', '') == 'true';
}

CommandRunner<void> _createCommandRunner(CreateCommand command, {Analytics? analytics}) {
  return TestFlutterCommandRunner(
    context: TestFlutterCommandRunnerContext.from(command.context, analytics: analytics),
  )..addCommand(command);
}

CreateCommand createCreateCommand({
  Analytics? analytics,
  AndroidContext? androidContext,
  AppleContext? appleContext,
  FeatureFlags? featureFlags,
  HttpClientFactory? httpClientFactory,
  Java? java,
  Net? net,
  Pub? pub,
  TemplateRenderer? templateRenderer,
  ToolContext? toolContext,
  bool verboseHelp = false,
}) {
  final ToolContext resolvedToolContext = toolContext ?? _createToolContext();
  final FeatureFlags resolvedFeatureFlags = featureFlags ?? TestFeatureFlags();
  final ToolContext(:Cache cache, :Logger logger, :OperatingSystemUtils os, :Platform platform) =
      resolvedToolContext;
  final CocoaPods resolvedCocoaPods =
      appleContext?.cocoaPods ??
      CocoaPods(
        analytics: const NoOpAnalytics(),
        toolContext: resolvedToolContext,
        xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
      );
  final GradleUtils resolvedGradleUtils =
      androidContext?.gradleUtils ??
      GradleUtils(cache: cache, logger: logger, operatingSystemUtils: os, platform: platform);
  final PlistParser resolvedPlistParser = appleContext?.plistParser ?? FakePlistParser();
  final resolvedTemplateLocator = TemplateLocator(flutterRoot: cache.flutterRoot);
  final TemplateRenderer resolvedTemplateRenderer =
      templateRenderer ?? const MustacheTemplateRenderer();
  final Pub resolvedPub =
      pub ?? Pub(featureFlags: resolvedFeatureFlags, toolContext: resolvedToolContext);
  return CreateCommand(
    context: TestCreateCommandContext(
      analytics: analytics,
      cocoaPods: resolvedCocoaPods,
      featureFlags: resolvedFeatureFlags,
      gradleUtils: resolvedGradleUtils,
      java: java ?? androidContext?.java,
      plistParser: resolvedPlistParser,
      pub: resolvedPub,
      templateLocator: resolvedTemplateLocator,
      templateRenderer: resolvedTemplateRenderer,
      toolContext: resolvedToolContext,
    ),
    net: net ?? Net(httpClientFactory: httpClientFactory, logger: logger, platform: platform),
    verboseHelp: verboseHelp,
  );
}
