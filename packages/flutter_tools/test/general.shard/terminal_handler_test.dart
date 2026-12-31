// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:file_testing/file_testing.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/dds.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/signals.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/build_system/tools/shader_compiler.dart';
import 'package:flutter_tools/src/compile.dart';
import 'package:flutter_tools/src/convert.dart';
import 'package:flutter_tools/src/devfs.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/isolated/web_flutter_device.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/resident_runner.dart';
import 'package:flutter_tools/src/vmservice.dart';
import 'package:test/fake.dart';
import 'package:vm_service/vm_service.dart' as vm_service;

import '../src/common.dart';
import '../src/fake_vm_services.dart';
import '../src/fakes.dart';
import 'resident_runner_helpers.dart'
    show TestFlutterDeviceContext, TestFlutterDeviceFactoryContext;

final fakeUnpausedIsolate = vm_service.Isolate(
  id: '1',
  pauseEvent: vm_service.Event(kind: vm_service.EventKind.kResume, timestamp: 0),
  breakpoints: <vm_service.Breakpoint>[],
  extensionRPCs: <String>[],
  libraries: <vm_service.LibraryRef>[
    vm_service.LibraryRef(id: '1', uri: 'file:///hello_world/main.dart', name: ''),
  ],
  livePorts: 0,
  name: 'test',
  number: '1',
  pauseOnExit: false,
  runnable: true,
  startTime: 0,
  isSystemIsolate: false,
  isolateFlags: <vm_service.IsolateFlag>[],
);

final fakeFlutterView = FlutterView(id: 'a', uiIsolate: fakeUnpausedIsolate);

final listViews = FakeVmServiceRequest(
  method: kListViewsMethod,
  jsonResponse: <String, Object>{
    'views': <Object>[fakeFlutterView.toJson()],
  },
);

final fakeFlutterViewWithoutIsolate = FlutterView(id: 'a', uiIsolate: null);

final listViewsWithoutIsolate = FakeVmServiceRequest(
  method: kListViewsMethod,
  jsonResponse: <String, Object>{
    'views': <Object>[fakeFlutterViewWithoutIsolate.toJson()],
  },
);

void main() {
  test('keyboard input handling single help character', () async {
    final testRunner = TestRunner();
    final Logger logger = BufferLogger.test();
    final signals = Signals.test();
    final terminal = Terminal.test();
    final fs = MemoryFileSystem.test();
    final processInfo = ProcessInfo.test(fs);
    final terminalHandler = TerminalHandler(
      testRunner,
      logger: logger,
      signals: signals,
      terminal: terminal,
      processInfo: processInfo,
      reportReady: false,
    );

    expect(testRunner.hasHelpBeenPrinted, false);
    await terminalHandler.processTerminalInput('h');
    expect(testRunner.hasHelpBeenPrinted, true);
  });

  test('keyboard input handling help character surrounded with newlines', () async {
    final testRunner = TestRunner();
    final Logger logger = BufferLogger.test();
    final signals = Signals.test();
    final terminal = Terminal.test();
    final fs = MemoryFileSystem.test();
    final processInfo = ProcessInfo.test(fs);
    final terminalHandler = TerminalHandler(
      testRunner,
      logger: logger,
      signals: signals,
      terminal: terminal,
      processInfo: processInfo,
      reportReady: false,
    );

    expect(testRunner.hasHelpBeenPrinted, false);
    await terminalHandler.processTerminalInput('\nh\n');
    expect(testRunner.hasHelpBeenPrinted, true);
  });

  group('keycode verification, brought to you by the letter', () {
    test('a, can handle trailing newlines', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(
        <FakeVmServiceRequest>[],
        supportsServiceProtocol: false,
      );
      await terminalHandler.processTerminalInput('a\n');

      expect(terminalHandler.lastReceivedCommand, 'a');
    });

    test('n, can handle trailing only newlines', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[]);
      await terminalHandler.processTerminalInput('\n\n');

      expect(terminalHandler.lastReceivedCommand, '');
    });

    test('a - debugToggleProfileWidgetBuilds', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.profileWidgetBuilds',
          args: <String, Object>{'isolateId': '1'},
          jsonResponse: <String, Object>{'enabled': 'false'},
        ),
        const FakeVmServiceRequest(
          method: 'ext.flutter.profileWidgetBuilds',
          args: <String, Object>{'isolateId': '1', 'enabled': 'true'},
          jsonResponse: <String, Object>{'enabled': 'true'},
        ),
      ]);

      await terminalHandler.processTerminalInput('a');
    });

    test('a - debugToggleProfileWidgetBuilds with web target', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.profileWidgetBuilds',
          args: <String, Object>{'isolateId': '1'},
          jsonResponse: <String, Object>{'enabled': 'false'},
        ),
        const FakeVmServiceRequest(
          method: 'ext.flutter.profileWidgetBuilds',
          args: <String, Object>{'isolateId': '1', 'enabled': 'true'},
          jsonResponse: <String, Object>{'enabled': 'true'},
        ),
      ], web: true);

      await terminalHandler.processTerminalInput('a');
    });

    test('a - debugToggleProfileWidgetBuilds without service protocol is skipped', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(
        <FakeVmServiceRequest>[],
        supportsServiceProtocol: false,
      );

      await terminalHandler.processTerminalInput('a');
    });

    test('b - debugToggleBrightness', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.brightnessOverride',
          args: <String, Object>{'isolateId': '1'},
          jsonResponse: <String, Object>{'value': 'Brightness.light'},
        ),
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.brightnessOverride',
          args: <String, Object>{'isolateId': '1', 'value': 'Brightness.dark'},
          jsonResponse: <String, Object>{'value': 'Brightness.dark'},
        ),
      ]);
      await terminalHandler.processTerminalInput('b');

      expect(terminalHandler.logger.statusText, contains('Changed brightness to Brightness.dark'));
    });

    test('b - debugToggleBrightness with web target', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.brightnessOverride',
          args: <String, Object>{'isolateId': '1'},
          jsonResponse: <String, Object>{'value': 'Brightness.light'},
        ),
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.brightnessOverride',
          args: <String, Object>{'isolateId': '1', 'value': 'Brightness.dark'},
          jsonResponse: <String, Object>{'value': 'Brightness.dark'},
        ),
      ], web: true);
      await terminalHandler.processTerminalInput('b');

      expect(terminalHandler.logger.statusText, contains('Changed brightness to Brightness.dark'));
    });

    test('b - debugToggleBrightness without service protocol is skipped', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(
        <FakeVmServiceRequest>[],
        supportsServiceProtocol: false,
      );

      await terminalHandler.processTerminalInput('b');
    });

    test('d,D - detach', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[]);
      final runner = terminalHandler.residentRunner as FakeResidentRunner;
      await terminalHandler.processTerminalInput('d');

      expect(runner.calledDetach, true);
      runner.calledDetach = false;

      await terminalHandler.processTerminalInput('D');

      expect(runner.calledDetach, true);
    });

    test('h,H,? - printHelp', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[]);
      final runner = terminalHandler.residentRunner as FakeResidentRunner;
      await terminalHandler.processTerminalInput('h');

      expect(runner.calledPrintWithDetails, true);
      runner.calledPrintWithDetails = false;

      await terminalHandler.processTerminalInput('H');

      expect(runner.calledPrintWithDetails, true);
      runner.calledPrintWithDetails = false;

      await terminalHandler.processTerminalInput('?');

      expect(runner.calledPrintWithDetails, true);
    });

    test('i - debugToggleWidgetInspector', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.inspector.show',
          args: <String, Object>{'isolateId': '1'},
        ),
      ]);

      await terminalHandler.processTerminalInput('i');
    });

    test('i - debugToggleWidgetInspector with web target', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.inspector.show',
          args: <String, Object>{'isolateId': '1'},
        ),
      ], web: true);

      await terminalHandler.processTerminalInput('i');
    });

    test('i - debugToggleWidgetInspector without service protocol is skipped', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(
        <FakeVmServiceRequest>[],
        supportsServiceProtocol: false,
      );

      await terminalHandler.processTerminalInput('i');
    });

    test('I - debugToggleInvertOversizedImages', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.invertOversizedImages',
          args: <String, Object>{'isolateId': '1'},
        ),
      ]);
      await terminalHandler.processTerminalInput('I');
    });

    test('I - debugToggleInvertOversizedImages with web target', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.invertOversizedImages',
          args: <String, Object>{'isolateId': '1'},
        ),
      ], web: true);
      await terminalHandler.processTerminalInput('I');
    });

    test('I - debugToggleInvertOversizedImages without service protocol is skipped', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(
        <FakeVmServiceRequest>[],
        supportsServiceProtocol: false,
      );
      await terminalHandler.processTerminalInput('I');
    });

    test('I - debugToggleInvertOversizedImages in profile mode is skipped', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(
        <FakeVmServiceRequest>[],
        buildMode: BuildMode.profile,
      );
      await terminalHandler.processTerminalInput('I');
    });

    test('L - debugDumpLayerTree', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.debugDumpLayerTree',
          args: <String, Object>{'isolateId': '1'},
          jsonResponse: <String, Object>{'data': 'LAYER TREE'},
        ),
      ]);
      await terminalHandler.processTerminalInput('L');

      expect(terminalHandler.logger.statusText, contains('LAYER TREE'));
    });

    test('L - debugDumpLayerTree with web target', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.debugDumpLayerTree',
          args: <String, Object>{'isolateId': '1'},
          jsonResponse: <String, Object>{'data': 'LAYER TREE'},
        ),
      ], web: true);
      await terminalHandler.processTerminalInput('L');

      expect(terminalHandler.logger.statusText, contains('LAYER TREE'));
    });

    test('L - debugDumpLayerTree with service protocol and profile mode is skipped', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(
        <FakeVmServiceRequest>[],
        buildMode: BuildMode.profile,
      );
      await terminalHandler.processTerminalInput('L');
    });

    test('L - debugDumpLayerTree without service protocol is skipped', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(
        <FakeVmServiceRequest>[],
        supportsServiceProtocol: false,
      );
      await terminalHandler.processTerminalInput('L');
    });

    test('f - debugDumpFocusTree', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.debugDumpFocusTree',
          args: <String, Object>{'isolateId': '1'},
          jsonResponse: <String, Object>{'data': 'FOCUS TREE'},
        ),
      ]);
      await terminalHandler.processTerminalInput('f');

      expect(terminalHandler.logger.statusText, contains('FOCUS TREE'));
    });

    test('f - debugDumpLayerTree with web target', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.debugDumpFocusTree',
          args: <String, Object>{'isolateId': '1'},
          jsonResponse: <String, Object>{'data': 'FOCUS TREE'},
        ),
      ], web: true);
      await terminalHandler.processTerminalInput('f');

      expect(terminalHandler.logger.statusText, contains('FOCUS TREE'));
    });

    test('f - debugDumpFocusTree with service protocol and profile mode is skipped', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(
        <FakeVmServiceRequest>[],
        buildMode: BuildMode.profile,
      );
      await terminalHandler.processTerminalInput('f');
    });

    test('f - debugDumpFocusTree without service protocol is skipped', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(
        <FakeVmServiceRequest>[],
        supportsServiceProtocol: false,
      );
      await terminalHandler.processTerminalInput('f');
    });

    test('debugDump* with null vmService does not crash', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(
        <FakeVmServiceRequest>[],
        nullVmService: true,
      );
      expect(await terminalHandler.residentRunner.debugDumpApp(), isFalse);
      expect(await terminalHandler.residentRunner.debugDumpRenderTree(), isFalse);
      expect(await terminalHandler.residentRunner.debugDumpLayerTree(), isFalse);
      expect(await terminalHandler.residentRunner.debugDumpFocusTree(), isFalse);
      expect(
        await terminalHandler.residentRunner.debugDumpSemanticsTreeInTraversalOrder(),
        isFalse,
      );
      expect(
        await terminalHandler.residentRunner.debugDumpSemanticsTreeInInverseHitTestOrder(),
        isFalse,
      );
    });

    test('debugDump* with null uiIsolate does not crash', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[
        for (var i = 0; i < 6; i++) listViewsWithoutIsolate,
      ]);
      expect(await terminalHandler.residentRunner.debugDumpApp(), isFalse);
      expect(await terminalHandler.residentRunner.debugDumpRenderTree(), isFalse);
      expect(await terminalHandler.residentRunner.debugDumpLayerTree(), isFalse);
      expect(await terminalHandler.residentRunner.debugDumpFocusTree(), isFalse);
      expect(
        await terminalHandler.residentRunner.debugDumpSemanticsTreeInTraversalOrder(),
        isFalse,
      );
      expect(
        await terminalHandler.residentRunner.debugDumpSemanticsTreeInInverseHitTestOrder(),
        isFalse,
      );
    });

    test('debugDump* in profile mode dumps supported trees and skips debug-only trees', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.debugDumpApp',
          args: <String, Object>{'isolateId': '1'},
          jsonResponse: <String, Object>{'data': 'WIDGET DATA'},
        ),
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.debugDumpRenderTree',
          args: <String, Object>{'isolateId': '1'},
          jsonResponse: <String, Object>{'data': 'RENDER DATA'},
        ),
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.debugDumpSemanticsTreeInTraversalOrder',
          args: <String, Object>{'isolateId': '1'},
          jsonResponse: <String, Object>{'data': 'SEMANTICS DATA 1'},
        ),
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.debugDumpSemanticsTreeInInverseHitTestOrder',
          args: <String, Object>{'isolateId': '1'},
          jsonResponse: <String, Object>{'data': 'SEMANTICS DATA 2'},
        ),
      ], buildMode: BuildMode.profile);
      expect(await terminalHandler.residentRunner.debugDumpApp(), isTrue);
      expect(await terminalHandler.residentRunner.debugDumpRenderTree(), isTrue);
      expect(await terminalHandler.residentRunner.debugDumpSemanticsTreeInTraversalOrder(), isTrue);
      expect(
        await terminalHandler.residentRunner.debugDumpSemanticsTreeInInverseHitTestOrder(),
        isTrue,
      );
      expect(await terminalHandler.residentRunner.debugDumpLayerTree(), isFalse);
      expect(await terminalHandler.residentRunner.debugDumpFocusTree(), isFalse);
    });

    test('o,O - debugTogglePlatform', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[
        // Request 1.
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.platformOverride',
          args: <String, Object>{'isolateId': '1'},
          jsonResponse: <String, Object>{'value': 'iOS'},
        ),
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.platformOverride',
          args: <String, Object>{'isolateId': '1', 'value': 'windows'},
          jsonResponse: <String, Object>{'value': 'windows'},
        ),
        // Request 2.
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.platformOverride',
          args: <String, Object>{'isolateId': '1'},
          jsonResponse: <String, Object>{'value': 'android'},
        ),
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.platformOverride',
          args: <String, Object>{'isolateId': '1', 'value': 'iOS'},
          jsonResponse: <String, Object>{'value': 'iOS'},
        ),
      ]);
      await terminalHandler.processTerminalInput('o');
      await terminalHandler.processTerminalInput('O');

      expect(terminalHandler.logger.statusText, contains('Switched operating system to windows'));
      expect(terminalHandler.logger.statusText, contains('Switched operating system to iOS'));
    });

    test('o,O - debugTogglePlatform with web target', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[
        // Request 1.
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.platformOverride',
          args: <String, Object>{'isolateId': '1'},
          jsonResponse: <String, Object>{'value': 'iOS'},
        ),
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.platformOverride',
          args: <String, Object>{'isolateId': '1', 'value': 'windows'},
          jsonResponse: <String, Object>{'value': 'windows'},
        ),
        // Request 2.
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.platformOverride',
          args: <String, Object>{'isolateId': '1'},
          jsonResponse: <String, Object>{'value': 'android'},
        ),
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.platformOverride',
          args: <String, Object>{'isolateId': '1', 'value': 'iOS'},
          jsonResponse: <String, Object>{'value': 'iOS'},
        ),
      ], web: true);
      await terminalHandler.processTerminalInput('o');
      await terminalHandler.processTerminalInput('O');

      expect(terminalHandler.logger.statusText, contains('Switched operating system to windows'));
      expect(terminalHandler.logger.statusText, contains('Switched operating system to iOS'));
    });

    test('o,O - debugTogglePlatform without service protocol is skipped', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(
        <FakeVmServiceRequest>[],
        supportsServiceProtocol: false,
      );
      await terminalHandler.processTerminalInput('o');
      await terminalHandler.processTerminalInput('O');
    });

    test('o,O - debugTogglePlatform with null vmService does not crash', () async {
      for (final key in <String>['o', 'O']) {
        final TerminalHandler terminalHandler = setUpTerminalHandler(
          <FakeVmServiceRequest>[],
          nullVmService: true,
        );
        await terminalHandler.processTerminalInput(key);

        expect(
          terminalHandler.logger.statusText,
          contains('Platform toggle is not supported for this device.'),
          reason: 'Expected message when pressing "$key"',
        );
      }
    });

    test('p - debugToggleDebugPaintSizeEnabled', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.debugPaint',
          args: <String, Object>{'isolateId': '1'},
        ),
      ]);
      await terminalHandler.processTerminalInput('p');
    });

    test('p - debugToggleDebugPaintSizeEnabled with web target', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.debugPaint',
          args: <String, Object>{'isolateId': '1'},
        ),
      ], web: true);
      await terminalHandler.processTerminalInput('p');
    });

    test('p - debugToggleDebugPaintSizeEnabled without service protocol is skipped', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(
        <FakeVmServiceRequest>[],
        supportsServiceProtocol: false,
      );
      await terminalHandler.processTerminalInput('p');
    });

    test('P - debugTogglePerformanceOverlayOverride', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.showPerformanceOverlay',
          args: <String, Object>{'isolateId': '1'},
        ),
      ]);
      await terminalHandler.processTerminalInput('P');
    });

    test('P - debugTogglePerformanceOverlayOverride with web target is skipped ', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(
        <FakeVmServiceRequest>[],
        web: true,
      );
      await terminalHandler.processTerminalInput('P');
    });

    test(
      'P - debugTogglePerformanceOverlayOverride without service protocol is skipped ',
      () async {
        final TerminalHandler terminalHandler = setUpTerminalHandler(
          <FakeVmServiceRequest>[],
          supportsServiceProtocol: false,
        );
        await terminalHandler.processTerminalInput('P');
      },
    );

    test('S - debugDumpSemanticsTreeInTraversalOrder', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.debugDumpSemanticsTreeInTraversalOrder',
          args: <String, Object>{'isolateId': '1'},
          jsonResponse: <String, Object>{'data': 'SEMANTICS DATA'},
        ),
      ]);
      await terminalHandler.processTerminalInput('S');

      expect(terminalHandler.logger.statusText, contains('SEMANTICS DATA'));
    });

    test('S - debugDumpSemanticsTreeInTraversalOrder with web target', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.debugDumpSemanticsTreeInTraversalOrder',
          args: <String, Object>{'isolateId': '1'},
          jsonResponse: <String, Object>{'data': 'SEMANTICS DATA'},
        ),
      ], web: true);
      await terminalHandler.processTerminalInput('S');

      expect(terminalHandler.logger.statusText, contains('SEMANTICS DATA'));
    });

    test(
      'S - debugDumpSemanticsTreeInTraversalOrder without service protocol is skipped',
      () async {
        final TerminalHandler terminalHandler = setUpTerminalHandler(
          <FakeVmServiceRequest>[],
          supportsServiceProtocol: false,
        );
        await terminalHandler.processTerminalInput('S');
      },
    );

    test('U - debugDumpSemanticsTreeInInverseHitTestOrder', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.debugDumpSemanticsTreeInInverseHitTestOrder',
          args: <String, Object>{'isolateId': '1'},
          jsonResponse: <String, Object>{'data': 'SEMANTICS DATA'},
        ),
      ]);
      await terminalHandler.processTerminalInput('U');

      expect(terminalHandler.logger.statusText, contains('SEMANTICS DATA'));
    });

    test('U - debugDumpSemanticsTreeInInverseHitTestOrder with web target', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.debugDumpSemanticsTreeInInverseHitTestOrder',
          args: <String, Object>{'isolateId': '1'},
          jsonResponse: <String, Object>{'data': 'SEMANTICS DATA'},
        ),
      ], web: true);
      await terminalHandler.processTerminalInput('U');

      expect(terminalHandler.logger.statusText, contains('SEMANTICS DATA'));
    });

    test(
      'U - debugDumpSemanticsTreeInInverseHitTestOrder without service protocol is skipped',
      () async {
        final TerminalHandler terminalHandler = setUpTerminalHandler(
          <FakeVmServiceRequest>[],
          supportsServiceProtocol: false,
        );
        await terminalHandler.processTerminalInput('U');
      },
    );

    test('t,T - debugDumpRenderTree', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.debugDumpRenderTree',
          args: <String, Object>{'isolateId': '1'},
          jsonResponse: <String, Object>{'data': 'RENDER DATA 1'},
        ),
        // Request 2.
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.debugDumpRenderTree',
          args: <String, Object>{'isolateId': '1'},
          jsonResponse: <String, Object>{'data': 'RENDER DATA 2'},
        ),
      ]);
      await terminalHandler.processTerminalInput('t');
      await terminalHandler.processTerminalInput('T');

      expect(terminalHandler.logger.statusText, contains('RENDER DATA 1'));
      expect(terminalHandler.logger.statusText, contains('RENDER DATA 2'));
    });

    test('t,T - debugDumpRenderTree with web target', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.debugDumpRenderTree',
          args: <String, Object>{'isolateId': '1'},
          jsonResponse: <String, Object>{'data': 'RENDER DATA 1'},
        ),
        // Request 2.
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.debugDumpRenderTree',
          args: <String, Object>{'isolateId': '1'},
          jsonResponse: <String, Object>{'data': 'RENDER DATA 2'},
        ),
      ], web: true);
      await terminalHandler.processTerminalInput('t');
      await terminalHandler.processTerminalInput('T');

      expect(terminalHandler.logger.statusText, contains('RENDER DATA 1'));
      expect(terminalHandler.logger.statusText, contains('RENDER DATA 2'));
    });

    test('t,T - debugDumpRenderTree without service protocol is skipped', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(
        <FakeVmServiceRequest>[],
        supportsServiceProtocol: false,
      );
      await terminalHandler.processTerminalInput('t');
      await terminalHandler.processTerminalInput('T');
    });

    test('w,W - debugDumpApp', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.debugDumpApp',
          args: <String, Object>{'isolateId': '1'},
          jsonResponse: <String, Object>{'data': 'WIDGET DATA 1'},
        ),
        // Request 2.
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.debugDumpApp',
          args: <String, Object>{'isolateId': '1'},
          jsonResponse: <String, Object>{'data': 'WIDGET DATA 2'},
        ),
      ]);
      await terminalHandler.processTerminalInput('w');
      await terminalHandler.processTerminalInput('W');

      expect(terminalHandler.logger.statusText, contains('WIDGET DATA 1'));
      expect(terminalHandler.logger.statusText, contains('WIDGET DATA 2'));
    });

    test('w,W - debugDumpApp with web target', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.debugDumpApp',
          args: <String, Object>{'isolateId': '1'},
          jsonResponse: <String, Object>{'data': 'WIDGET DATA 1'},
        ),
        // Request 2.
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.debugDumpApp',
          args: <String, Object>{'isolateId': '1'},
          jsonResponse: <String, Object>{'data': 'WIDGET DATA 2'},
        ),
      ], web: true);
      await terminalHandler.processTerminalInput('w');
      await terminalHandler.processTerminalInput('W');

      expect(terminalHandler.logger.statusText, contains('WIDGET DATA 1'));
      expect(terminalHandler.logger.statusText, contains('WIDGET DATA 2'));
    });

    test('v - launchDevToolsInBrowser', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[]);
      final runner = terminalHandler.residentRunner as FakeResidentRunner;
      for (final FlutterDevice? device in runner.flutterDevices) {
        expect(device!.device!.dds.calledLaunchDevToolsInBrowser, isFalse);
      }
      await terminalHandler.processTerminalInput('v');
      for (final FlutterDevice? device in runner.flutterDevices) {
        expect(device!.device!.dds.calledLaunchDevToolsInBrowser, isTrue);
      }
    });

    test('v - does not launchDevToolsInBrowser on web in profile mode', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(
        <FakeVmServiceRequest>[],
        web: true,
        buildMode: BuildMode.profile,
      );

      final runner = terminalHandler.residentRunner as FakeResidentRunner;
      final DartDevelopmentService dds = runner.flutterDevices.single.device!.dds;

      expect(dds.calledLaunchDevToolsInBrowser, isFalse);
      await terminalHandler.processTerminalInput('v');
      expect(dds.calledLaunchDevToolsInBrowser, isFalse);
    });

    test('w,W - debugDumpApp without service protocol is skipped', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(
        <FakeVmServiceRequest>[],
        supportsServiceProtocol: false,
      );
      await terminalHandler.processTerminalInput('w');
      await terminalHandler.processTerminalInput('W');
    });

    test('z,Z - debugToggleDebugCheckElevationsEnabled', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.debugCheckElevationsEnabled',
          args: <String, Object>{'isolateId': '1'},
        ),
        // Request 2.
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.debugCheckElevationsEnabled',
          args: <String, Object>{'isolateId': '1'},
        ),
      ]);
      await terminalHandler.processTerminalInput('z');
      await terminalHandler.processTerminalInput('Z');
    });

    test('z,Z - debugToggleDebugCheckElevationsEnabled with web target', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.debugCheckElevationsEnabled',
          args: <String, Object>{'isolateId': '1'},
        ),
        // Request 2.
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.debugCheckElevationsEnabled',
          args: <String, Object>{'isolateId': '1'},
        ),
      ], web: true);
      await terminalHandler.processTerminalInput('z');
      await terminalHandler.processTerminalInput('Z');
    });

    test(
      'z,Z - debugToggleDebugCheckElevationsEnabled without service protocol is skipped',
      () async {
        final TerminalHandler terminalHandler = setUpTerminalHandler(
          <FakeVmServiceRequest>[],
          supportsServiceProtocol: false,
        );
        await terminalHandler.processTerminalInput('z');
        await terminalHandler.processTerminalInput('Z');
      },
    );

    test('q,Q - exit', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[]);
      final runner = terminalHandler.residentRunner as FakeResidentRunner;
      await terminalHandler.processTerminalInput('q');

      expect(runner.calledExit, true);
      runner.calledExit = false;

      await terminalHandler.processTerminalInput('Q');

      expect(runner.calledExit, true);
    });

    test('r - hotReload unsupported', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(
        <FakeVmServiceRequest>[],
        supportsHotReload: false,
      );
      await terminalHandler.processTerminalInput('r');
    });

    test('R - hotRestart unsupported', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(
        <FakeVmServiceRequest>[],
        supportsRestart: false,
      );
      await terminalHandler.processTerminalInput('R');
    });

    test('R - hotRestart allowed when supportsRestart is true even if hotMode is false', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[]);
      final runner = terminalHandler.residentRunner as FakeResidentRunner
        ..hotMode = false
        ..reloadIsRestart = false;

      await terminalHandler.processTerminalInput('R');

      expect(runner.calledRestart, true);
    });

    test('r - hotReload', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[]);
      final runner = terminalHandler.residentRunner as FakeResidentRunner;

      await terminalHandler.processTerminalInput('r');

      expect(runner.calledReload, true);
      expect(runner.calledRestart, false);
    });

    test('r - reloadIsRestart when canHotReload is false (web --no-hot case)', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(
        <FakeVmServiceRequest>[],
        supportsHotReload: false,
      );
      final runner = terminalHandler.residentRunner as FakeResidentRunner;
      runner.reloadIsRestart = true;

      await terminalHandler.processTerminalInput('r');

      // When reloadIsRestart is true, 'r' should still trigger a restart
      // even though canHotReload is false
      expect(runner.calledReload, false);
      expect(runner.calledRestart, true);
    });

    test('R - hotRestart', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[]);
      final runner = terminalHandler.residentRunner as FakeResidentRunner;

      await terminalHandler.processTerminalInput('R');

      expect(runner.calledReload, false);
      expect(runner.calledRestart, true);
    });

    test('r - hotReload with non-fatal error', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(
        <FakeVmServiceRequest>[],
        reloadExitCode: 1,
      );
      final runner = terminalHandler.residentRunner as FakeResidentRunner;

      await terminalHandler.processTerminalInput('r');

      expect(runner.calledReload, true);
      expect(runner.calledRestart, false);
      expect(
        terminalHandler.logger.statusText,
        contains('Try again after fixing the above error(s).'),
      );
    });

    test('R - hotRestart with non-fatal error', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(
        <FakeVmServiceRequest>[],
        reloadExitCode: 1,
      );
      final runner = terminalHandler.residentRunner as FakeResidentRunner;

      await terminalHandler.processTerminalInput('R');

      expect(runner.calledReload, false);
      expect(runner.calledRestart, true);
      expect(
        terminalHandler.logger.statusText,
        contains('Try again after fixing the above error(s).'),
      );
    });

    test('r - hotReload with fatal error', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(
        <FakeVmServiceRequest>[],
        reloadExitCode: 1,
        fatalReloadError: true,
      );
      final runner = terminalHandler.residentRunner as FakeResidentRunner;

      await expectLater(() => terminalHandler.processTerminalInput('r'), throwsToolExit());

      expect(runner.calledReload, true);
      expect(runner.calledRestart, false);
    });

    test('R - hotRestart with fatal error', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(
        <FakeVmServiceRequest>[],
        reloadExitCode: 1,
        fatalReloadError: true,
      );
      final runner = terminalHandler.residentRunner as FakeResidentRunner;

      await expectLater(() => terminalHandler.processTerminalInput('R'), throwsToolExit());

      expect(runner.calledReload, false);
      expect(runner.calledRestart, true);
    });

    // Cyrillic keyboard layout support tests (QWERTY → ЙЦУКЕН mapping)
    // Data-driven test approach for better maintainability
    final cyrillicTestCases = <Map<String, Object>>[
      <String, Object>{
        'key': 'к',
        'description': 'hotReload (Cyrillic r)',
        'verify': (FakeResidentRunner runner) {
          expect(runner.calledReload, true);
          expect(runner.calledRestart, false);
        },
      },
      <String, Object>{
        'key': 'К',
        'description': 'hotRestart (Cyrillic R)',
        'verify': (FakeResidentRunner runner) {
          expect(runner.calledReload, false);
          expect(runner.calledRestart, true);
        },
      },
      <String, Object>{
        'key': 'й',
        'description': 'exit (Cyrillic q)',
        'verify': (FakeResidentRunner runner) {
          expect(runner.calledExit, true);
        },
      },
      <String, Object>{
        'key': 'Й',
        'description': 'exit (Cyrillic Q)',
        'verify': (FakeResidentRunner runner) {
          expect(runner.calledExit, true);
        },
      },
      <String, Object>{
        'key': 'в',
        'description': 'detach (Cyrillic d)',
        'verify': (FakeResidentRunner runner) {
          expect(runner.calledDetach, true);
        },
      },
      <String, Object>{
        'key': 'В',
        'description': 'detach (Cyrillic D)',
        'verify': (FakeResidentRunner runner) {
          expect(runner.calledDetach, true);
        },
      },
      <String, Object>{
        'key': 'р',
        'description': 'help (Cyrillic h)',
        'verify': (FakeResidentRunner runner) {
          expect(runner.calledPrintWithDetails, true);
        },
      },
      <String, Object>{
        'key': 'Р',
        'description': 'help (Cyrillic H)',
        'verify': (FakeResidentRunner runner) {
          expect(runner.calledPrintWithDetails, true);
        },
      },
    ];

    for (final testCase in cyrillicTestCases) {
      test('${testCase['key']} - ${testCase['description']}', () async {
        final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[]);
        final runner = terminalHandler.residentRunner as FakeResidentRunner;

        await terminalHandler.processTerminalInput(testCase['key']! as String);

        (testCase['verify']! as void Function(FakeResidentRunner))(runner);
      });
    }

    test('ц - debugDumpApp (Cyrillic w)', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.debugDumpApp',
          args: <String, Object>{'isolateId': '1'},
          jsonResponse: <String, Object>{'data': 'WIDGET DATA CYRILLIC'},
        ),
      ]);

      await terminalHandler.processTerminalInput('ц');

      expect(terminalHandler.logger.statusText, contains('WIDGET DATA CYRILLIC'));
    });
  });

  test('ResidentRunner clears the screen when it should', () async {
    final TerminalHandler terminalHandler = setUpTerminalHandler(
      <FakeVmServiceRequest>[],
      reloadExitCode: 1,
      fatalReloadError: true,
    );
    const message = 'This should be cleared';

    expect(terminalHandler.logger.statusText, equals(''));
    terminalHandler.logger.printStatus(message);
    expect(terminalHandler.logger.statusText, equals('$message\n')); // printStatus makes a newline

    await terminalHandler.processTerminalInput('c');
    expect(terminalHandler.logger.statusText, equals(''));
  });

  test('s, can take screenshot on debug device that supports screenshot', () async {
    final logger = BufferLogger.test();
    final TerminalHandler terminalHandler = setUpTerminalHandler(
      <FakeVmServiceRequest>[
        listViews,
        FakeVmServiceRequest(
          method: 'ext.flutter.debugAllowBanner',
          args: <String, Object?>{'isolateId': fakeUnpausedIsolate.id, 'enabled': 'false'},
        ),
        FakeVmServiceRequest(
          method: 'ext.flutter.debugAllowBanner',
          args: <String, Object?>{'isolateId': fakeUnpausedIsolate.id, 'enabled': 'true'},
        ),
      ],
      logger: logger,
      supportsScreenshot: true,
    );

    await terminalHandler.processTerminalInput('s');

    expect(logger.statusText, contains('Screenshot written to flutter_01.png (0kB)'));
  });

  test(
    's, will not take screenshot on non-web device without screenshot tooling support',
    () async {
      final logger = BufferLogger.test();
      final FileSystem fileSystem = MemoryFileSystem.test();
      final TerminalHandler terminalHandler = setUpTerminalHandler(
        <FakeVmServiceRequest>[],
        logger: logger,
        fileSystem: fileSystem,
      );

      await terminalHandler.processTerminalInput('s');

      expect(logger.statusText, isNot(contains('Screenshot written to')));
    },
  );

  test('s, can take screenshot on debug web device that does not support screenshot', () async {
    final logger = BufferLogger.test();
    final FileSystem fileSystem = MemoryFileSystem.test();
    final TerminalHandler terminalHandler = setUpTerminalHandler(
      <FakeVmServiceRequest>[
        listViews,
        FakeVmServiceRequest(
          method: 'ext.flutter.debugAllowBanner',
          args: <String, Object?>{'isolateId': fakeUnpausedIsolate.id, 'enabled': 'false'},
        ),
        FakeVmServiceRequest(
          method: 'ext.dwds.screenshot',
          args: <String, Object>{},
          jsonResponse: <String, Object>{
            'data': base64.encode(<int>[1, 2, 3, 4]),
          },
        ),
        FakeVmServiceRequest(
          method: 'ext.flutter.debugAllowBanner',
          args: <String, Object?>{'isolateId': fakeUnpausedIsolate.id, 'enabled': 'true'},
        ),
      ],
      logger: logger,
      web: true,
      fileSystem: fileSystem,
    );

    await terminalHandler.processTerminalInput('s');

    expect(logger.statusText, contains('Screenshot written to flutter_01.png (0kB)'));
    expect(fileSystem.currentDirectory.childFile('flutter_01.png').readAsBytesSync(), <int>[
      1,
      2,
      3,
      4,
    ]);
  });

  test('s, can take screenshot on device that does not support service protocol', () async {
    final logger = BufferLogger.test();
    final FileSystem fileSystem = MemoryFileSystem.test();
    final TerminalHandler terminalHandler = setUpTerminalHandler(
      <FakeVmServiceRequest>[],
      logger: logger,
      supportsScreenshot: true,
      supportsServiceProtocol: false,
      fileSystem: fileSystem,
    );

    await terminalHandler.processTerminalInput('s');

    expect(logger.statusText, contains('Screenshot written to flutter_01.png (0kB)'));
    expect(fileSystem.currentDirectory.childFile('flutter_01.png').readAsBytesSync(), <int>[
      1,
      2,
      3,
      4,
    ]);
  });

  test('s, does not take a screenshot on a device that does not support screenshot or the service protocol', () async {
    final logger = BufferLogger.test();
    final FileSystem fileSystem = MemoryFileSystem.test();
    final TerminalHandler terminalHandler = setUpTerminalHandler(
      <FakeVmServiceRequest>[],
      logger: logger,
      supportsServiceProtocol: false,
      fileSystem: fileSystem,
    );

    await terminalHandler.processTerminalInput('s');

    expect(logger.statusText, '\n');
    expect(fileSystem.currentDirectory.childFile('flutter_01.png'), isNot(exists));
  });

  test('s, does not take a screenshot on a web device that does not support screenshot or the service protocol', () async {
    final logger = BufferLogger.test();
    final FileSystem fileSystem = MemoryFileSystem.test();
    final TerminalHandler terminalHandler = setUpTerminalHandler(
      <FakeVmServiceRequest>[],
      logger: logger,
      supportsServiceProtocol: false,
      web: true,
      fileSystem: fileSystem,
    );

    await terminalHandler.processTerminalInput('s');

    expect(logger.statusText, '\n');
    expect(fileSystem.currentDirectory.childFile('flutter_01.png'), isNot(exists));
  });

  test('s, bails taking screenshot on debug device if dwds.screenshot throws RpcError, restoring banner', () async {
    final logger = BufferLogger.test();
    final FileSystem fileSystem = MemoryFileSystem.test();
    final TerminalHandler terminalHandler = setUpTerminalHandler(
      <FakeVmServiceRequest>[
        listViews,
        FakeVmServiceRequest(
          method: 'ext.flutter.debugAllowBanner',
          args: <String, Object?>{'isolateId': fakeUnpausedIsolate.id, 'enabled': 'false'},
        ),
        FakeVmServiceRequest(
          method: 'ext.dwds.screenshot',
          // Failed response,
          error: FakeRPCError(code: vm_service.RPCErrorKind.kInternalError.code),
        ),
        FakeVmServiceRequest(
          method: 'ext.flutter.debugAllowBanner',
          args: <String, Object?>{'isolateId': fakeUnpausedIsolate.id, 'enabled': 'true'},
        ),
      ],
      logger: logger,
      web: true,
      fileSystem: fileSystem,
    );

    await terminalHandler.processTerminalInput('s');

    expect(logger.errorText, contains('Error'));
  });

  test(
    's, bails taking screenshot on debug device if debugAllowBanner during second request',
    () async {
      final logger = BufferLogger.test();
      final FileSystem fileSystem = MemoryFileSystem.test();
      final TerminalHandler terminalHandler = setUpTerminalHandler(
        <FakeVmServiceRequest>[
          listViews,
          FakeVmServiceRequest(
            method: 'ext.flutter.debugAllowBanner',
            args: <String, Object?>{'isolateId': fakeUnpausedIsolate.id, 'enabled': 'false'},
          ),
          FakeVmServiceRequest(
            method: 'ext.flutter.debugAllowBanner',
            args: <String, Object?>{'isolateId': fakeUnpausedIsolate.id, 'enabled': 'true'},
            // Failed response,
            error: FakeRPCError(code: vm_service.RPCErrorKind.kInternalError.code),
          ),
        ],
        logger: logger,
        supportsScreenshot: true,
        fileSystem: fileSystem,
      );

      await terminalHandler.processTerminalInput('s');

      expect(logger.errorText, contains('Error'));
    },
  );

  test('pidfile creation', () {
    final testLogger = BufferLogger.test();
    final Signals signals = _TestSignals(Signals.defaultExitSignals);
    final terminal = Terminal.test();
    final fs = MemoryFileSystem.test();
    final processInfo = ProcessInfo.test(fs);
    final residentRunner = FakeResidentRunner(
      FlutterDevice(
        FakeDevice(),
        context: TestFlutterDeviceContext(
          toolContext: FakeToolContext(
            artifacts: Artifacts.test(),
            fs: fs,
            logger: testLogger,
            processInfo: processInfo,
          ),
        ),
        targetPlatform: .unsupported,
        buildInfo: BuildInfo.debug,
        generator: FakeResidentCompiler(),
        developmentShaderCompiler: const FakeShaderCompiler(),
      ),
      testLogger,
      fs,
    );
    residentRunner
      ..supportsRestart = true
      ..supportsServiceProtocol = true
      ..stayResident = true;

    const filename = 'test.pid';
    final terminalHandler = TerminalHandler(
      residentRunner,
      logger: testLogger,
      signals: signals,
      terminal: terminal,
      processInfo: processInfo,
      reportReady: false,
      pidFile: filename,
    );

    expect(fs.file(filename), isNot(exists));
    terminalHandler.setupTerminal();
    terminalHandler.registerSignalHandlers();
    expect(fs.file(filename), exists);
    terminalHandler.stop();
    expect(fs.file(filename), isNot(exists));
  });

  group('Cyrillic (Russian ЙЦУКЕН) keyboard layout support', () {
    test('к - hotReload unsupported', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(
        <FakeVmServiceRequest>[],
        supportsHotReload: false,
      );
      await terminalHandler.processTerminalInput('к');
    });

    test('К - hotRestart unsupported', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(
        <FakeVmServiceRequest>[],
        supportsRestart: false,
      );
      await terminalHandler.processTerminalInput('К');
    });

    test('к - hotReload', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[]);
      final runner = terminalHandler.residentRunner as FakeResidentRunner;

      await terminalHandler.processTerminalInput('к');

      expect(runner.calledReload, true);
      expect(runner.calledRestart, false);
    });

    test('К - hotRestart', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[]);
      final runner = terminalHandler.residentRunner as FakeResidentRunner;

      await terminalHandler.processTerminalInput('К');

      expect(runner.calledRestart, true);
      expect(runner.calledReload, false);
    });

    test('к - hotReload with non-fatal error', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(
        <FakeVmServiceRequest>[],
        reloadExitCode: 1,
      );
      final runner = terminalHandler.residentRunner as FakeResidentRunner;

      await terminalHandler.processTerminalInput('к');

      expect(runner.calledReload, true);
      expect(runner.calledRestart, false);
      expect(
        terminalHandler.logger.statusText,
        contains('Try again after fixing the above error(s).'),
      );
    });

    test('К - hotRestart with non-fatal error', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(
        <FakeVmServiceRequest>[],
        reloadExitCode: 1,
      );
      final runner = terminalHandler.residentRunner as FakeResidentRunner;

      await terminalHandler.processTerminalInput('К');

      expect(runner.calledReload, false);
      expect(runner.calledRestart, true);
      expect(
        terminalHandler.logger.statusText,
        contains('Try again after fixing the above error(s).'),
      );
    });

    test('к - hotReload with fatal error', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(
        <FakeVmServiceRequest>[],
        reloadExitCode: 1,
        fatalReloadError: true,
      );
      final runner = terminalHandler.residentRunner as FakeResidentRunner;

      await expectLater(() => terminalHandler.processTerminalInput('к'), throwsToolExit());

      expect(runner.calledReload, true);
      expect(runner.calledRestart, false);
    });

    test('К - hotRestart with fatal error', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(
        <FakeVmServiceRequest>[],
        reloadExitCode: 1,
        fatalReloadError: true,
      );
      final runner = terminalHandler.residentRunner as FakeResidentRunner;

      await expectLater(() => terminalHandler.processTerminalInput('К'), throwsToolExit());

      expect(runner.calledReload, false);
      expect(runner.calledRestart, true);
    });

    test('й,Й - exit', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[]);
      final runner = terminalHandler.residentRunner as FakeResidentRunner;
      await terminalHandler.processTerminalInput('й');

      expect(runner.calledExit, true);
      runner.calledExit = false;

      await terminalHandler.processTerminalInput('Й');

      expect(runner.calledExit, true);
    });

    test('ц,Ц - debugDumpApp', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.debugDumpApp',
          args: <String, Object>{'isolateId': '1'},
          jsonResponse: <String, Object>{'data': 'WIDGET DATA 1'},
        ),
        // Request 2.
        listViews,
        const FakeVmServiceRequest(
          method: 'ext.flutter.debugDumpApp',
          args: <String, Object>{'isolateId': '1'},
          jsonResponse: <String, Object>{'data': 'WIDGET DATA 2'},
        ),
      ]);
      await terminalHandler.processTerminalInput('ц');
      await terminalHandler.processTerminalInput('Ц');

      expect(terminalHandler.logger.statusText, contains('WIDGET DATA 1'));
      expect(terminalHandler.logger.statusText, contains('WIDGET DATA 2'));
    });

    test('в,В - detach', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[]);
      final runner = terminalHandler.residentRunner as FakeResidentRunner;
      await terminalHandler.processTerminalInput('в');

      expect(runner.calledDetach, true);
      runner.calledDetach = false;

      await terminalHandler.processTerminalInput('В');

      expect(runner.calledDetach, true);
    });

    test('р,Р - printHelp', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[]);
      final runner = terminalHandler.residentRunner as FakeResidentRunner;
      await terminalHandler.processTerminalInput('р');

      expect(runner.calledPrintWithDetails, true);
      runner.calledPrintWithDetails = false;

      await terminalHandler.processTerminalInput('Р');

      expect(runner.calledPrintWithDetails, true);
    });

    test('м - launchDevToolsInBrowser', () async {
      final TerminalHandler terminalHandler = setUpTerminalHandler(<FakeVmServiceRequest>[]);
      final runner = terminalHandler.residentRunner as FakeResidentRunner;
      for (final FlutterDevice? device in runner.flutterDevices) {
        expect(device!.device!.dds.calledLaunchDevToolsInBrowser, isFalse);
      }
      await terminalHandler.processTerminalInput('м');
      for (final FlutterDevice? device in runner.flutterDevices) {
        expect(device!.device!.dds.calledLaunchDevToolsInBrowser, isTrue);
      }
    });

    test('keyboardLayoutMappings keys must not be ASCII characters', () {
      // This test ensures that no one accidentally adds regular ASCII characters
      // as keys in the keyboard layout mappings. ASCII characters (0-127) should
      // never be mapped because they don't need translation - they are already Latin.
      // Only non-Latin characters (code points > 127) should be mapped.
      for (final String key in TerminalHandler.keyboardLayoutMappings.keys) {
        final int codeUnit = key.codeUnitAt(0);
        expect(
          codeUnit > 127,
          isTrue,
          reason:
              'Key "$key" (U+${codeUnit.toRadixString(16).padLeft(4, '0').toUpperCase()}) '
              'is an ASCII character and should not be in keyboard layout mappings. '
              'Only non-Latin characters should be mapped.',
        );
      }
    });
  });
}

class FakeResidentRunner extends ResidentHandlers {
  FakeResidentRunner(FlutterDevice device, this.logger, this.fileSystem)
    : flutterDevices = <FlutterDevice>[device];

  bool calledDetach = false;
  bool calledPrint = false;
  bool calledExit = false;
  bool calledPrintWithDetails = false;
  bool calledReload = false;
  bool calledRestart = false;
  int reloadExitCode = 0;
  bool fatalReloadError = false;

  @override
  final Logger logger;

  @override
  final FileSystem fileSystem;

  @override
  final List<FlutterDevice> flutterDevices;

  @override
  bool canHotReload = true;

  @override
  bool hotMode = true;

  @override
  bool isRunningDebug = true;

  @override
  bool isRunningProfile = false;

  @override
  bool isRunningRelease = false;

  @override
  bool stayResident = true;

  @override
  bool supportsRestart = true;

  @override
  bool supportsDetach = true;

  @override
  bool supportsServiceProtocol = true;

  @override
  bool reloadIsRestart = false; // Defaults to false, only true when web --no-hot

  @override
  Future<void> cleanupAfterSignal() async {}

  @override
  Future<void> detach() async {
    calledDetach = true;
  }

  @override
  Future<void> exit() async {
    calledExit = true;
  }

  @override
  void printHelp({required bool details, bool reloadIsRestart = false}) {
    if (details) {
      calledPrintWithDetails = true;
    } else {
      calledPrint = true;
    }
  }

  @override
  Future<void> runSourceGenerators() async {}

  @override
  Future<OperationResult> restart({
    bool fullRestart = false,
    bool pause = false,
    String? reason,
  }) async {
    // When reloadIsRestart is true, treat a reload as a restart
    if (reloadIsRestart && !fullRestart) {
      fullRestart = true;
    }
    if (fullRestart && !supportsRestart) {
      throw StateError('illegal restart');
    }
    if (!fullRestart && !canHotReload) {
      throw StateError('illegal reload');
    }
    if (fullRestart) {
      calledRestart = true;
    } else {
      calledReload = true;
    }
    return OperationResult(reloadExitCode, '', fatal: fatalReloadError);
  }
}

class FakeDevice extends Fake implements Device {
  @override
  Future<bool> isSupported() async => true;

  @override
  bool supportsScreenshot = false;

  @override
  String get name => 'Fake Device';

  @override
  String get displayName => name;

  @override
  DartDevelopmentService dds = DartDevelopmentService(logger: FakeLogger());

  @override
  Future<void> takeScreenshot(File file) async {
    if (!supportsScreenshot) {
      throw StateError('illegal screenshot attempt');
    }
    file.writeAsBytesSync(<int>[1, 2, 3, 4]);
  }
}

TerminalHandler setUpTerminalHandler(
  List<FakeVmServiceRequest> requests, {
  bool supportsRestart = true,
  bool supportsServiceProtocol = true,
  bool supportsHotReload = true,
  bool web = false,
  bool fatalReloadError = false,
  bool supportsScreenshot = false,
  bool nullVmService = false,
  int reloadExitCode = 0,
  BuildMode buildMode = BuildMode.debug,
  Logger? logger,
  FileSystem? fileSystem,
}) {
  final Logger testLogger = logger ?? BufferLogger.test();
  final signals = Signals.test();
  final terminal = Terminal.test();
  final FileSystem localFileSystem = fileSystem ?? MemoryFileSystem.test();
  final processInfo = ProcessInfo.test(MemoryFileSystem.test());
  final deviceContext = TestFlutterDeviceFactoryContext(
    toolContext: FakeToolContext(
      artifacts: Artifacts.test(),
      fs: localFileSystem,
      logger: testLogger,
      processInfo: processInfo,
    ),
  );
  final buildInfo = BuildInfo(
    buildMode,
    '',
    treeShakeIcons: false,
    packageConfigPath: '.dart_tool/package_config.json',
  );
  final fakeDevice = FakeDevice()..supportsScreenshot = supportsScreenshot;
  final FlutterDevice device = web
      ? WebFlutterDevice(
          fakeDevice,
          buildInfo: buildInfo,
          context: deviceContext,
          developmentShaderCompiler: const FakeShaderCompiler(),
          flutterProject: FlutterProject.fromDirectoryTest(localFileSystem.currentDirectory),
          generator: FakeResidentCompiler(),
          targetPlatform: TargetPlatform.web_javascript,
          templateRenderer: FakeTemplateRenderer(),
        )
      : FlutterDevice(
          fakeDevice,
          context: deviceContext,
          buildInfo: buildInfo,
          generator: FakeResidentCompiler(),
          developmentShaderCompiler: const FakeShaderCompiler(),
          targetPlatform: TargetPlatform.android_arm,
        );
  device.vmService = nullVmService ? null : FakeVmServiceHost(requests: requests).vmService;
  final residentRunner = FakeResidentRunner(device, testLogger, localFileSystem)
    ..supportsServiceProtocol = supportsServiceProtocol
    ..supportsRestart = supportsRestart
    ..canHotReload = supportsHotReload
    ..fatalReloadError = fatalReloadError
    ..reloadExitCode = reloadExitCode;

  switch (buildMode) {
    case BuildMode.debug:
      residentRunner
        ..isRunningDebug = true
        ..isRunningProfile = false
        ..isRunningRelease = false;
    case BuildMode.profile:
      residentRunner
        ..isRunningDebug = false
        ..isRunningProfile = true
        ..isRunningRelease = false;
    case BuildMode.release:
      residentRunner
        ..isRunningDebug = false
        ..isRunningProfile = false
        ..isRunningRelease = true;
    case _:
    // NOOP
  }
  return TerminalHandler(
    residentRunner,
    logger: testLogger,
    signals: signals,
    terminal: terminal,
    processInfo: processInfo,
    reportReady: false,
  );
}

class FakeResidentCompiler extends Fake implements ResidentCompiler {}

class TestRunner extends Fake implements ResidentRunner {
  bool hasHelpBeenPrinted = false;

  @override
  Future<void> cleanupAfterSignal() async {}

  @override
  Future<void> cleanupAtFinish() async {}

  @override
  void printHelp({bool? details, bool reloadIsRestart = false}) {
    hasHelpBeenPrinted = true;
  }

  @override
  Future<int> run({
    Completer<DebugConnectionInfo>? connectionInfoCompleter,
    Completer<void>? appStartedCompleter,
    bool enableDevTools = false,
    String? route,
  }) async => -1;

  @override
  Future<int> attach({
    Completer<DebugConnectionInfo>? connectionInfoCompleter,
    Completer<void>? appStartedCompleter,
    bool enableDevTools = false,
    bool needsFullRestart = true,
  }) async => -1;
}

class _TestSignals implements Signals {
  _TestSignals(this.exitSignals);

  final List<ProcessSignal> exitSignals;

  final _handlersTable = <ProcessSignal, Map<Object, SignalHandler>>{};

  @override
  Object addHandler(ProcessSignal signal, SignalHandler handler) {
    final token = Object();
    _handlersTable.putIfAbsent(signal, () => <Object, SignalHandler>{})[token] = handler;
    return token;
  }

  @override
  Future<bool> removeHandler(ProcessSignal signal, Object token) async {
    if (!_handlersTable.containsKey(signal)) {
      return false;
    }
    if (!_handlersTable[signal]!.containsKey(token)) {
      return false;
    }
    _handlersTable[signal]!.remove(token);
    return true;
  }

  @override
  Stream<Object> get errors => _errors.stream;
  final _errors = StreamController<Object>();

  @override
  int get exitCode => 0;
}

class FakeShaderCompiler implements DevelopmentShaderCompiler {
  const FakeShaderCompiler();

  @override
  void configureCompiler(TargetPlatform? platform) {}

  @override
  Future<DevFSContent> recompileShader(DevFSContent inputShader) {
    throw UnimplementedError();
  }

  @override
  bool areDependenciesModified(DevFSContent shaderContent) => false;
}
