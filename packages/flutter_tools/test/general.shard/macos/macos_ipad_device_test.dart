// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';

import 'package:async/async.dart';
import 'package:fake_async/fake_async.dart';
import 'package:file/memory.dart';
import 'package:file_testing/file_testing.dart';
import 'package:flutter_tools/src/application_package.dart';
import 'package:flutter_tools/src/base/bot_detector.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/template.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/context/apple_context.dart';
import 'package:flutter_tools/src/context/tool_context.dart';
import 'package:flutter_tools/src/desktop_device.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/ios/application_package.dart';
import 'package:flutter_tools/src/ios/ios_workflow.dart';
import 'package:flutter_tools/src/ios/plist_parser.dart';
import 'package:flutter_tools/src/ios/xcodeproj.dart';
import 'package:flutter_tools/src/macos/macos_ipad_device.dart';
import 'package:flutter_tools/src/macos/xcode.dart';
import 'package:flutter_tools/src/mdns_discovery.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:meta/meta.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../src/common.dart';
import '../../src/fake_build_command.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart' hide FakeProcess;
import '../../src/package_config.dart';

void main() {
  group('MacOSDesignedForIPadDevices', () {
    test('does not support non-macOS platforms', () async {
      final discoverer = MacOSDesignedForIPadDevices(
        context: _TestMacOSDesignedForIPadDevicesContext(
          platform: FakePlatform(operatingSystem: 'windows'),
        ),
      );

      expect(discoverer.supportsPlatform, isFalse);
    });

    test('no device on x86', () async {
      final discoverer = MacOSDesignedForIPadDevices(
        context: _TestMacOSDesignedForIPadDevicesContext(
          os: FakeOperatingSystemUtils(hostPlatform: HostPlatform.darwin_x64),
        ),
      );
      expect(discoverer.supportsPlatform, isTrue);

      final List<Device> devices = await discoverer.devices();
      expect(devices, isEmpty);
    });

    test('no device when iOS development is unavailable', () async {
      final discoverer = MacOSDesignedForIPadDevices(
        context: _TestMacOSDesignedForIPadDevicesContext(
          iosWorkflow: FakeIOSWorkflow(canLaunchDevices: false),
        ),
      );
      expect(discoverer.supportsPlatform, isTrue);

      final List<Device> devices = await discoverer.devices();
      expect(devices, isEmpty);
    });

    test('device discovery on arm', () async {
      final discoverer = MacOSDesignedForIPadDevices(
        context: _TestMacOSDesignedForIPadDevicesContext(),
      );
      expect(discoverer.supportsPlatform, isTrue);

      List<Device> devices = await discoverer.devices();
      expect(devices, hasLength(1));

      final Device device = devices.single;
      expect(device, isA<MacOSDesignedForIPadDevice>());
      expect(device.id, 'mac-designed-for-ipad');

      // Timeout ignored.
      devices = await discoverer.discoverDevices(timeout: const Duration(seconds: 10));
      expect(devices, hasLength(1));
    });
  });

  test('MacOSDesignedForIPadDevice properties', () async {
    final device = MacOSDesignedForIPadDevice(context: _TestMacOSDesignedForIPadDevicesContext());
    expect(device.id, 'mac-designed-for-ipad');
    expect(await device.isLocalEmulator, isFalse);
    expect(device.name, 'Mac Designed for iPad');
    expect(device.portForwarder, isNot(isNull));
    expect(await device.targetPlatform, TargetPlatform.ios);
    expect(device.platformType, PlatformType.ios);
    expect(device.category, Category.desktop);

    expect(await device.installApp(FakeApplicationPackage()), isTrue);
    expect(await device.isAppInstalled(FakeApplicationPackage()), isTrue);
    expect(await device.isLatestBuildInstalled(FakeApplicationPackage()), isTrue);
    expect(await device.uninstallApp(FakeApplicationPackage()), isTrue);

    expect(await device.isSupported(), isTrue);
    expect(device.getLogReader(), isA<DesktopLogReader>());

    expect(await device.stopApp(FakeIOSApp()), isTrue);
    expect(device.executablePathForDevice(FakeIOSApp(), BuildInfo.debug), null);
    // The app is sandboxed, so files have to be written by the app itself.
    expect(device.createDevFSWriter(FakeIOSApp(), null), isNull);
  });

  test('MacOSDesignedForIPadDevice is not included in all devices', () async {
    final device = MacOSDesignedForIPadDevice(context: _TestMacOSDesignedForIPadDevicesContext());
    final filter = DeviceDiscoverySupportFilter.excludeDevicesUnsupportedByFlutterOrProjectOrAll(
      flutterProject: null,
    );

    expect(await filter.isDeviceSupportedForProject(device), isTrue);
    expect(await filter.isDeviceSupportedForAll(device), isFalse);
  });

  group('MacOSDesignedForIPadDevice.buildForDevice', () {
    for (final (bool supportsMac, String error) in <(bool, String)>[
      (true, 'Could not build the application for Mac Designed for iPad.'),
      (false, 'SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD is NO'),
    ]) {
      test('builds for the Designed for iPad destination (supported: $supportsMac)', () async {
        final FileSystem fileSystem = MemoryFileSystem.test();
        fileSystem.file('pubspec.yaml').writeAsStringSync('name: my_app\n');
        writePackageConfigFiles(directory: fileSystem.currentDirectory, mainLibName: 'my_app');
        fileSystem.directory('ios/Runner.xcworkspace').createSync(recursive: true);
        fileSystem.file('ios/Runner.xcodeproj/project.pbxproj').createSync(recursive: true);
        fileSystem.file('ios/Runner/Info.plist')
          ..createSync(recursive: true)
          ..writeAsStringSync('UIApplicationSceneManifest');
        fileSystem.file('ios/Runner.xcodeproj/xcshareddata/xcschemes/Runner.xcscheme')
          ..createSync(recursive: true)
          ..writeAsStringSync('<Scheme><LaunchAction></LaunchAction></Scheme>');
        final processManager = FakeProcessManager.list(<FakeCommand>[
          const FakeCommand(
            command: <String>[
              'xcrun',
              'xcodebuild',
              '-configuration',
              'Release',
              '-quiet',
              '-allowProvisioningUpdates',
              '-allowProvisioningDeviceRegistration',
              '-workspace',
              'Runner.xcworkspace',
              '-scheme',
              'Runner',
              'BUILD_DIR=/build/ios',
              '-destination',
              'platform=macOS,arch=arm64,variant=Designed for iPad',
              'ONLY_ACTIVE_ARCH=YES',
              'ARCHS=arm64',
              '-resultBundlePath',
              '/.tmp_rand0/flutter_ios_build_temp_dirrand0/temporary_xcresult_bundle',
              '-resultBundleVersion',
              '3',
              'FLUTTER_SUPPRESS_ANALYTICS=true',
              'COMPILER_INDEX_STORE_ENABLE=NO',
            ],
            exitCode: 1,
          ),
        ]);
        final device = MacOSDesignedForIPadDevice(
          context: _TestMacOSDesignedForIPadDevicesContext(
            fs: fileSystem,
            processManager: processManager,
            supportsMac: supportsMac,
          ),
        );

        await expectLater(
          device.buildForDevice(buildInfo: BuildInfo.release),
          throwsToolExit(message: error),
        );

        expect(processManager, hasNoRemainingExpectations);
      });
    }

    test('fails if there is no iOS app', () async {
      final device = MacOSDesignedForIPadDevice(context: _TestMacOSDesignedForIPadDevicesContext());

      await expectLater(
        device.buildForDevice(buildInfo: BuildInfo.debug),
        throwsToolExit(message: 'Could not find an iOS app to build for Mac Designed for iPad.'),
      );
    });
  });

  group('MacOSDesignedForIPadDevice.startApp', () {
    late MemoryFileSystem fileSystem;
    late BufferLogger logger;
    late FakeProcessManager processManager;
    late MacOSDesignedForIPadDevice device;
    late PrebuiltIOSApp app;

    setUp(() {
      fileSystem = MemoryFileSystem.test();
      logger = BufferLogger.test();
      processManager = FakeProcessManager.empty();
      device = MacOSDesignedForIPadDevice(
        context: _TestMacOSDesignedForIPadDevicesContext(
          fs: fileSystem,
          logger: logger,
          processManager: processManager,
          plistParser: FakePlistParser(<String, Object>{
            'CFBundleIdentifier': 'com.example.app',
            'CFBundleExecutable': 'Runner',
          }),
        ),
      );
      final Directory bundle = fileSystem.directory('/out/Runner.app')..createSync(recursive: true);
      app = PrebuiltIOSApp(
        projectBundleId: 'com.example.app',
        uncompressedBundle: bundle,
        applicationPackage: bundle,
      );
    });

    // This does not use a fake clock, because VM service discovery awaits futures of the root zone.
    // Nothing in this test waits for time to pass.
    test('launches a debug app under a debugger and finds the Dart VM service', () async {
      final log = FakeProcess(
        stdout: utf8.encode(
          'Filtering the log data using "..."\n'
          // Another instance of the app, for example in a simulator.
          '{"processID":1,"eventMessage":"flutter: The Dart VM service is listening on http://127.0.0.1:1/"}\n'
          'not json\n'
          '{"processID":42,"eventMessage":"flutter: The Dart VM service is listening on http:\\/\\/127.0.0.1:55\\/abc=\\/"}\n',
        ),
      );
      processManager.addCommands(<FakeCommand>[
        _findProcess(),
        _wrap,
        FakeCommand(command: _logCommand, process: log),
        const FakeCommand(
          command: <String>[
            'xcrun',
            'lldb',
            '--no-lldbinit',
            '--batch',
            '--one-line',
            'process attach --name "Runner" --waitfor',
            '--one-line',
            'detach',
          ],
          stdout:
              '(lldb) process attach --name "Runner" --waitfor\n'
              'Process 42 stopped\n(lldb) detach\n',
        ),
        FakeCommand(
          command: const <String>[
            'open',
            '--new',
            '--wait-apps',
            '/build/ios/mac-designed-for-ipad/Runner.app',
            '--args',
            '--enable-dart-profiling',
            '--enable-checked-mode',
            '--verify-entry-points',
            '--route=/home',
          ],
          completer: Completer<void>(),
        ),
        _findProcess(processId: 42),
      ]);

      final LaunchResult result = await device.startApp(
        app,
        route: '/home',
        prebuiltApplication: true,
        debuggingOptions: DebuggingOptions.enabled(BuildInfo.debug),
      );

      expect(result.started, isTrue);
      expect(result.vmServiceUri, Uri.parse('http://127.0.0.1:55/abc=/'));
      expect(processManager, hasNoRemainingExpectations);
      expect(
        fileSystem.link('/build/ios/mac-designed-for-ipad/Runner.app/WrappedBundle').targetSync(),
        'Wrapper/Runner.app',
      );

      expect(log.signals, isEmpty);
    });

    testWithFakeAsync('does not attach a debugger in release mode', () async {
      processManager.addCommands(<FakeCommand>[
        _findProcess(),
        _wrap,
        FakeCommand(command: _logCommand, stdout: 'Filtering\n'),
        FakeCommand(
          command: const <String>[
            'open',
            '--new',
            '--wait-apps',
            '/build/ios/mac-designed-for-ipad/Runner.app',
            '--args',
            '--enable-dart-profiling',
          ],
          completer: Completer<void>(),
        ),
        _findProcess(processId: 42),
      ]);

      final LaunchResult result = await device.startApp(
        app,
        prebuiltApplication: true,
        debuggingOptions: DebuggingOptions.disabled(BuildInfo.release),
      );

      expect(result.started, isTrue);
      expect(processManager, hasNoRemainingExpectations);
    });

    testWithFakeAsync('replaces the wrapper of a previous run', () async {
      final File stale = fileSystem.file(
        '/build/ios/mac-designed-for-ipad/Runner.app/Wrapper/Runner.app/stale',
      )..createSync(recursive: true);
      processManager.addCommands(<FakeCommand>[
        _findProcess(),
        _wrap,
        FakeCommand(command: _logCommand, stdout: 'Filtering\n'),
        FakeCommand(command: <Pattern>['open', ..._any(5)], completer: Completer<void>()),
        _findProcess(processId: 42),
      ]);

      await device.startApp(
        app,
        prebuiltApplication: true,
        debuggingOptions: DebuggingOptions.disabled(BuildInfo.release),
      );

      expect(stale, isNot(exists));
    });

    testWithFakeAsync('dispose stops the log stream of an app that is still running', () async {
      final log = FakeProcess(stdout: utf8.encode('Filtering\n'));
      processManager.addCommands(<FakeCommand>[
        _findProcess(),
        _wrap,
        FakeCommand(command: _logCommand, process: log),
        FakeCommand(command: <Pattern>['open', ..._any(5)], completer: Completer<void>()),
        _findProcess(processId: 42),
      ]);
      await device.startApp(
        app,
        prebuiltApplication: true,
        debuggingOptions: DebuggingOptions.disabled(BuildInfo.release),
      );

      await device.dispose();

      expect(log.signals, isNotEmpty);
    });

    testWithFakeAsync(
      'an app that exits does not stop the log stream of the next launch',
      () async {
        final firstOpen = Completer<void>();
        final firstLog = FakeProcess(stdout: utf8.encode('Filtering\n'));
        final secondLog = FakeProcess(stdout: utf8.encode('Filtering\n'));
        for (final (FakeProcess log, Completer<void> open) in <(FakeProcess, Completer<void>)>[
          (firstLog, firstOpen),
          (secondLog, Completer<void>()),
        ]) {
          processManager.addCommands(<FakeCommand>[
            _findProcess(),
            _wrap,
            FakeCommand(command: _logCommand, process: log),
            FakeCommand(command: <Pattern>['open', ..._any(5)], completer: open),
            _findProcess(processId: 42),
          ]);
        }
        Future<LaunchResult> launch() => device.startApp(
          app,
          prebuiltApplication: true,
          debuggingOptions: DebuggingOptions.disabled(BuildInfo.release),
        );

        await launch();
        firstOpen.complete();
        await launch();
        await Future<void>.delayed(const Duration(seconds: 1));

        expect(firstLog.signals, isNotEmpty);
        expect(secondLog.signals, isEmpty);
      },
    );

    testWithFakeAsync('fails if the user already opened the app', () async {
      processManager.addCommands(<FakeCommand>[
        _findProcess(processId: 7),
        const FakeCommand(
          command: <String>['ps', '-wwo', 'args=', '-p', '7'],
          stdout: '/private/var/folders/X/ID/d/Wrapper/Runner.app/Runner\n',
        ),
      ]);

      final LaunchResult result = await device.startApp(
        app,
        prebuiltApplication: true,
        debuggingOptions: DebuggingOptions.enabled(BuildInfo.debug),
      );

      expect(result.started, isFalse);
      expect(
        logger.errorText,
        contains('com.example.app is already running on this Mac (process 7). Quit it'),
      );
      expect(processManager, hasNoRemainingExpectations);
    });

    testWithFakeAsync('fails if macOS cannot open the app', () async {
      processManager.addCommands(<FakeCommand>[
        _findProcess(),
        _wrap,
        FakeCommand(command: _logCommand, stdout: 'Filtering\n'),
        FakeCommand(command: <Pattern>['open', ..._any(5)], exitCode: 1, stderr: 'error -10670'),
        _findProcess(),
      ]);

      final LaunchResult result = await device.startApp(
        app,
        prebuiltApplication: true,
        debuggingOptions: DebuggingOptions.disabled(BuildInfo.release),
      );

      expect(result.started, isFalse);
      expect(logger.errorText, contains('error -10670'));
      expect(
        logger.errorText,
        contains('Another app with the bundle identifier com.example.app is running'),
      );
    });

    testWithFakeAsync('ignores another iOS app with the same name', () async {
      device = MacOSDesignedForIPadDevice(
        context: _TestMacOSDesignedForIPadDevicesContext(
          fs: fileSystem,
          logger: logger,
          processManager: processManager,
          plistParser: _PathPlistParser(<String, String>{
            '/out/Runner.app/Info.plist': 'com.example.app',
            '/private/var/folders/X/ID/d/Wrapper/Runner.app/Info.plist': 'com.example.other',
          }),
        ),
      );
      processManager.addCommands(<FakeCommand>[
        _findProcess(processId: 42),
        _wrap,
        FakeCommand(command: _logCommand, stdout: 'Filtering\n'),
        FakeCommand(command: <Pattern>['open', ..._any(5)], exitCode: 1),
        _findProcess(processId: 42),
      ]);

      await device.startApp(
        app,
        prebuiltApplication: true,
        debuggingOptions: DebuggingOptions.disabled(BuildInfo.release),
      );

      expect(logger.errorText, isNot(contains('already running')));
      expect(processManager, hasNoRemainingExpectations);
    });

    testWithFakeAsync('fails if the unified log is not available', () async {
      processManager.addCommands(<FakeCommand>[
        _findProcess(),
        _wrap,
        FakeCommand(command: _logCommand, exitCode: 64, stderr: 'log: Must be admin'),
      ]);

      final LaunchResult result = await device.startApp(
        app,
        prebuiltApplication: true,
        debuggingOptions: DebuggingOptions.enabled(BuildInfo.debug),
      );

      expect(result.started, isFalse);
      expect(
        logger.errorText,
        contains('Could not read the macOS unified log. log: Must be admin'),
      );
    });

    testWithFakeAsync('fails if LLDB cannot be started', () async {
      final log = FakeProcess(stdout: utf8.encode('Filtering\n'));
      processManager.addCommands(<FakeCommand>[
        _findProcess(),
        _wrap,
        FakeCommand(command: _logCommand, process: log),
        FakeCommand(
          command: <Pattern>['xcrun', 'lldb', ..._any(6)],
          exitCode: 1,
          stderr: 'unable to find utility "lldb"',
        ),
      ]);

      final LaunchResult result = await device.startApp(
        app,
        prebuiltApplication: true,
        debuggingOptions: DebuggingOptions.enabled(BuildInfo.debug),
      );

      expect(result.started, isFalse);
      expect(logger.errorText, contains('unable to find utility "lldb"'));
      expect(log.signals, isNotEmpty);
    });

    testWithFakeAsync('fails if LLDB attached to another process', () async {
      processManager.addCommands(<FakeCommand>[
        _findProcess(),
        _wrap,
        FakeCommand(command: _logCommand, stdout: 'Filtering\n'),
        FakeCommand(
          command: <Pattern>['xcrun', 'lldb', ..._any(6)],
          stdout: '(lldb) process attach --name "Runner" --waitfor\nProcess 9 stopped\n',
        ),
        FakeCommand(command: <Pattern>['open', ..._any(7)], completer: Completer<void>()),
        _findProcess(processId: 42),
      ]);

      final LaunchResult result = await device.startApp(
        app,
        prebuiltApplication: true,
        debuggingOptions: DebuggingOptions.enabled(BuildInfo.debug),
      );

      expect(result.started, isFalse);
      expect(logger.errorText, contains('Could not attach a debugger to com.example.app'));
    });

    testWithFakeAsync('stops the log stream when the tool shuts down', () async {
      final context = _TestMacOSDesignedForIPadDevicesContext(
        fs: fileSystem,
        logger: logger,
        processManager: processManager,
        plistParser: FakePlistParser(<String, Object>{
          'CFBundleIdentifier': 'com.example.app',
          'CFBundleExecutable': 'Runner',
        }),
      );
      device = MacOSDesignedForIPadDevice(context: context);
      final log = FakeProcess(stdout: utf8.encode('Filtering\n'));
      processManager.addCommands(<FakeCommand>[
        _findProcess(),
        _wrap,
        FakeCommand(command: _logCommand, process: log),
        FakeCommand(command: <Pattern>['open', ..._any(5)], completer: Completer<void>()),
        _findProcess(processId: 42),
      ]);
      await device.startApp(
        app,
        prebuiltApplication: true,
        debuggingOptions: DebuggingOptions.disabled(BuildInfo.release),
      );
      expect(log.signals, isEmpty);

      await context.toolContext.shutdownHooks.runShutdownHooks(logger);

      expect(log.signals, isNotEmpty);
    });

    testWithFakeAsync('stops a previous instance that the tool launched', () async {
      final previousInstance = FakeProcess(pid: 7, completer: Completer<void>());
      processManager.addCommand(
        FakeCommand(command: const <String>['previous'], process: previousInstance),
      );
      await processManager.start(<String>['previous']);
      processManager.addCommands(<FakeCommand>[
        _findProcess(processId: 7),
        const FakeCommand(
          command: <String>['ps', '-wwo', 'args=', '-p', '7'],
          stdout: '/private/var/folders/X/ID/d/Wrapper/Runner.app/Runner --enable-dart-profiling\n',
        ),
        // The app takes a moment to exit.
        _findProcess(processId: 7),
        _findProcess(),
        _wrap,
        FakeCommand(command: _logCommand, stdout: 'Filtering\n'),
        FakeCommand(command: <Pattern>['open', ..._any(5)], completer: Completer<void>()),
        _findProcess(processId: 42),
      ]);

      final LaunchResult result = await device.startApp(
        app,
        prebuiltApplication: true,
        debuggingOptions: DebuggingOptions.disabled(BuildInfo.release),
      );

      expect(result.started, isTrue);
      expect(previousInstance.signals, isNotEmpty);
      expect(processManager, hasNoRemainingExpectations);
    });

    testWithFakeAsync('warns if the app takes long to launch', () async {
      processManager.addCommands(<FakeCommand>[
        _findProcess(),
        _wrap,
        FakeCommand(command: _logCommand, stdout: 'Filtering\n'),
        FakeCommand(command: <Pattern>['open', ..._any(5)], completer: Completer<void>()),
        for (var i = 0; i < 310; i++) _findProcess(),
        _findProcess(processId: 42),
      ]);

      final LaunchResult result = await device.startApp(
        app,
        prebuiltApplication: true,
        debuggingOptions: DebuggingOptions.disabled(BuildInfo.release),
      );

      expect(result.started, isTrue);
      expect(logger.warningText, contains('com.example.app has not launched after 30 seconds.'));
    });

    testWithFakeAsync(
      'stops the app when the tool shuts down before the app has started',
      () async {
        final context = _TestMacOSDesignedForIPadDevicesContext(
          fs: fileSystem,
          logger: logger,
          processManager: processManager,
          plistParser: FakePlistParser(<String, Object>{
            'CFBundleIdentifier': 'com.example.app',
            'CFBundleExecutable': 'Runner',
          }),
        );
        device = MacOSDesignedForIPadDevice(context: context);
        final runningApp = FakeProcess(pid: 42, completer: Completer<void>());
        processManager.addCommands(<FakeCommand>[
          _findProcess(),
          _wrap,
          // The log never contains the URI of the Dart VM service.
          FakeCommand(
            command: _logCommand,
            process: FakeProcess(stdout: utf8.encode('Filtering\n'), completer: Completer<void>()),
          ),
          FakeCommand(command: <Pattern>['open', ..._any(7)], process: runningApp),
          _findProcess(processId: 42),
          // Run by the shutdown hook.
          _findProcess(processId: 42),
        ]);
        unawaited(
          device.startApp(
            app,
            prebuiltApplication: true,
            debuggingOptions: DebuggingOptions.enabled(BuildInfo.profile),
          ),
        );
        await Future<void>.delayed(const Duration(seconds: 1));

        await context.toolContext.shutdownHooks.runShutdownHooks(logger);

        expect(runningApp.signals, isNotEmpty);
        expect(processManager, hasNoRemainingExpectations);
      },
    );

    testWithFakeAsync('fails if the bundle is not a valid app', () async {
      device = MacOSDesignedForIPadDevice(
        context: _TestMacOSDesignedForIPadDevicesContext(
          logger: logger,
          processManager: processManager,
        ),
      );

      final LaunchResult result = await device.startApp(
        app,
        prebuiltApplication: true,
        debuggingOptions: DebuggingOptions.enabled(BuildInfo.debug),
      );

      expect(result.started, isFalse);
      expect(logger.errorText, contains('Could not find a valid iOS app at /out/Runner.app'));
    });
  });
}

/// Runs [body] with a fake clock, which is advanced until [body] completes.
@isTest
void testWithFakeAsync(String description, Future<void> Function() body) {
  test(description, () {
    FakeAsync().run((FakeAsync time) {
      Result<void>? result;
      unawaited(Result.capture(body()).then((Result<void> value) => result = value));
      for (var i = 0; i < 1000 && result == null; i++) {
        time.elapse(const Duration(milliseconds: 100));
      }
      switch (result) {
        case ErrorResult(:final Object error, :final StackTrace stackTrace):
          Error.throwWithStackTrace(error, stackTrace);
        case null:
          fail('The test did not complete.');
        case _:
      }
    });
  });
}

const _wrap = FakeCommand(
  command: <String>[
    'rsync',
    '-8',
    '-a',
    '/out/Runner.app',
    '/build/ios/mac-designed-for-ipad/Runner.app/Wrapper',
  ],
);

final _logCommand = <Pattern>[
  '/usr/bin/log',
  'stream',
  '--style',
  'ndjson',
  '--predicate',
  RegExp('processImagePath ENDSWITH "/Runner.app/Runner"'),
];

List<Pattern> _any(int count) => List<Pattern>.filled(count, RegExp('.*'));

/// The command used to find the process id of the app, which is null if it is not running.
///
/// The macOS and simulator versions of the app are always running.
FakeCommand _findProcess({int? processId}) => FakeCommand(
  command: const <String>['ps', '-axwwo', 'pid=,comm='],
  environment: const <String, String>{'LC_ALL': 'en_US.UTF-8'},
  stdout: <String>[
    '    1 /sbin/launchd',
    '    8 /out/macos/Runner.app/Contents/MacOS/Runner',
    '    9 /CoreSimulator/Containers/Bundle/Application/ID/Runner.app/Runner',
    if (processId != null)
      '${'$processId'.padLeft(5)} /private/var/folders/X/ID/d/Wrapper/Runner.app/Runner',
  ].join('\n'),
);

class _TestMacOSDesignedForIPadDevicesContext implements MacOSDesignedForIPadDevicesContext {
  _TestMacOSDesignedForIPadDevicesContext({
    FileSystem? fs,
    IOSWorkflow? iosWorkflow,
    Logger? logger,
    OperatingSystemUtils? os,
    Platform? platform,
    PlistParser? plistParser,
    ProcessManager? processManager,
    bool supportsMac = true,
  }) : appleContext = FakeAppleContext(
         plistParser: plistParser,
         xcodeProjectInterpreter: _FakeXcodeProjectInterpreter(supportsMac: supportsMac),
         xcode: Xcode.test(
           toolContext: FakeToolContext.macosHost(processManager: FakeProcessManager.any()),
           xcodeProjectInterpreter: _FakeXcodeProjectInterpreter(),
         ),
       ),
       fs = fs ?? MemoryFileSystem.test(),
       iosWorkflow = iosWorkflow ?? FakeIOSWorkflow(canLaunchDevices: true),
       logger = logger ?? BufferLogger.test(),
       processManager = processManager ?? FakeProcessManager.any(),
       os = os ?? FakeOperatingSystemUtils(hostPlatform: HostPlatform.darwin_arm64),
       platform = platform ?? FakePlatform(operatingSystem: 'macos');

  @override
  final Analytics analytics = const NoOpAnalytics();

  @override
  final AppleContext appleContext;

  @override
  late final ApplicationPackageFactory applicationPackageFactory = _FakeApplicationPackageFactory(
    toolContext,
  );

  @override
  FeatureFlags get featureFlags => TestFeatureFlags();

  @override
  final TemplateRenderer templateRenderer = FakeTemplateRenderer();

  @override
  late final ToolContext toolContext = FakeToolContext(
    config: Config.test(),
    fs: fs,
    logger: logger,
    os: os,
    platform: platform,
    processManager: processManager,
    projectFactory: FlutterProjectFactory(
      config: Config.test(),
      featureFlags: featureFlags,
      fileSystem: fs,
      logger: logger,
      plistParser: appleContext.plistParser,
      xcode: appleContext.xcode,
      xcodeProjectInterpreter: appleContext.xcodeProjectInterpreter,
    ),
  );

  @override
  BotDetector get botDetector => const FakeBotDetector(false);

  @override
  final FileSystem fs;

  @override
  final IOSWorkflow iosWorkflow;

  @override
  final Logger logger;

  @override
  late final MDnsVmServiceDiscovery mdnsVmServiceDiscovery = MDnsVmServiceDiscovery(
    analytics: const NoOpAnalytics(),
    logger: logger,
    platform: platform,
  );

  @override
  final OperatingSystemUtils os;

  @override
  final Platform platform;

  @override
  final ProcessManager processManager;
}

class _PathPlistParser extends FakePlistParser {
  _PathPlistParser(this._bundleIds) : super(<String, Object>{'CFBundleExecutable': 'Runner'});

  final Map<String, String> _bundleIds;

  @override
  T? getValueFromFile<T>(String plistFilePath, String key) => key == 'CFBundleIdentifier'
      ? _bundleIds[plistFilePath] as T?
      : super.getValueFromFile<T>(plistFilePath, key);
}

class _FakeXcodeProjectInterpreter extends FakeXcodeProjectInterpreter {
  _FakeXcodeProjectInterpreter({this.supportsMac = true});

  final bool supportsMac;

  @override
  Future<Map<String, String>> getBuildSettings(
    XcodeBasedProject xcodeProject, {
    required XcodeProjectBuildContext buildContext,
    Duration timeout = const Duration(minutes: 1),
  }) async => <String, String>{
    'DEVELOPMENT_TEAM': '3333CCCC33',
    if (!supportsMac) 'SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD': 'NO',
  };

  @override
  Future<List<String>> fetchDependenciesAndGenerateXcodebuildArgs(
    XcodeBasedProject xcodeProject,
    Directory buildDirectory, {
    bool skipPackageValidation = true,
  }) async => <String>['xcrun', 'xcodebuild'];
}

class FakeIOSWorkflow extends Fake implements IOSWorkflow {
  FakeIOSWorkflow({required this.canLaunchDevices});

  @override
  final bool canLaunchDevices;
}

class _FakeApplicationPackageFactory extends ApplicationPackageFactory {
  _FakeApplicationPackageFactory(ToolContext toolContext)
    : _delegate = FakeIOSApplicationPackageFactory(
        templateLocator: const TemplateLocator(flutterRoot: ''),
        toolContext: toolContext,
      );

  final FakeIOSApplicationPackageFactory _delegate;

  @override
  Future<ApplicationPackage?> getPackageForPlatform(
    TargetPlatform platform, {
    BuildInfo? buildInfo,
    File? applicationBinary,
  }) => _delegate.getPackageForPlatform(platform, buildInfo: buildInfo);
}

class FakeApplicationPackage extends Fake implements ApplicationPackage {}

class FakeIOSApp extends Fake implements IOSApp {}
