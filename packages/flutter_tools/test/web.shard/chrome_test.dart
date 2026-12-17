// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:fake_async/fake_async.dart';
import 'package:file/memory.dart';
import 'package:file_testing/file_testing.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/web/chrome.dart';
import 'package:test/fake.dart';
import 'package:webkit_inspection_protocol/webkit_inspection_protocol.dart';

import '../src/common.dart';
import '../src/fake_process_manager.dart';
import '../src/fakes.dart' hide FakeProcess;

const kChromeArgs = <String>[
  '--disable-background-timer-throttling',
  '--disable-renderer-backgrounding',
  '--disable-background-networking',
  '--disable-sync',
  '--disable-client-side-phishing-detection',
  '--disable-notifications',
  ...kGcmDisabledFlags,
  '--disable-extensions',
  '--disable-popup-blocking',
  '--bwsi',
  '--no-first-run',
  '--no-default-browser-check',
  '--disable-default-apps',
  '--disable-translate',
  '--password-store=basic',
  '--use-mock-keychain',
  '--disable-search-engine-choice-screen',
];

const kCodeCache = <String>['Cache', 'Code Cache', 'GPUCache'];

const kDevtoolsStderr = '\n\nDevTools listening on ws://127.0.0.1:12345/devtools/browser/rand\n\n';

void main() {
  late FileExceptionHandler exceptionHandler;
  late ChromiumLauncher chromeLauncher;
  late FileSystem fileSystem;
  late Platform platform;
  late FakeProcessManager processManager;
  late OperatingSystemUtils operatingSystemUtils;
  late BufferLogger testLogger;

  setUp(() {
    exceptionHandler = FileExceptionHandler();
    operatingSystemUtils = FakeOperatingSystemUtils();
    platform = FakePlatform(
      operatingSystem: 'macos',
      environment: <String, String>{kChromeEnvironment: 'example_chrome'},
    );
    fileSystem = MemoryFileSystem.test(opHandle: exceptionHandler.opHandle);
    processManager = FakeProcessManager.empty();
    chromeLauncher = ChromiumLauncher(
      fileSystem: fileSystem,
      platform: platform,
      processManager: processManager,
      operatingSystemUtils: operatingSystemUtils,
      browserFinder: findChromeExecutable,
      logger: testLogger = BufferLogger.test(),
    );
  });

  Future<Chromium> testLaunchChrome(
    String userDataDir,
    FakeProcessManager processManager,
    ChromiumLauncher chromeLauncher,
  ) {
    if (testLogger.isVerbose) {
      processManager.addCommand(
        const FakeCommand(command: <String>['example_chrome', '--version'], stdout: 'Chromium 115'),
      );
    }

    processManager.addCommand(
      FakeCommand(
        command: <String>[
          'example_chrome',
          '--user-data-dir=$userDataDir',
          '--remote-debugging-port=0',
          ...kChromeArgs,
          'example_url',
        ],
        stderr: kDevtoolsStderr,
      ),
    );

    return chromeLauncher.launch('example_url', skipCheck: true);
  }

  test('can launch chrome and connect to the devtools', () async {
    await expectReturnsNormallyLater(
      testLaunchChrome(
        '/.tmp_rand0/flutter_tools_chrome_device.rand0',
        processManager,
        chromeLauncher,
      ),
    );
  });

  test('launches Chrome with --remote-debugging-port=0 when debugPort is null and parses bound port from DevTools listening stderr', () async {
    final chromiumLauncher = ChromiumLauncher(
      fileSystem: fileSystem,
      platform: platform,
      processManager: processManager,
      operatingSystemUtils: _FailOnFindFreePortOperatingSystemUtils(),
      browserFinder: findChromeExecutable,
      logger: testLogger,
    );

    processManager.addCommand(
      const FakeCommand(
        command: <String>[
          'example_chrome',
          '--user-data-dir=/.tmp_rand0/flutter_tools_chrome_device.rand0',
          '--remote-debugging-port=0',
          ...kChromeArgs,
          'example_url',
        ],
        stderr: '\nDevTools listening on ws://127.0.0.1:45678/devtools/browser/abc-123\n',
      ),
    );

    final Chromium chrome = await chromiumLauncher.launch('example_url', skipCheck: true);
    expect(chrome.debugPort, 45678);
  });

  test(
    'launches Chrome and connects to IPv6 loopback when DevTools reports IPv6 address',
    () async {
      final chromiumLauncher = ChromiumLauncher(
        fileSystem: fileSystem,
        platform: platform,
        processManager: processManager,
        operatingSystemUtils: _FailOnFindFreePortOperatingSystemUtils(),
        browserFinder: findChromeExecutable,
        logger: testLogger,
      );

      processManager.addCommand(
        const FakeCommand(
          command: <String>[
            'example_chrome',
            '--user-data-dir=/.tmp_rand0/flutter_tools_chrome_device.rand0',
            '--remote-debugging-port=0',
            ...kChromeArgs,
            'example_url',
          ],
          stderr: '\nDevTools listening on ws://[::1]:54321/devtools/browser/ipv6-guid\n',
        ),
      );

      final Chromium chrome = await chromiumLauncher.launch('example_url', skipCheck: true);
      expect(chrome.debugPort, 54321);
      expect(chrome.chromeConnection.url, Uri.parse('http://[::1]:54321/'));
    },
  );

  test('filters out Chromium D-Bus error lines from stderr logs', () async {
    final logger = BufferLogger.test();
    final chromiumLauncher = ChromiumLauncher(
      fileSystem: fileSystem,
      platform: platform,
      processManager: processManager,
      operatingSystemUtils: operatingSystemUtils,
      browserFinder: findChromeExecutable,
      logger: logger,
    );

    const dbusStderr = '''
[27076:27076:0805/172123.895258:ERROR:dbus/bus.cc(408)] Failed to connect to the bus: Could not parse server address e.g. ''
[27076:27076:0805/172123.895258:ERROR:dbus/object_proxy.cc(588)] Failed to call method: org.freedesktop.DBus.Properties.Get: object_path= /org/freedesktop/UPower
[27076:27076:0805/172123.895258:ERROR:some_other_file.cc(100)] Non-dbus error line
DevTools listening on ws://127.0.0.1:12345/devtools/browser/
''';

    processManager.addCommand(
      const FakeCommand(
        command: <String>[
          'example_chrome',
          '--user-data-dir=/.tmp_rand0/flutter_tools_chrome_device.rand0',
          '--remote-debugging-port=0',
          ...kChromeArgs,
          'example_url',
        ],
        stderr: dbusStderr,
      ),
    );

    await expectReturnsNormallyLater(chromiumLauncher.launch('example_url', skipCheck: true));

    expect(logger.traceText, contains('Non-dbus error line'));
    expect(logger.traceText, isNot(contains('ERROR:dbus/bus.cc')));
    expect(logger.traceText, isNot(contains('ERROR:dbus/object_proxy.cc')));
    expect(logger.traceText, isNot(contains('Failed to connect to the bus')));
    expect(logger.traceText, isNot(contains('org.freedesktop.DBus')));
  });

  test('can launch chrome in verbose mode', () async {
    chromeLauncher = ChromiumLauncher(
      fileSystem: fileSystem,
      platform: platform,
      processManager: processManager,
      operatingSystemUtils: operatingSystemUtils,
      browserFinder: findChromeExecutable,
      logger: testLogger = BufferLogger.test(verbose: true),
    );

    await expectReturnsNormallyLater(
      testLaunchChrome(
        '/.tmp_rand0/flutter_tools_chrome_device.rand0',
        processManager,
        chromeLauncher,
      ),
    );

    expect(
      testLogger.traceText.trim(),
      'Launching Chromium (url = example_url, headless = false, skipCheck = true, debugPort = null)\n'
      'Will use Chromium executable at example_chrome\n'
      'Using Chromium 115\n'
      '[CHROME]: \n'
      '[CHROME]: \n'
      '[CHROME]: DevTools listening on ws://127.0.0.1:12345/devtools/browser/rand\n'
      '[CHROME]:',
    );
  });

  test('cannot have two concurrent instances of chrome', () async {
    await testLaunchChrome(
      '/.tmp_rand0/flutter_tools_chrome_device.rand0',
      processManager,
      chromeLauncher,
    );

    await expectToolExitLater(
      testLaunchChrome(
        '/.tmp_rand0/flutter_tools_chrome_device.rand1',
        processManager,
        chromeLauncher,
      ),
      contains('Only one instance of chrome can be started'),
    );
  });

  test('can launch new chrome after stopping a previous chrome', () async {
    final Chromium chrome = await testLaunchChrome(
      '/.tmp_rand0/flutter_tools_chrome_device.rand0',
      processManager,
      chromeLauncher,
    );
    await chrome.close();

    await expectReturnsNormallyLater(
      testLaunchChrome(
        '/.tmp_rand0/flutter_tools_chrome_device.rand1',
        processManager,
        chromeLauncher,
      ),
    );
  });

  test('exits normally using SIGTERM', () async {
    final logger = BufferLogger.test();
    final fakeAsync = FakeAsync();

    fakeAsync.run((_) {
      () async {
        final chromeConnection = FakeChromeConnection(maxRetries: 4);
        final chromiumLauncher = ChromiumLauncher(
          fileSystem: fileSystem,
          platform: platform,
          processManager: processManager,
          operatingSystemUtils: operatingSystemUtils,
          browserFinder: findChromeExecutable,
          logger: logger,
        );

        final process = FakeProcess(duration: const Duration(seconds: 3));

        final chrome = Chromium(
          0,
          chromeConnection,
          chromiumLauncher: chromiumLauncher,
          process: process,
          logger: logger,
        );

        final Future<void> closeFuture = chrome.close();
        fakeAsync.elapse(const Duration(seconds: 4));
        await closeFuture;

        expect(process.signals, <io.ProcessSignal>[io.ProcessSignal.sigterm]);
      }();
    });

    fakeAsync.flushTimers();
    expect(logger.warningText, isEmpty);
  });

  test('falls back to SIGKILL if SIGTERM did not work', () async {
    final logger = BufferLogger.test();
    final fakeAsync = FakeAsync();

    fakeAsync.run((_) {
      () async {
        final chromeConnection = FakeChromeConnection(maxRetries: 4);
        final chromiumLauncher = ChromiumLauncher(
          fileSystem: fileSystem,
          platform: platform,
          processManager: processManager,
          operatingSystemUtils: operatingSystemUtils,
          browserFinder: findChromeExecutable,
          logger: logger,
        );

        final process = FakeProcess(duration: const Duration(seconds: 6));

        final chrome = Chromium(
          0,
          chromeConnection,
          chromiumLauncher: chromiumLauncher,
          process: process,
          logger: logger,
        );

        final Future<void> closeFuture = chrome.close();
        fakeAsync.elapse(const Duration(seconds: 7));
        await closeFuture;

        expect(process.signals, <io.ProcessSignal>[
          io.ProcessSignal.sigterm,
          io.ProcessSignal.sigkill,
        ]);
      }();
    });

    fakeAsync.flushTimers();
    expect(
      logger.warningText,
      'Failed to exit Chromium (pid: 1234) using SIGTERM. Will try sending SIGKILL instead.\n',
    );
  });

  test('falls back to a warning if SIGKILL did not work', () async {
    final logger = BufferLogger.test();
    final fakeAsync = FakeAsync();

    fakeAsync.run((_) {
      () async {
        final chromeConnection = FakeChromeConnection(maxRetries: 4);
        final chromiumLauncher = ChromiumLauncher(
          fileSystem: fileSystem,
          platform: platform,
          processManager: processManager,
          operatingSystemUtils: operatingSystemUtils,
          browserFinder: findChromeExecutable,
          logger: logger,
        );

        final process = FakeProcess(duration: const Duration(seconds: 20));

        final chrome = Chromium(
          0,
          chromeConnection,
          chromiumLauncher: chromiumLauncher,
          process: process,
          logger: logger,
        );

        final Future<void> closeFuture = chrome.close();
        fakeAsync.elapse(const Duration(seconds: 30));
        await closeFuture;
        expect(process.signals, <io.ProcessSignal>[
          io.ProcessSignal.sigterm,
          io.ProcessSignal.sigkill,
        ]);
      }();
    });

    fakeAsync.flushTimers();
    expect(
      logger.warningText,
      'Failed to exit Chromium (pid: 1234) using SIGTERM. Will try sending SIGKILL instead.\n'
      'Failed to exit Chromium (pid: 1234) using SIGKILL. Giving up. Will continue, assuming '
      'Chromium has exited successfully, but it is possible that this left a dangling Chromium '
      'process running on the system.\n',
    );
  });

  test(
    'does not crash if saving profile information fails due to a file system exception.',
    () async {
      final logger = BufferLogger.test();
      chromeLauncher = ChromiumLauncher(
        fileSystem: fileSystem,
        platform: platform,
        processManager: processManager,
        operatingSystemUtils: operatingSystemUtils,
        browserFinder: findChromeExecutable,
        logger: logger,
      );
      processManager.addCommand(
        const FakeCommand(
          command: <String>[
            'example_chrome',
            '--user-data-dir=/.tmp_rand0/flutter_tools_chrome_device.rand0',
            '--remote-debugging-port=0',
            ...kChromeArgs,
            'example_url',
          ],
          stderr: kDevtoolsStderr,
        ),
      );

      final Chromium chrome = await chromeLauncher.launch(
        'example_url',
        skipCheck: true,
        cacheDir: fileSystem.currentDirectory,
      );

      // Create cache dir that the Chrome launcher will attempt to persist, and a file
      // that will thrown an exception when it is read.
      const directoryPrefix = '/.tmp_rand0/flutter_tools_chrome_device.rand0/Default';
      fileSystem.directory('$directoryPrefix/Local Storage').createSync(recursive: true);
      final File file = fileSystem.file('$directoryPrefix/Local Storage/foo')
        ..createSync(recursive: true);
      exceptionHandler.addError(file, FileSystemOp.read, const FileSystemException());

      await chrome.close(); // does not exit with error.
      expect(logger.errorText, contains('Failed to save Chrome preferences'));
    },
  );

  test(
    'does not crash if restoring profile information fails due to a file system exception.',
    () async {
      final logger = BufferLogger.test();
      final File file = fileSystem.file('/Default/foo')..createSync(recursive: true);
      exceptionHandler.addError(file, FileSystemOp.read, const FileSystemException());
      chromeLauncher = ChromiumLauncher(
        fileSystem: fileSystem,
        platform: platform,
        processManager: processManager,
        operatingSystemUtils: operatingSystemUtils,
        browserFinder: findChromeExecutable,
        logger: logger,
      );

      processManager.addCommand(
        const FakeCommand(
          command: <String>[
            'example_chrome',
            '--user-data-dir=/.tmp_rand0/flutter_tools_chrome_device.rand0',
            '--remote-debugging-port=0',
            ...kChromeArgs,
            'example_url',
          ],
          stderr: kDevtoolsStderr,
        ),
      );

      fileSystem.currentDirectory.childDirectory('Default').createSync();
      final Chromium chrome = await chromeLauncher.launch(
        'example_url',
        skipCheck: true,
        cacheDir: fileSystem.currentDirectory,
      );

      // Create cache dir that the Chrome launcher will attempt to persist.
      fileSystem
          .directory('/.tmp_rand0/flutter_tools_chrome_device.rand0/Default/Local Storage')
          .createSync(recursive: true);

      await chrome.close(); // does not exit with error.
      expect(logger.errorText, contains('Failed to restore Chrome preferences'));
    },
  );

  test('can launch Chrome on x86_64 macOS', () async {
    final OperatingSystemUtils macOSUtils = FakeOperatingSystemUtils(
      hostPlatform: HostPlatform.darwin_x64,
    );
    final chromiumLauncher = ChromiumLauncher(
      fileSystem: fileSystem,
      platform: platform,
      processManager: processManager,
      operatingSystemUtils: macOSUtils,
      browserFinder: findChromeExecutable,
      logger: BufferLogger.test(),
    );

    processManager.addCommands(<FakeCommand>[
      const FakeCommand(
        command: <String>[
          'example_chrome',
          '--user-data-dir=/.tmp_rand0/flutter_tools_chrome_device.rand0',
          '--remote-debugging-port=0',
          ...kChromeArgs,
          'example_url',
        ],
        stderr: kDevtoolsStderr,
      ),
    ]);

    await expectReturnsNormallyLater(chromiumLauncher.launch('example_url', skipCheck: true));
  });

  test('can launch Chrome on ARM macOS and appends --use-angle=metal in headless mode', () async {
    final OperatingSystemUtils macOSUtils = FakeOperatingSystemUtils(
      hostPlatform: HostPlatform.darwin_arm64,
    );
    final chromiumLauncher = ChromiumLauncher(
      fileSystem: fileSystem,
      platform: platform,
      processManager: processManager,
      operatingSystemUtils: macOSUtils,
      browserFinder: findChromeExecutable,
      logger: BufferLogger.test(),
    );

    processManager.addCommand(
      const FakeCommand(
        command: <String>[
          'example_chrome',
          '--user-data-dir=/.tmp_rand0/flutter_tools_chrome_device.rand0',
          '--remote-debugging-port=0',
          ...kChromeArgs,
          '--use-angle=metal',
          '--no-sandbox',
          '--headless',
          '--window-size=1024,1024',
          'example_url',
        ],
        stderr: kDevtoolsStderr,
      ),
    );

    await expectReturnsNormallyLater(
      chromiumLauncher.launch('example_url', headless: true, skipCheck: true),
    );
  });

  test(
    'can launch Chrome on ARM macOS in headed mode and does not append --use-angle=metal',
    () async {
      final OperatingSystemUtils macOSUtils = FakeOperatingSystemUtils(
        hostPlatform: HostPlatform.darwin_arm64,
      );
      final chromiumLauncher = ChromiumLauncher(
        fileSystem: fileSystem,
        platform: platform,
        processManager: processManager,
        operatingSystemUtils: macOSUtils,
        browserFinder: findChromeExecutable,
        logger: BufferLogger.test(),
      );

      processManager.addCommand(
        const FakeCommand(
          command: <String>[
            'example_chrome',
            '--user-data-dir=/.tmp_rand0/flutter_tools_chrome_device.rand0',
            '--remote-debugging-port=0',
            ...kChromeArgs,
            'example_url',
          ],
          stderr: kDevtoolsStderr,
        ),
      );

      await expectReturnsNormallyLater(chromiumLauncher.launch('example_url', skipCheck: true));
    },
  );

  test('does not append --use-mock-keychain on non-macOS platforms', () async {
    final Platform linuxPlatform = FakePlatform(
      environment: <String, String>{kChromeEnvironment: 'example_chrome'},
    );
    final chromiumLauncher = ChromiumLauncher(
      fileSystem: fileSystem,
      platform: linuxPlatform,
      processManager: processManager,
      operatingSystemUtils: operatingSystemUtils,
      browserFinder: findChromeExecutable,
      logger: BufferLogger.test(),
    );

    final List<String> kChromeArgsLinux = kChromeArgs.toList()..remove('--use-mock-keychain');

    processManager.addCommand(
      FakeCommand(
        command: <String>[
          'example_chrome',
          '--user-data-dir=/.tmp_rand0/flutter_tools_chrome_device.rand0',
          '--remote-debugging-port=0',
          ...kChromeArgsLinux,
          'example_url',
        ],
        stderr: kDevtoolsStderr,
      ),
    );

    await expectReturnsNormallyLater(chromiumLauncher.launch('example_url', skipCheck: true));
  });
  test('can launch chrome with a custom debug port', () async {
    processManager.addCommand(
      const FakeCommand(
        command: <String>[
          'example_chrome',
          '--user-data-dir=/.tmp_rand0/flutter_tools_chrome_device.rand0',
          '--remote-debugging-port=10000',
          ...kChromeArgs,
          'example_url',
        ],
        stderr: kDevtoolsStderr,
      ),
    );

    await expectReturnsNormallyLater(
      chromeLauncher.launch('example_url', skipCheck: true, debugPort: 10000),
    );
  });

  test('can launch chrome with arbitrary flags', () async {
    processManager.addCommand(
      const FakeCommand(
        command: <String>[
          'example_chrome',
          '--user-data-dir=/.tmp_rand0/flutter_tools_chrome_device.rand0',
          '--remote-debugging-port=0',
          ...kChromeArgs,
          '--autoplay-policy=no-user-gesture-required',
          '--incognito',
          '--auto-select-desktop-capture-source="Entire screen"',
          'example_url',
        ],
        stderr: kDevtoolsStderr,
      ),
    );

    await expectReturnsNormallyLater(
      chromeLauncher.launch(
        'example_url',
        skipCheck: true,
        webBrowserFlags: <String>[
          '--autoplay-policy=no-user-gesture-required',
          '--incognito',
          '--auto-select-desktop-capture-source="Entire screen"',
        ],
      ),
    );
  });

  test('can launch chrome headless', () async {
    processManager.addCommand(
      const FakeCommand(
        command: <String>[
          'example_chrome',
          '--user-data-dir=/.tmp_rand0/flutter_tools_chrome_device.rand0',
          '--remote-debugging-port=0',
          ...kChromeArgs,
          '--no-sandbox',
          '--headless',
          '--window-size=1024,1024',
          'example_url',
        ],
        stderr: kDevtoolsStderr,
      ),
    );

    await expectReturnsNormallyLater(
      chromeLauncher.launch('example_url', skipCheck: true, headless: true),
    );
  });

  test('can override default headless window-size (1024x1024) via webBrowserFlags', () async {
    // When webBrowserFlags specifies a --window-size flag, ChromiumLauncher should
    // pass that flag without appending the default '--window-size=1024,1024' flag.
    processManager.addCommand(
      const FakeCommand(
        command: <String>[
          'example_chrome',
          '--user-data-dir=/.tmp_rand0/flutter_tools_chrome_device.rand0',
          '--remote-debugging-port=0',
          ...kChromeArgs,
          '--no-sandbox',
          '--headless',
          '--window-size=800,600',
          'example_url',
        ],
        stderr: kDevtoolsStderr,
      ),
    );

    await expectReturnsNormallyLater(
      chromeLauncher.launch(
        'example_url',
        skipCheck: true,
        headless: true,
        webBrowserFlags: <String>['--window-size=800,600'],
      ),
    );
  });

  test(
    'can seed chrome temp directory with existing session data, excluding Cache folder',
    () async {
      final exitCompleter = Completer<void>.sync();
      final Directory dataDir = fileSystem.directory('chrome-stuff');
      final File preferencesFile = dataDir.childDirectory('Default').childFile('preferences');
      preferencesFile
        ..createSync(recursive: true)
        ..writeAsStringSync('"exit_type":"Crashed"');

      final Directory defaultContentDirectory = dataDir
          .childDirectory('Default')
          .childDirectory('Foo');
      defaultContentDirectory.createSync(recursive: true);
      // Create Cache directories that should be skipped
      for (final String cache in kCodeCache) {
        dataDir.childDirectory('Default').childDirectory(cache).createSync(recursive: true);
      }

      processManager.addCommand(
        FakeCommand(
          command: const <String>[
            'example_chrome',
            '--user-data-dir=/.tmp_rand0/flutter_tools_chrome_device.rand0',
            '--remote-debugging-port=0',
            ...kChromeArgs,
            'example_url',
          ],
          completer: exitCompleter,
          stderr: kDevtoolsStderr,
        ),
      );

      await chromeLauncher.launch('example_url', skipCheck: true, cacheDir: dataDir);

      // validate any Default content is copied
      final Directory defaultContentDir = fileSystem
          .directory('.tmp_rand0/flutter_tools_chrome_device.rand0')
          .childDirectory('Default')
          .childDirectory('Foo');

      expect(defaultContentDir, exists);

      exitCompleter.complete();
      await Future<void>.delayed(const Duration(milliseconds: 1));

      // writes non-crash back to dart_tool
      expect(preferencesFile.readAsStringSync(), '"exit_type":"Normal"');

      // Validate cache dirs are not copied.
      for (final String cache in kCodeCache) {
        expect(
          fileSystem
              .directory('.tmp_rand0/flutter_tools_chrome_device.rand0')
              .childDirectory('Default')
              .childDirectory(cache),
          isNot(exists),
        );
      }

      // validate defaultContentDir is deleted after exit, data is in cache
      expect(defaultContentDir, isNot(exists));
    },
  );

  test('can retry launch when glibc bug happens', () async {
    final Platform linuxPlatform = FakePlatform(
      environment: <String, String>{kChromeEnvironment: 'example_chrome'},
    );
    final linuxLauncher = ChromiumLauncher(
      fileSystem: fileSystem,
      platform: linuxPlatform,
      processManager: processManager,
      operatingSystemUtils: operatingSystemUtils,
      browserFinder: findChromeExecutable,
      logger: BufferLogger.test(),
    );
    final expectedArgs = <String>[
      'example_chrome',
      '--user-data-dir=/.tmp_rand0/flutter_tools_chrome_device.rand0',
      '--remote-debugging-port=0',
      ...kChromeArgs.where((String arg) => arg != '--use-mock-keychain'),
      '--no-sandbox',
      '--headless',
      '--window-size=1024,1024',
      '--use-gl=angle',
      '--use-angle=swiftshader',
      '--enable-unsafe-swiftshader',
      '--disable-gpu-sandbox',
      'example_url',
    ];

    // Pretend to hit glibc bug 3 times.
    for (var i = 0; i < 3; i++) {
      processManager.addCommand(
        FakeCommand(
          command: expectedArgs,
          stderr:
              'Inconsistency detected by ld.so: ../elf/dl-tls.c: 493: '
              '_dl_allocate_tls_init: Assertion `listp->slotinfo[cnt].gen '
              "<= GL(dl_tls_generation)' failed!",
        ),
      );
    }

    // Succeed on the 4th try.
    processManager.addCommand(FakeCommand(command: expectedArgs, stderr: kDevtoolsStderr));

    await expectReturnsNormallyLater(
      linuxLauncher.launch('example_url', skipCheck: true, headless: true),
    );
  });

  test('can retry launch when chrome fails to start', () async {
    const args = <String>[
      'example_chrome',
      '--user-data-dir=/.tmp_rand0/flutter_tools_chrome_device.rand0',
      '--remote-debugging-port=0',
      ...kChromeArgs,
      '--no-sandbox',
      '--headless',
      '--window-size=1024,1024',
      'example_url',
    ];

    // Pretend to random error 3 times.
    for (var i = 0; i < 3; i++) {
      processManager.addCommand(const FakeCommand(command: args, stderr: 'BLAH BLAH'));
    }

    // Succeed on the 4th try.
    processManager.addCommand(const FakeCommand(command: args, stderr: kDevtoolsStderr));

    await expectReturnsNormallyLater(
      chromeLauncher.launch('example_url', skipCheck: true, headless: true),
    );
  });

  test('gives up retrying when an error happens more than 3 times', () async {
    final logger = BufferLogger.test();
    final chromiumLauncher = ChromiumLauncher(
      fileSystem: fileSystem,
      platform: platform,
      processManager: processManager,
      operatingSystemUtils: operatingSystemUtils,
      browserFinder: findChromeExecutable,
      logger: logger,
    );
    for (var i = 0; i < 4; i++) {
      processManager.addCommand(
        const FakeCommand(
          command: <String>[
            'example_chrome',
            '--user-data-dir=/.tmp_rand0/flutter_tools_chrome_device.rand0',
            '--remote-debugging-port=0',
            ...kChromeArgs,
            '--no-sandbox',
            '--headless',
            '--window-size=1024,1024',
            'example_url',
          ],
          stderr: 'nothing in the std error indicating glibc error',
        ),
      );
    }

    await expectToolExitLater(
      chromiumLauncher.launch('example_url', skipCheck: true, headless: true),
      allOf(
        contains('Failed to launch browser.'),
        contains('https://github.com/flutter/flutter/issues\n'),
      ),
    );
    expect(logger.errorText, contains('nothing in the std error indicating glibc error'));
  });

  group('Chrome stays alive without reporting DevTools listening', () {
    // Regression tests for https://github.com/flutter/flutter/issues/192013.
    const devToolsServerFailureStderr =
        '[ERROR:net/socket/socket_posix.cc:153] bind() failed: Address already in use (48)\n'
        '[ERROR:content/browser/devtools/devtools_http_handler.cc:313] '
        'Cannot start http server for devtools.\n';

    List<String> headlessArgs(int port) => <String>[
      'example_chrome',
      '--user-data-dir=/.tmp_rand0/flutter_tools_chrome_device.rand0',
      '--remote-debugging-port=$port',
      ...kChromeArgs,
      '--no-sandbox',
      '--headless',
      '--window-size=1024,1024',
      'example_url',
    ];

    ChromiumLauncher createLauncher(OperatingSystemUtils osUtils, Logger logger) {
      return ChromiumLauncher(
        fileSystem: fileSystem,
        platform: platform,
        processManager: processManager,
        operatingSystemUtils: osUtils,
        browserFinder: findChromeExecutable,
        logger: logger,
      );
    }

    test('retries on a fresh port when the DevTools server fails to start', () async {
      // A Chrome that never exits on its own.
      final neverExits = Completer<void>();
      processManager.addCommand(
        FakeCommand(
          command: headlessArgs(0),
          stderr: devToolsServerFailureStderr,
          completer: neverExits,
        ),
      );
      processManager.addCommand(
        FakeCommand(
          command: headlessArgs(0),
          stderr: '\nDevTools listening on ws://127.0.0.1:12346/devtools/browser/rand\n',
        ),
      );

      final ChromiumLauncher launcher = createLauncher(operatingSystemUtils, BufferLogger.test());
      final Chromium chrome = await launcher.launch('example_url', skipCheck: true, headless: true);

      expect(chrome.debugPort, 12346);
      expect(processManager, hasNoRemainingExpectations);
    });

    test('gives up when the DevTools server repeatedly fails to start', () async {
      final neverExits = Completer<void>();
      for (var i = 0; i < 4; i++) {
        processManager.addCommand(
          FakeCommand(
            command: headlessArgs(12345),
            stderr: devToolsServerFailureStderr,
            completer: neverExits,
          ),
        );
      }

      final logger = BufferLogger.test();
      await expectToolExitLater(
        createLauncher(
          operatingSystemUtils,
          logger,
        ).launch('example_url', skipCheck: true, headless: true, debugPort: 12345),
        contains('Chrome failed to start the DevTools server on port 12345.'),
      );
      expect(logger.errorText, contains('Cannot start http server for devtools'));
      expect(processManager, hasNoRemainingExpectations);
    });

    test('times out when Chrome never reports DevTools listening', () async {
      final neverExits = Completer<void>();
      for (var i = 0; i < 4; i++) {
        processManager.addCommand(
          FakeCommand(command: headlessArgs(0), stderr: 'unrelated', completer: neverExits),
        );
      }

      // Results are captured inside the FakeAsync zone: futures completed there
      // deliver their callbacks via FakeAsync's microtask queue, so awaiting
      // them from outside would never complete.
      Object? error;
      var completed = false;
      FakeAsync().run((FakeAsync time) {
        createLauncher(operatingSystemUtils, BufferLogger.test())
            .launch('example_url', skipCheck: true, headless: true)
            .then<void>((_) => completed = true, onError: (Object e) => error = e);
        for (var i = 0; i < 4; i++) {
          time.flushMicrotasks();
          expect(error, isNull, reason: 'attempt ${i + 1} should still be waiting');
          time.elapse(kDevToolsListeningTimeout + const Duration(seconds: 2));
        }
        time.flushMicrotasks();
      });

      expect(completed, isFalse);
      await expectToolExitLater(
        Future<void>.error(error!),
        contains('Chrome did not report "DevTools listening" within'),
      );
      expect(processManager, hasNoRemainingExpectations);
    });
  });

  test('Logs an error and exits if connection check fails.', () async {
    final logger = BufferLogger.test();
    final chromiumLauncher = ChromiumLauncher(
      fileSystem: fileSystem,
      platform: platform,
      processManager: processManager,
      operatingSystemUtils: operatingSystemUtils,
      browserFinder: findChromeExecutable,
      logger: logger,
    );
    processManager.addCommand(
      const FakeCommand(
        command: <String>[
          'example_chrome',
          '--user-data-dir=/.tmp_rand0/flutter_tools_chrome_device.rand0',
          '--remote-debugging-port=0',
          ...kChromeArgs,
          'example_url',
        ],
        stderr: kDevtoolsStderr,
      ),
    );

    await expectToolExitLater(
      chromiumLauncher.launch('example_url'),
      contains('Unable to connect to Chrome debug port:'),
    );
    expect(logger.errorText, contains('SocketException'));
  });

  test('can recover if getTabs throws a connection exception', () async {
    final logger = BufferLogger.test();
    final chromeConnection = FakeChromeConnection(maxRetries: 4);
    final chromiumLauncher = ChromiumLauncher(
      fileSystem: fileSystem,
      platform: platform,
      processManager: processManager,
      operatingSystemUtils: operatingSystemUtils,
      browserFinder: findChromeExecutable,
      logger: logger,
    );
    final process = FakeProcess();
    final chrome = Chromium(
      0,
      chromeConnection,
      chromiumLauncher: chromiumLauncher,
      process: process,
      logger: logger,
    );
    expect(await chromiumLauncher.connect(chrome, false), equals(chrome));
    expect(logger.errorText, isEmpty);
  });

  test('can recover if getTabs throws an HttpException', () async {
    final logger = BufferLogger.test();
    final chromeConnection = FakeChromeConnection(
      maxRetries: 4,
      error: io.HttpException(
        'Connection closed before full header was received',
        uri: Uri.parse('http://localhost:52097/json'),
      ),
    );
    final chromiumLauncher = ChromiumLauncher(
      fileSystem: fileSystem,
      platform: platform,
      processManager: processManager,
      operatingSystemUtils: operatingSystemUtils,
      browserFinder: findChromeExecutable,
      logger: logger,
    );
    final process = FakeProcess();
    final chrome = Chromium(
      0,
      chromeConnection,
      chromiumLauncher: chromiumLauncher,
      process: process,
      logger: logger,
    );
    expect(await chromiumLauncher.connect(chrome, false), equals(chrome));
    expect(logger.errorText, isEmpty);
  });

  test('chrome.close can recover if getTab throws a StateError', () async {
    final logger = BufferLogger.test();
    final chromeConnection = FakeChromeConnectionWithTab(
      onGetTab: () {
        throw StateError('Client is closed.');
      },
    );
    final chromiumLauncher = ChromiumLauncher(
      fileSystem: fileSystem,
      platform: platform,
      processManager: processManager,
      operatingSystemUtils: operatingSystemUtils,
      browserFinder: findChromeExecutable,
      logger: logger,
    );
    final process = FakeProcess();
    final chrome = Chromium(
      0,
      chromeConnection,
      chromiumLauncher: chromiumLauncher,
      process: process,
      logger: logger,
    );
    await chromiumLauncher.connect(chrome, false);
    await chrome.close();
    expect(logger.errorText, isEmpty);
  });

  test('exits if getTabs throws a connection exception consistently', () async {
    final logger = BufferLogger.test();
    final chromeConnection = FakeChromeConnection();
    final chromiumLauncher = ChromiumLauncher(
      fileSystem: fileSystem,
      platform: platform,
      processManager: processManager,
      operatingSystemUtils: operatingSystemUtils,
      browserFinder: findChromeExecutable,
      logger: logger,
    );
    final process = FakeProcess();
    final chrome = Chromium(
      0,
      chromeConnection,
      chromiumLauncher: chromiumLauncher,
      process: process,
      logger: logger,
    );
    await expectToolExitLater(
      chromiumLauncher.connect(chrome, false),
      allOf(contains('Unable to connect to Chrome debug port'), contains('incorrect format')),
    );
    expect(
      logger.errorText,
      allOf(contains('incorrect format'), contains('OK'), contains('<html> ...')),
    );
  });

  test('Chromium close sends browser close command', () async {
    final logger = BufferLogger.test();
    final commands = <String>[];
    void onSendCommand(String cmd) {
      commands.add(cmd);
    }

    final chromeConnection = FakeChromeConnectionWithTab(onSendCommand: onSendCommand);
    final chromiumLauncher = ChromiumLauncher(
      fileSystem: fileSystem,
      platform: platform,
      processManager: processManager,
      operatingSystemUtils: operatingSystemUtils,
      browserFinder: findChromeExecutable,
      logger: logger,
    );
    final process = FakeProcess();
    final chrome = Chromium(
      0,
      chromeConnection,
      chromiumLauncher: chromiumLauncher,
      process: process,
      logger: logger,
    );
    expect(await chromiumLauncher.connect(chrome, false), equals(chrome));
    await chrome.close();
    expect(commands, contains('Browser.close'));
  });

  test('Chromium close handles a SocketException when connecting to Chrome', () async {
    final logger = BufferLogger.test();
    final chromeConnection = FakeChromeConnectionWithTab();
    final chromiumLauncher = ChromiumLauncher(
      fileSystem: fileSystem,
      platform: platform,
      processManager: processManager,
      operatingSystemUtils: operatingSystemUtils,
      browserFinder: findChromeExecutable,
      logger: logger,
    );
    final process = FakeProcess();
    final chrome = Chromium(
      0,
      chromeConnection,
      chromiumLauncher: chromiumLauncher,
      process: process,
      logger: logger,
    );
    expect(await chromiumLauncher.connect(chrome, false), equals(chrome));
    chromeConnection.throwSocketExceptions = true;
    await chrome.close();
  });

  test('Chromium close does not hang when Browser.close never replies', () {
    final logger = BufferLogger.test();
    FakeAsync().run((FakeAsync fakeAsync) {
      final chromeConnection = FakeChromeConnectionWithTab(hangBrowserClose: true);
      final chromiumLauncher = ChromiumLauncher(
        fileSystem: fileSystem,
        platform: platform,
        processManager: processManager,
        operatingSystemUtils: operatingSystemUtils,
        browserFinder: findChromeExecutable,
        logger: logger,
      );
      // Process outlives the Browser.close timeout (6s > 5s), so the
      // timeout must fire and escalate to SIGTERM. Without the timeout,
      // close() would wait here forever.
      final process = FakeProcess(duration: const Duration(seconds: 6));
      final chrome = Chromium(
        0,
        chromeConnection,
        chromiumLauncher: chromiumLauncher,
        process: process,
        logger: logger,
      );

      var connectCompleted = false;
      chromiumLauncher.connect(chrome, false).then((Chromium value) {
        expect(value, equals(chrome));
        connectCompleted = true;
      });
      fakeAsync.flushMicrotasks();
      expect(connectCompleted, isTrue);

      var closeCompleted = false;
      chrome.close().then((_) {
        closeCompleted = true;
      });
      fakeAsync.flushMicrotasks();

      // 5s timeout + wait up to 5s more for the 6s process to exit.
      fakeAsync.elapse(kBrowserCloseTimeout + const Duration(seconds: 5));
      expect(closeCompleted, isTrue);
      expect(process.signals, <io.ProcessSignal>[io.ProcessSignal.sigterm]);
    });

    expect(logger.warningText, isEmpty);
  });

  test('Chromium close does not hang when Chrome never responds', () {
    final logger = BufferLogger.test();
    FakeAsync().run((FakeAsync fakeAsync) {
      final chromeConnection = FakeChromeConnectionWithTab(hangGetTab: true);
      final chromiumLauncher = ChromiumLauncher(
        fileSystem: fileSystem,
        platform: platform,
        processManager: processManager,
        operatingSystemUtils: operatingSystemUtils,
        browserFinder: findChromeExecutable,
        logger: logger,
      );
      final process = FakeProcess(duration: const Duration(seconds: 6));
      final chrome = Chromium(
        0,
        chromeConnection,
        chromiumLauncher: chromiumLauncher,
        process: process,
        logger: logger,
      );

      var connectCompleted = false;
      chromiumLauncher.connect(chrome, false).then((Chromium value) {
        expect(value, equals(chrome));
        connectCompleted = true;
      });
      fakeAsync.flushMicrotasks();
      expect(connectCompleted, isTrue);

      var closeCompleted = false;
      chrome.close().then((_) {
        closeCompleted = true;
      });
      fakeAsync.flushMicrotasks();

      fakeAsync.elapse(kBrowserCloseTimeout + const Duration(seconds: 5));
      expect(closeCompleted, isTrue);
      expect(process.signals, <io.ProcessSignal>[io.ProcessSignal.sigterm]);
    });

    expect(logger.warningText, isEmpty);
    expect(logger.traceText, contains('Chrome did not complete a graceful shutdown within 5s.'));
  });

  test('Chromium close returns promptly when Chrome already exited', () {
    final logger = BufferLogger.test();
    FakeAsync().run((FakeAsync fakeAsync) {
      final chromeConnection = FakeChromeConnectionWithTab(hangBrowserClose: true);
      final chromiumLauncher = ChromiumLauncher(
        fileSystem: fileSystem,
        platform: platform,
        processManager: processManager,
        operatingSystemUtils: operatingSystemUtils,
        browserFinder: findChromeExecutable,
        logger: logger,
      );
      // The process has already exited, so the reply never arrives. The exit
      // should win the race and skip the timeout.
      final process = FakeProcess();
      final chrome = Chromium(
        0,
        chromeConnection,
        chromiumLauncher: chromiumLauncher,
        process: process,
        logger: logger,
      );

      var connectCompleted = false;
      chromiumLauncher.connect(chrome, false).then((Chromium value) {
        expect(value, equals(chrome));
        connectCompleted = true;
      });
      fakeAsync.flushMicrotasks();
      expect(connectCompleted, isTrue);

      var closeCompleted = false;
      chrome.close().then((_) {
        closeCompleted = true;
      });
      fakeAsync.flushMicrotasks();
      // The process exit timer is already due.
      fakeAsync.elapse(Duration.zero);
      expect(closeCompleted, isTrue);
      expect(process.signals, isEmpty);
    });

    expect(logger.warningText, isEmpty);
  });

  test('Chromium close handles a WebSocketException when closing the WipConnection', () async {
    final logger = BufferLogger.test();
    final chromeConnection = FakeChromeConnectionWithTab(throwWebSocketException: true);
    final chromiumLauncher = ChromiumLauncher(
      fileSystem: fileSystem,
      platform: platform,
      processManager: processManager,
      operatingSystemUtils: operatingSystemUtils,
      browserFinder: findChromeExecutable,
      logger: logger,
    );
    final process = FakeProcess();
    final chrome = Chromium(
      0,
      chromeConnection,
      chromiumLauncher: chromiumLauncher,
      process: process,
      logger: logger,
    );
    expect(await chromiumLauncher.connect(chrome, false), equals(chrome));
    await chrome.close();
  });

  test('respects custom user data directory flag', () async {
    const customUserDataDir = '/custom/chrome/data/dir';
    processManager.addCommand(
      const FakeCommand(
        command: <String>[
          'example_chrome',
          '--user-data-dir=$customUserDataDir',
          '--remote-debugging-port=0',
          ...kChromeArgs,
          'example_url',
        ],
        stderr: kDevtoolsStderr,
      ),
    );

    await expectReturnsNormallyLater(
      chromeLauncher.launch(
        'example_url',
        skipCheck: true,
        webBrowserFlags: <String>['--user-data-dir=$customUserDataDir'],
      ),
    );
  });

  group('Chromium crash diagnostics', () {
    void addChromeProcessCommand(_ControllableProcess process) {
      addTearDown(process.exit);
      processManager.addCommand(
        FakeCommand(
          command: const <String>[
            'example_chrome',
            '--user-data-dir=/.tmp_rand0/flutter_tools_chrome_device.rand0',
            '--remote-debugging-port=0',
            ...kChromeArgs,
            'example_url',
          ],
          process: process,
        ),
      );
    }

    test('logs produced after "DevTools listening" appear in crash diagnostics', () async {
      final process = _ControllableProcess(pid: 2468);
      addChromeProcessCommand(process);

      final Future<Chromium> launchFuture = chromeLauncher.launch('example_url', skipCheck: true);
      process.emitStderr('Starting Chromium browser...');
      process.emitStderr('DevTools listening on ws://127.0.0.1:12345/devtools/browser/abc');
      final Chromium chrome = await launchFuture;

      process.emitStdout('Post-launch diagnostic message from stdout');
      process.emitStderr('Post-launch diagnostic message from stderr');
      await pumpEventQueue();

      process.exit(1);
      await chrome.onExit;
      await pumpEventQueue();

      expect(
        testLogger.errorText,
        contains('Chrome process PID 2468 exited unexpectedly with code 1.'),
      );
      expect(testLogger.errorText, contains('Last 200 lines of Chrome output:'));
      expect(testLogger.errorText, contains('[CHROME STDERR]: Starting Chromium browser...'));
      expect(
        testLogger.errorText,
        contains('[CHROME STDOUT]: Post-launch diagnostic message from stdout'),
      );
      expect(
        testLogger.errorText,
        contains('[CHROME STDERR]: Post-launch diagnostic message from stderr'),
      );
    });

    test('older log entries are evicted once 200-line limit is exceeded', () async {
      final process = _ControllableProcess(pid: 3579);
      addChromeProcessCommand(process);

      final Future<Chromium> launchFuture = chromeLauncher.launch('example_url', skipCheck: true);
      process.emitStderr('DevTools listening on ws://127.0.0.1:12345/devtools/browser/abc');
      final Chromium chrome = await launchFuture;

      for (var i = 0; i < 250; i++) {
        process.emitStdout('line-$i');
      }
      await pumpEventQueue();

      process.exit(1);
      await chrome.onExit;
      await pumpEventQueue();

      expect(testLogger.errorText, '''
Chrome process PID 3579 exited unexpectedly with code 1.
Last 200 lines of Chrome output:
${List<String>.generate(200, (int i) => '[CHROME STDOUT]: line-${i + 50}').join('\n')}
''');
    });

    test(
      'the correct logs are associated with the correct Chromium process across retries',
      () async {
        final failedProcess = _ControllableProcess(pid: 1111);
        final successfulProcess = _ControllableProcess(pid: 2222);

        addChromeProcessCommand(failedProcess);
        addChromeProcessCommand(successfulProcess);

        final Future<Chromium> launchFuture = chromeLauncher.launch('example_url', skipCheck: true);

        // Attempt 1 fails DevTools server startup.
        failedProcess.emitStderr('Process 1 early diagnostic line');
        failedProcess.emitStderr(
          '[ERROR:content/browser/devtools/devtools_http_handler.cc:313] '
          'Cannot start http server for devtools.',
        );
        await pumpEventQueue();

        // Attempt 2 succeeds.
        successfulProcess.emitStderr('Process 2 startup diagnostic line');
        successfulProcess.emitStderr(
          'DevTools listening on ws://127.0.0.1:12346/devtools/browser/abc',
        );
        final Chromium chrome = await launchFuture;

        successfulProcess.emitStdout('Process 2 post-launch diagnostic line');
        await pumpEventQueue();

        successfulProcess.exit(1);
        await chrome.onExit;
        await pumpEventQueue();

        expect(
          testLogger.errorText,
          contains('Chrome process PID 2222 exited unexpectedly with code 1.'),
        );
        expect(
          testLogger.errorText,
          contains('[CHROME STDERR]: Process 2 startup diagnostic line'),
        );
        expect(
          testLogger.errorText,
          contains('[CHROME STDOUT]: Process 2 post-launch diagnostic line'),
        );
        expect(testLogger.errorText, isNot(contains('Process 1 early diagnostic line')));
      },
    );

    test('clean exit does not log unexpected crash diagnostics', () async {
      final process = _ControllableProcess(pid: 5555);
      addChromeProcessCommand(process);

      final Future<Chromium> launchFuture = chromeLauncher.launch('example_url', skipCheck: true);
      process.emitStderr('DevTools listening on ws://127.0.0.1:12345/devtools/browser/abc');
      final Chromium chrome = await launchFuture;

      process.emitStdout('Normal application log');
      await pumpEventQueue();

      process.exit();
      await chrome.onExit;
      await pumpEventQueue();

      expect(testLogger.errorText, isNot(contains('exited unexpectedly')));
      expect(testLogger.errorText, isNot(contains('Last 200 lines of Chrome output:')));
    });

    test('chrome.close does not log unexpected crash diagnostics', () async {
      final process = _ControllableProcess(pid: 6666);
      addChromeProcessCommand(process);

      final Future<Chromium> launchFuture = chromeLauncher.launch('example_url', skipCheck: true);
      process.emitStderr('DevTools listening on ws://127.0.0.1:12345/devtools/browser/abc');
      final Chromium chrome = await launchFuture;

      await chrome.close();
      await chrome.onExit;
      await pumpEventQueue();

      expect(testLogger.errorText, isNot(contains('exited unexpectedly')));
      expect(testLogger.errorText, isNot(contains('Last 200 lines of Chrome output:')));
    });

    test('ChromiumLauncher.launch with pre-completed cancel does not spawn Chrome or leak uncaught errors', () async {
      final uncaughtErrors = <Object>[];
      Object? caughtError;
      await runZonedGuarded(
        () async {
          try {
            await chromeLauncher.launch(
              'example_url',
              skipCheck: true,
              cancel: Future<void>.value(),
            );
          } on Object catch (error) {
            caughtError = error;
          }
          await pumpEventQueue();
        },
        (Object error, _) {
          uncaughtErrors.add(error);
        },
      );

      expect(caughtError, isA<StateError>());
      expect(uncaughtErrors, isEmpty);
      expect(processManager, hasNoRemainingExpectations);
    });

    test(
      'ChromiumLauncher.launch cancels while waiting for DevTools listening without retrying',
      () async {
        final process = _ControllableProcess(pid: 2470);
        addChromeProcessCommand(process);
        final cancelCompleter = Completer<void>();
        final uncaughtErrors = <Object>[];
        Object? caughtError;

        await runZonedGuarded(
          () async {
            final Future<Chromium> launchFuture = chromeLauncher.launch(
              'example_url',
              skipCheck: true,
              cancel: cancelCompleter.future,
            );
            await pumpEventQueue();
            cancelCompleter.complete();
            try {
              await launchFuture;
            } on Object catch (error) {
              caughtError = error;
            }
            await pumpEventQueue();
          },
          (Object error, _) {
            uncaughtErrors.add(error);
          },
        );

        expect(caughtError, isA<StateError>());
        expect(uncaughtErrors, isEmpty);
        expect(process.signals, contains(io.ProcessSignal.sigterm));
        expect(processManager, hasNoRemainingExpectations);
      },
    );

    test('ChromiumLauncher.launch with cancel completing during _processManager.start terminates Chrome with no uncaught errors', () async {
      final process = _ControllableProcess(pid: 2473);
      addTearDown(process.exit);
      final cancelCompleter = Completer<void>();
      processManager.addCommand(
        FakeCommand(
          command: const <String>[
            'example_chrome',
            '--user-data-dir=/.tmp_rand0/flutter_tools_chrome_device.rand0',
            '--remote-debugging-port=0',
            ...kChromeArgs,
            'example_url',
          ],
          process: process,
          onRun: (_) {
            cancelCompleter.complete();
          },
        ),
      );
      final uncaughtErrors = <Object>[];
      Object? caughtError;

      await runZonedGuarded(
        () async {
          try {
            await chromeLauncher.launch(
              'example_url',
              skipCheck: true,
              cancel: cancelCompleter.future,
            );
          } on Object catch (error) {
            caughtError = error;
          }
          await pumpEventQueue();
        },
        (Object error, _) {
          uncaughtErrors.add(error);
        },
      );

      expect(caughtError, isA<StateError>());
      expect(uncaughtErrors, isEmpty);
      expect(process.signals, contains(io.ProcessSignal.sigterm));
      expect(processManager, hasNoRemainingExpectations);
    });

    test('ChromiumLauncher.launch canceled during verbose chrome --version does not create userDataDir', () async {
      final versionCompleter = Completer<void>();
      processManager.addCommand(
        FakeCommand(
          command: const <String>['example_chrome', '--version'],
          stdout: 'Google Chrome 130.0.0.0\n',
          completer: versionCompleter,
        ),
      );
      final verboseLauncher = ChromiumLauncher(
        fileSystem: fileSystem,
        platform: platform,
        processManager: processManager,
        operatingSystemUtils: operatingSystemUtils,
        browserFinder: findChromeExecutable,
        logger: BufferLogger.test(verbose: true),
      );
      final cancelCompleter = Completer<void>();

      Object? caughtError;
      final Future<void> launchFuture = verboseLauncher
          .launch('example_url', skipCheck: true, cancel: cancelCompleter.future)
          .then<void>((_) {}, onError: (Object error) => caughtError = error);

      await pumpEventQueue();
      cancelCompleter.complete();
      versionCompleter.complete();
      await launchFuture;

      expect(caughtError, isA<StateError>());
      expect(fileSystem.systemTempDirectory.listSync(), isEmpty);
      expect(processManager, hasNoRemainingExpectations);
    });

    test(
      'ChromiumLauncher.connect cancels immediately while getTabs is pending and closes Chrome',
      () async {
        final uncaughtErrors = <Object>[];
        Object? caughtError;
        late _ControllableProcess process;

        await runZonedGuarded(
          () async {
            process = _ControllableProcess(pid: 2471);
            final hangingConnection = _HangingGetTabsChromeConnection();
            final chrome = Chromium(
              0,
              hangingConnection,
              chromiumLauncher: chromeLauncher,
              process: process,
              logger: testLogger,
            );
            final cancelCompleter = Completer<void>();
            final Future<Chromium> connectFuture = chromeLauncher.connect(
              chrome,
              false,
              cancel: cancelCompleter.future,
            );
            await pumpEventQueue();
            cancelCompleter.complete();
            try {
              await connectFuture;
            } on Object catch (error) {
              caughtError = error;
            }
            // Completing the abandoned getTabs future with an error must not leak.
            hangingConnection.getTabsCompleter.completeError(
              const io.SocketException('late error'),
            );
            await pumpEventQueue();
          },
          (Object error, _) {
            uncaughtErrors.add(error);
          },
        );

        expect(caughtError, isA<StateError>());
        expect(uncaughtErrors, isEmpty);
        expect(chromeLauncher.currentCompleter.isCompleted, isFalse);
        expect(process.signals, contains(io.ProcessSignal.sigterm));
      },
    );

    test('ChromiumLauncher.connect with pre-completed cancel closes Chrome without completing currentCompleter', () async {
      final process = _ControllableProcess(pid: 2472);
      final chrome = Chromium(
        0,
        FakeChromeConnectionWithTab(),
        chromiumLauncher: chromeLauncher,
        process: process,
        logger: testLogger,
      );

      await expectLater(
        () => chromeLauncher.connect(chrome, false, cancel: Future<void>.value()),
        throwsStateError,
      );
      expect(chromeLauncher.currentCompleter.isCompleted, isFalse);
      expect(process.signals, contains(io.ProcessSignal.sigterm));
    });
  });

  group('findChromeExecutable on linux', () {
    final Platform linux = FakePlatform(environment: <String, String>{});

    test('returns google-chrome when it can be run', () {
      expect(findChromeExecutable(linux, fileSystem, processManager), kLinuxExecutable);
    });

    test('prefers chromium over chromium-browser when google-chrome cannot be run', () {
      processManager.excludedExecutables = <String>{kLinuxExecutable};

      expect(findChromeExecutable(linux, fileSystem, processManager), 'chromium');
    });

    test('returns chromium-browser when google-chrome and chromium cannot be run', () {
      processManager.excludedExecutables = <String>{kLinuxExecutable, 'chromium'};

      expect(findChromeExecutable(linux, fileSystem, processManager), 'chromium-browser');
    });

    test('returns google-chrome when no browser can be run', () {
      processManager.excludedExecutables = <String>{kLinuxExecutable, ...kLinuxChromiumExecutables};

      expect(findChromeExecutable(linux, fileSystem, processManager), kLinuxExecutable);
    });

    test('returns $kChromeEnvironment when it is set', () {
      processManager.excludedExecutables = <String>{kLinuxExecutable};

      expect(
        findChromeExecutable(
          FakePlatform(environment: <String, String>{kChromeEnvironment: '/opt/chrome/chrome'}),
          fileSystem,
          processManager,
        ),
        '/opt/chrome/chrome',
      );
    });
  });
}

/// Fake chrome connection that fails to get tabs a few times.
class FakeChromeConnection extends Fake implements ChromeConnection {
  /// Create a connection that throws a connection exception on first
  /// [maxRetries] calls to [getTabs].
  /// If [maxRetries] is `null`, [getTabs] calls never succeed.
  FakeChromeConnection({this.maxRetries, Object? error}) : _retries = 0 {
    this.error =
        error ??
        ConnectionException(
          formatException: const FormatException('incorrect format'),
          responseStatus: 'OK,',
          responseBody: '<html> ...',
        );
  }

  final tabs = <ChromeTab>[];
  final int? maxRetries;
  int _retries;
  late final Object error;

  @override
  Future<ChromeTab?> getTab(bool Function(ChromeTab tab) accept, {Duration? retryFor}) async {
    return tabs.firstWhere(accept);
  }

  @override
  Future<List<ChromeTab>> getTabs({Duration? retryFor}) async {
    _retries++;
    if (maxRetries == null || _retries < maxRetries!) {
      // ignore: only_throw_errors -- This is fine for an ad-hoc test.
      throw error;
    }
    return tabs;
  }

  @override
  void close() {}
}

typedef OnSendCommand = void Function(String);

/// Fake chrome connection that returns a tab.
class FakeChromeConnectionWithTab extends Fake implements ChromeConnection {
  FakeChromeConnectionWithTab({
    OnSendCommand? onSendCommand,
    this.onGetTab,
    bool throwWebSocketException = false,
    bool hangBrowserClose = false,
    this.hangGetTab = false,
  }) : _tab = FakeChromeTab(onSendCommand, throwWebSocketException, hangBrowserClose);

  final FakeChromeTab _tab;
  void Function()? onGetTab;
  bool throwSocketExceptions = false;
  final bool hangGetTab;

  @override
  Future<ChromeTab?> getTab(bool Function(ChromeTab tab) accept, {Duration? retryFor}) async {
    onGetTab?.call();
    if (throwSocketExceptions) {
      throw const io.SocketException('test');
    }
    if (hangGetTab) {
      // Simulate a Chrome that is alive but never answers.
      return Completer<ChromeTab?>().future;
    }
    return _tab;
  }

  @override
  Future<List<ChromeTab>> getTabs({Duration? retryFor}) async {
    if (throwSocketExceptions) {
      throw const io.SocketException('test');
    }
    return <ChromeTab>[_tab];
  }

  @override
  void close() {}
}

class FakeChromeTab extends Fake implements ChromeTab {
  FakeChromeTab(this.onSendCommand, this.throwWebSocketException, this.hangBrowserClose);

  final OnSendCommand? onSendCommand;
  final bool throwWebSocketException;
  final bool hangBrowserClose;

  @override
  Future<WipConnection> connect({Function? onError}) async {
    return FakeWipConnection(onSendCommand, throwWebSocketException, hangBrowserClose);
  }
}

class FakeWipConnection extends Fake implements WipConnection {
  FakeWipConnection(this.onSendCommand, this.throwWebSocketException, this.hangBrowserClose);

  final OnSendCommand? onSendCommand;
  final bool throwWebSocketException;
  final bool hangBrowserClose;

  @override
  Future<WipResponse> sendCommand(String method, [Map<String, dynamic>? params]) {
    onSendCommand?.call(method);
    if (hangBrowserClose && method == 'Browser.close') {
      // Simulate Chrome exiting before its Browser.close reply arrives,
      // so the pending future in webkit_inspection_protocol never completes.
      return Completer<WipResponse>().future;
    }
    return Future<WipResponse>.value(
      WipResponse(<String, dynamic>{'id': 0, 'result': <String, dynamic>{}}),
    );
  }

  @override
  Future<void> close() async {
    if (throwWebSocketException) {
      throw const io.WebSocketException('test');
    }
  }
}

class _FailOnFindFreePortOperatingSystemUtils extends FakeOperatingSystemUtils {
  @override
  Future<int> findFreePort({bool ipv6 = false}) async {
    throw StateError(
      'OperatingSystemUtils.findFreePort should not be called when port-0 binding is used',
    );
  }
}

class _ControllableProcess extends FakeProcess {
  _ControllableProcess({super.pid});

  final _stdoutController = StreamController<List<int>>();
  final _stderrController = StreamController<List<int>>();
  final _exitCompleter = Completer<int>();

  @override
  Stream<List<int>> get stdout => _stdoutController.stream;

  @override
  Stream<List<int>> get stderr => _stderrController.stream;

  @override
  Future<int> get exitCode => _exitCompleter.future;

  @override
  bool kill([io.ProcessSignal signal = io.ProcessSignal.sigterm]) {
    super.kill(signal);
    exit(15);
    return true;
  }

  void emitStdout(String line) {
    _stdoutController.add(utf8.encode('$line\n'));
  }

  void emitStderr(String line) {
    _stderrController.add(utf8.encode('$line\n'));
  }

  void exit([int code = 0]) {
    if (!_exitCompleter.isCompleted) {
      unawaited(_stdoutController.close());
      unawaited(_stderrController.close());
      _exitCompleter.complete(code);
    }
  }
}

class _HangingGetTabsChromeConnection extends Fake implements ChromeConnection {
  final getTabsCompleter = Completer<List<ChromeTab>>();

  @override
  Future<List<ChromeTab>> getTabs({Duration? retryFor}) => getTabsCompleter.future;

  @override
  void close() {}
}
