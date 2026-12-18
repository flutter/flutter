// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

class TestServiceExtensionsBinding extends BindingBase
    with
        SchedulerBinding,
        ServicesBinding,
        GestureBinding,
        PaintingBinding,
        SemanticsBinding,
        RendererBinding,
        WidgetsBinding,
        TestDefaultBinaryMessengerBinding {
  final Map<String, ServiceExtensionCallback> extensions = {};

  final Map<String, List<Map<String, dynamic>>> eventsDispatched =
      <String, List<Map<String, dynamic>>>{};

  @override
  @protected
  void registerServiceExtension({
    required String name,
    required ServiceExtensionCallback callback,
  }) {
    expect(extensions.containsKey(name), isFalse);
    extensions[name] = callback;
  }

  @override
  void postEvent(String eventKind, Map<String, dynamic> eventData) {
    getEventsDispatched(eventKind).add(eventData);
  }

  List<Map<String, dynamic>> getEventsDispatched(String eventKind) {
    return eventsDispatched.putIfAbsent(eventKind, () => <Map<String, dynamic>>[]);
  }

  Iterable<Map<String, dynamic>> getServiceExtensionStateChangedEvents(String extensionName) {
    return getEventsDispatched('Flutter.ServiceExtensionStateChanged')
        .where((Map<String, dynamic> event) => event['extension'] == extensionName);
  }

  // The events of getServiceExtensionStateChangedEvents that are posted after
  // this call. The tests share this binding and run in a random order, and
  // more than one of them posts events for the same extension.
  Iterable<Map<String, dynamic>> getServiceExtensionStateChangedEventsFromNow(
    String extensionName,
  ) {
    final Iterable<Map<String, dynamic>> events = getServiceExtensionStateChangedEvents(
      extensionName,
    );
    return events.skip(events.length);
  }

  Future<Map<String, dynamic>> testExtension(String name, Map<String, String> arguments) {
    expect(extensions.containsKey(name), isTrue);
    return extensions[name]!(arguments);
  }

  int reassembled = 0;
  bool pendingReassemble = false;
  @override
  Future<void> performReassemble() {
    reassembled += 1;
    pendingReassemble = true;
    return super.performReassemble();
  }

  bool frameScheduled = false;
  @override
  void scheduleFrame() {
    ensureFrameCallbacksRegistered();
    frameScheduled = true;
  }

  Future<void> doFrame() async {
    frameScheduled = false;
    binding.platformDispatcher.onBeginFrame?.call(Duration.zero);
    await flushMicrotasks();
    binding.platformDispatcher.onDrawFrame?.call();
    binding.platformDispatcher.onReportTimings?.call(<ui.FrameTiming>[]);
  }

  @override
  void scheduleForcedFrame() {
    expect(true, isFalse);
  }

  @override
  void scheduleWarmUpFrame() {
    expect(pendingReassemble, isTrue);
    pendingReassemble = false;
  }

  Future<void> flushMicrotasks() {
    final completer = Completer<void>();
    Timer.run(completer.complete);
    return completer.future;
  }
}

late TestServiceExtensionsBinding binding;

Future<Map<String, dynamic>> hasReassemble(Future<Map<String, dynamic>> pendingResult) async {
  var completed = false;
  unawaited(
    pendingResult.whenComplete(() {
      completed = true;
    }),
  );
  expect(binding.frameScheduled, isFalse);
  await binding.flushMicrotasks();
  expect(binding.frameScheduled, isTrue);
  expect(completed, isFalse);
  await binding.flushMicrotasks();
  await binding.doFrame();
  await binding.flushMicrotasks();
  expect(completed, isTrue);
  expect(binding.frameScheduled, isFalse);
  return pendingResult;
}

void main() {
  final testedExtensions =
      <String>{}; // Add the name of an extension to this set in the test where it is tested.
  final console = <String?>[];
  late PipelineOwner owner;

  setUpAll(() async {
    binding = TestServiceExtensionsBinding();
    final view = RenderView(view: binding.platformDispatcher.views.single);
    owner = PipelineOwner(onSemanticsUpdate: (ui.SemanticsUpdate _) {})..rootNode = view;
    binding.rootPipelineOwner.adoptChild(owner);
    binding.addRenderView(view);
    view.prepareInitialFrame();
    binding.scheduleFrame();
    expect(binding.frameScheduled, isTrue);

    // We need to test this service extension here because the result is true
    // after the first binding.doFrame() call.
    Map<String, dynamic> firstFrameResult;
    expect(binding.debugDidSendFirstFrameEvent, isFalse);
    firstFrameResult = await binding.testExtension(
      WidgetsServiceExtensions.didSendFirstFrameEvent.name,
      <String, String>{},
    );
    expect(firstFrameResult, <String, String>{'enabled': 'false'});

    expect(binding.firstFrameRasterized, isFalse);
    firstFrameResult = await binding.testExtension(
      WidgetsServiceExtensions.didSendFirstFrameRasterizedEvent.name,
      <String, String>{},
    );
    expect(firstFrameResult, <String, String>{'enabled': 'false'});

    await binding.doFrame();

    expect(binding.debugDidSendFirstFrameEvent, isTrue);
    firstFrameResult = await binding.testExtension(
      WidgetsServiceExtensions.didSendFirstFrameEvent.name,
      <String, String>{},
    );
    expect(firstFrameResult, <String, String>{'enabled': 'true'});

    expect(binding.firstFrameRasterized, isTrue);
    firstFrameResult = await binding.testExtension(
      WidgetsServiceExtensions.didSendFirstFrameRasterizedEvent.name,
      <String, String>{},
    );
    expect(firstFrameResult, <String, String>{'enabled': 'true'});

    expect(binding.frameScheduled, isFalse);

    testedExtensions.add(WidgetsServiceExtensions.didSendFirstFrameEvent.name);
    testedExtensions.add(WidgetsServiceExtensions.didSendFirstFrameRasterizedEvent.name);

    expect(debugPrint, equals(debugPrintThrottled));
    debugPrint = (String? message, {int? wrapWidth}) {
      console.add(message);
    };
  });

  tearDownAll(() async {
    // See widget_inspector_test.dart for tests of the ext.flutter.inspector
    // service extensions included in this count.
    var widgetInspectorExtensionCount = 29;
    if (WidgetInspectorService.instance.isWidgetCreationTracked()) {
      // Some inspector extensions are only exposed if widget creation locations
      // are tracked.
      widgetInspectorExtensionCount += 3;
    }
    expect(
      binding.extensions.keys.where((String name) => name.startsWith('inspector.')),
      hasLength(widgetInspectorExtensionCount),
    );

    // See accessibility_inspector_test.dart for tests of the ext.flutter.accessibility
    // service extensions included in this count.
    const accessibilityExtensionCount = 4;
    expect(
      binding.extensions.keys.where((String name) => name.startsWith('accessibility.')),
      hasLength(accessibilityExtensionCount),
    );

    // The following service extensions are disabled in web:
    // 1. exit
    // 2. showPerformanceOverlay
    const disabledExtensions = kIsWeb ? 2 : 0;

    // The expected number of registered service extensions in the Flutter
    // framework, excluding any that are for the widget inspector (see
    // widget_inspector_test.dart for tests of the ext.flutter.inspector service
    // extensions) or accessibility inspector (see accessibility_inspector_test.dart).
    // Any test counted here must be tested in this file!
    const serviceExtensionCount = 33;

    // The tests are in the widgets/accessibility_evaluations_service_extension_test.dart
    // They can't be moved here because they need to run in a WidgetTester environment.
    testedExtensions.add(WidgetsServiceExtensions.accessibilityEvaluations.name);

    expect(
      binding.extensions.length,
      serviceExtensionCount +
          widgetInspectorExtensionCount +
          accessibilityExtensionCount -
          disabledExtensions,
    );
    expect(testedExtensions, hasLength(serviceExtensionCount));

    expect(console, isEmpty);
    debugPrint = debugPrintThrottled;
    binding.rootPipelineOwner.dropChild(owner);
    owner
      ..rootNode = null
      ..dispose();
  });

  // The following list is alphabetical, one test per extension.

  test('Service extensions - debugAllowBanner', () async {
    Map<String, dynamic> result;

    expect(binding.frameScheduled, isFalse);
    expect(WidgetsApp.debugAllowBannerOverride, true);
    result = await binding.testExtension(
      WidgetsServiceExtensions.debugAllowBanner.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'true'});
    expect(WidgetsApp.debugAllowBannerOverride, true);
    result = await binding.testExtension(
      WidgetsServiceExtensions.debugAllowBanner.name,
      <String, String>{'enabled': 'false'},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(WidgetsApp.debugAllowBannerOverride, false);
    result = await binding.testExtension(
      WidgetsServiceExtensions.debugAllowBanner.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(WidgetsApp.debugAllowBannerOverride, false);
    result = await binding.testExtension(
      WidgetsServiceExtensions.debugAllowBanner.name,
      <String, String>{'enabled': 'true'},
    );
    expect(result, <String, String>{'enabled': 'true'});
    expect(WidgetsApp.debugAllowBannerOverride, true);
    result = await binding.testExtension(
      WidgetsServiceExtensions.debugAllowBanner.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'true'});
    expect(WidgetsApp.debugAllowBannerOverride, true);
    expect(binding.frameScheduled, isFalse);

    testedExtensions.add(WidgetsServiceExtensions.debugAllowBanner.name);
  });

  test('Service extensions - debugDumpApp', () async {
    final Map<String, dynamic> result = await binding.testExtension(
      WidgetsServiceExtensions.debugDumpApp.name,
      <String, String>{},
    );

    expect(result, <String, dynamic>{
      'data': matches('TestServiceExtensionsBinding - DEBUG MODE\n<no tree currently mounted>'),
    });

    testedExtensions.add(WidgetsServiceExtensions.debugDumpApp.name);
  });

  test('Service extensions - debugDumpFocusTree', () async {
    final Map<String, dynamic> result = await binding.testExtension(
      WidgetsServiceExtensions.debugDumpFocusTree.name,
      <String, String>{},
    );

    expect(result, <String, dynamic>{
      'data': matches(
        r'^'
        r'FocusManager#[0-9a-f]{5}\n'
        r' └─rootScope: FocusScopeNode#[0-9a-f]{5}\(Root Focus Scope\)\n'
        r'$',
      ),
    });

    testedExtensions.add(WidgetsServiceExtensions.debugDumpFocusTree.name);
  });

  test('Service extensions - debugDumpRenderTree', () async {
    await binding.doFrame();
    final Map<String, dynamic> result = await binding.testExtension(
      RenderingServiceExtensions.debugDumpRenderTree.name,
      <String, String>{},
    );

    expect(result, <String, dynamic>{
      'data': matches(
        r'^'
        r'RenderView#[0-9a-f]{5}\n'
        r'   debug mode enabled - [a-zA-Z]+\n'
        r'   view size: Size\(2400\.0, 1800\.0\) \(in physical pixels\)\n'
        r'   device pixel ratio: 3\.0 \(physical pixels per logical pixel\)\n'
        r'   configuration: BoxConstraints\(w=800\.0, h=600\.0\) at 3\.0x \(in\n'
        r'     logical pixels\)\n'
        r'$',
      ),
    });

    testedExtensions.add(RenderingServiceExtensions.debugDumpRenderTree.name);
  });

  test('Service extensions - debugDumpLayerTree', () async {
    await binding.doFrame();
    final Map<String, dynamic> result = await binding.testExtension(
      RenderingServiceExtensions.debugDumpLayerTree.name,
      <String, String>{},
    );

    expect(result, <String, dynamic>{
      'data': matches(
        r'^'
        r'TransformLayer#[0-9a-f]{5}\n'
        r'   owner: RenderView#[0-9a-f]{5}\n'
        r'   creator: RenderView\n'
        r'   engine layer: (TransformLayer|TransformEngineLayer|PersistedTransform)#[0-9a-f]{5}\n'
        r'   handles: 1\n'
        r'   offset: Offset\(0\.0, 0\.0\)\n'
        r'   transform:\n'
        r'     \[0] 3\.0,0\.0,0\.0,0\.0\n'
        r'     \[1] 0\.0,3\.0,0\.0,0\.0\n'
        r'     \[2] 0\.0,0\.0,1\.0,0\.0\n'
        r'     \[3] 0\.0,0\.0,0\.0,1\.0\n'
        r'$',
      ),
    });

    testedExtensions.add(RenderingServiceExtensions.debugDumpLayerTree.name);
  });

  test('Service extensions - debugDumpSemanticsTreeInTraversalOrder', () async {
    await binding.doFrame();
    final Map<String, dynamic> result = await binding.testExtension(
      RenderingServiceExtensions.debugDumpSemanticsTreeInTraversalOrder.name,
      <String, String>{},
    );

    expect(result, <String, Object>{
      'data': matches(
        r'Semantics not generated for RenderView#[0-9a-f]{5}\.\n'
        r'For performance reasons, the framework only generates semantics when asked to do so by the platform.\n'
        r'Usually, platforms only ask for semantics when assistive technologies \(like screen readers\) are running.\n'
        r'To generate semantics, try turning on an assistive technology \(like VoiceOver or TalkBack\) on your device.',
      ),
    });

    testedExtensions.add(RenderingServiceExtensions.debugDumpSemanticsTreeInTraversalOrder.name);
  });

  test('Service extensions - debugDumpSemanticsTreeInInverseHitTestOrder', () async {
    await binding.doFrame();
    final Map<String, dynamic> result = await binding.testExtension(
      RenderingServiceExtensions.debugDumpSemanticsTreeInInverseHitTestOrder.name,
      <String, String>{},
    );

    expect(result, <String, Object>{
      'data': matches(
        r'Semantics not generated for RenderView#[0-9a-f]{5}\.\n'
        r'For performance reasons, the framework only generates semantics when asked to do so by the platform.\n'
        r'Usually, platforms only ask for semantics when assistive technologies \(like screen readers\) are running.\n'
        r'To generate semantics, try turning on an assistive technology \(like VoiceOver or TalkBack\) on your device.',
      ),
    });

    testedExtensions.add(
      RenderingServiceExtensions.debugDumpSemanticsTreeInInverseHitTestOrder.name,
    );
  });

  test('Service extensions - debugPaint', () async {
    final Iterable<Map<String, dynamic>> extensionChangedEvents = binding
        .getServiceExtensionStateChangedEvents(
          'ext.flutter.${RenderingServiceExtensions.debugPaint.name}',
        );
    Map<String, dynamic> extensionChangedEvent;
    Map<String, dynamic> result;
    Future<Map<String, dynamic>> pendingResult;
    bool completed;

    expect(binding.frameScheduled, isFalse);
    expect(debugPaintSizeEnabled, false);
    result = await binding.testExtension(
      RenderingServiceExtensions.debugPaint.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugPaintSizeEnabled, false);
    expect(extensionChangedEvents, isEmpty);
    expect(binding.frameScheduled, isFalse);
    pendingResult = binding.testExtension(
      RenderingServiceExtensions.debugPaint.name,
      <String, String>{'enabled': 'true'},
    );
    completed = false;
    unawaited(
      pendingResult.whenComplete(() {
        completed = true;
      }),
    );
    await binding.flushMicrotasks();
    expect(binding.frameScheduled, isTrue);
    expect(completed, isTrue);
    await binding.doFrame();
    await binding.flushMicrotasks();
    expect(completed, isTrue);
    expect(binding.frameScheduled, isFalse);
    result = await pendingResult;
    expect(result, <String, String>{'enabled': 'true'});
    expect(debugPaintSizeEnabled, true);
    expect(extensionChangedEvents.length, 1);
    extensionChangedEvent = extensionChangedEvents.last;
    expect(extensionChangedEvent['extension'], 'ext.flutter.debugPaint');
    expect(extensionChangedEvent['value'], 'true');
    result = await binding.testExtension(
      RenderingServiceExtensions.debugPaint.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'true'});
    expect(debugPaintSizeEnabled, true);
    expect(extensionChangedEvents.length, 1);
    expect(binding.frameScheduled, isFalse);
    pendingResult = binding.testExtension(
      RenderingServiceExtensions.debugPaint.name,
      <String, String>{'enabled': 'false'},
    );
    await binding.flushMicrotasks();
    expect(binding.frameScheduled, isTrue);
    await binding.doFrame();
    expect(binding.frameScheduled, isFalse);
    result = await pendingResult;
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugPaintSizeEnabled, false);
    expect(extensionChangedEvents.length, 2);
    extensionChangedEvent = extensionChangedEvents.last;
    expect(extensionChangedEvent['extension'], 'ext.flutter.debugPaint');
    expect(extensionChangedEvent['value'], 'false');
    result = await binding.testExtension(
      RenderingServiceExtensions.debugPaint.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugPaintSizeEnabled, false);
    expect(extensionChangedEvents.length, 2);
    expect(binding.frameScheduled, isFalse);

    testedExtensions.add(RenderingServiceExtensions.debugPaint.name);
  });

  test('Service extensions - debugPaintBaselinesEnabled', () async {
    Map<String, dynamic> result;
    Future<Map<String, dynamic>> pendingResult;
    bool completed;

    expect(binding.frameScheduled, isFalse);
    expect(debugPaintBaselinesEnabled, false);
    result = await binding.testExtension(
      RenderingServiceExtensions.debugPaintBaselinesEnabled.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugPaintBaselinesEnabled, false);
    expect(binding.frameScheduled, isFalse);
    pendingResult = binding.testExtension(
      RenderingServiceExtensions.debugPaintBaselinesEnabled.name,
      <String, String>{'enabled': 'true'},
    );
    completed = false;
    unawaited(
      pendingResult.whenComplete(() {
        completed = true;
      }),
    );
    await binding.flushMicrotasks();
    expect(binding.frameScheduled, isTrue);
    expect(completed, isTrue);
    await binding.doFrame();
    await binding.flushMicrotasks();
    expect(completed, isTrue);
    expect(binding.frameScheduled, isFalse);
    result = await pendingResult;
    expect(result, <String, String>{'enabled': 'true'});
    expect(debugPaintBaselinesEnabled, true);
    result = await binding.testExtension(
      RenderingServiceExtensions.debugPaintBaselinesEnabled.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'true'});
    expect(debugPaintBaselinesEnabled, true);
    expect(binding.frameScheduled, isFalse);
    pendingResult = binding.testExtension(
      RenderingServiceExtensions.debugPaintBaselinesEnabled.name,
      <String, String>{'enabled': 'false'},
    );
    await binding.flushMicrotasks();
    expect(binding.frameScheduled, isTrue);
    await binding.doFrame();
    expect(binding.frameScheduled, isFalse);
    result = await pendingResult;
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugPaintBaselinesEnabled, false);
    result = await binding.testExtension(
      RenderingServiceExtensions.debugPaintBaselinesEnabled.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugPaintBaselinesEnabled, false);
    expect(binding.frameScheduled, isFalse);

    testedExtensions.add(RenderingServiceExtensions.debugPaintBaselinesEnabled.name);
  });

  test('Service extensions - invertOversizedImages', () async {
    Map<String, dynamic> result;
    Future<Map<String, dynamic>> pendingResult;
    bool completed;

    expect(binding.frameScheduled, isFalse);
    expect(debugInvertOversizedImages, false);
    result = await binding.testExtension(
      RenderingServiceExtensions.invertOversizedImages.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugInvertOversizedImages, false);
    expect(binding.frameScheduled, isFalse);

    pendingResult = binding.testExtension(
      RenderingServiceExtensions.invertOversizedImages.name,
      <String, String>{'enabled': 'true'},
    );
    completed = false;
    unawaited(
      pendingResult.whenComplete(() {
        completed = true;
      }),
    );
    await binding.flushMicrotasks();
    expect(binding.frameScheduled, isTrue);
    expect(completed, isTrue);
    await binding.doFrame();
    await binding.flushMicrotasks();
    expect(completed, isTrue);
    expect(binding.frameScheduled, isFalse);
    result = await pendingResult;
    expect(result, <String, String>{'enabled': 'true'});
    expect(debugInvertOversizedImages, true);

    result = await binding.testExtension(
      RenderingServiceExtensions.invertOversizedImages.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'true'});
    expect(debugInvertOversizedImages, true);
    expect(binding.frameScheduled, isFalse);

    pendingResult = binding.testExtension(
      RenderingServiceExtensions.invertOversizedImages.name,
      <String, String>{'enabled': 'false'},
    );
    await binding.flushMicrotasks();
    expect(binding.frameScheduled, isTrue);
    await binding.doFrame();
    expect(binding.frameScheduled, isFalse);
    result = await pendingResult;
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugInvertOversizedImages, false);

    result = await binding.testExtension(
      RenderingServiceExtensions.invertOversizedImages.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugInvertOversizedImages, false);
    expect(binding.frameScheduled, isFalse);

    testedExtensions.add(RenderingServiceExtensions.invertOversizedImages.name);
  });

  test('Service extensions - profileWidgetBuilds', () async {
    Map<String, dynamic> result;

    expect(binding.frameScheduled, isFalse);
    expect(debugProfileBuildsEnabled, false);

    result = await binding.testExtension(
      WidgetsServiceExtensions.profileWidgetBuilds.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugProfileBuildsEnabled, false);

    result = await binding.testExtension(
      WidgetsServiceExtensions.profileWidgetBuilds.name,
      <String, String>{'enabled': 'true'},
    );
    expect(result, <String, String>{'enabled': 'true'});
    expect(debugProfileBuildsEnabled, true);

    result = await binding.testExtension(
      WidgetsServiceExtensions.profileWidgetBuilds.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'true'});
    expect(debugProfileBuildsEnabled, true);

    result = await binding.testExtension(
      WidgetsServiceExtensions.profileWidgetBuilds.name,
      <String, String>{'enabled': 'false'},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugProfileBuildsEnabled, false);

    result = await binding.testExtension(
      WidgetsServiceExtensions.profileWidgetBuilds.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugProfileBuildsEnabled, false);

    expect(binding.frameScheduled, isFalse);

    testedExtensions.add(WidgetsServiceExtensions.profileWidgetBuilds.name);
  });

  test('Service extensions - profileUserWidgetBuilds', () async {
    Map<String, dynamic> result;

    expect(binding.frameScheduled, isFalse);
    expect(debugProfileBuildsEnabledUserWidgets, false);

    result = await binding.testExtension(
      WidgetsServiceExtensions.profileUserWidgetBuilds.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugProfileBuildsEnabledUserWidgets, false);

    result = await binding.testExtension(
      WidgetsServiceExtensions.profileUserWidgetBuilds.name,
      <String, String>{'enabled': 'true'},
    );
    expect(result, <String, String>{'enabled': 'true'});
    expect(debugProfileBuildsEnabledUserWidgets, true);

    result = await binding.testExtension(
      WidgetsServiceExtensions.profileUserWidgetBuilds.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'true'});
    expect(debugProfileBuildsEnabledUserWidgets, true);

    result = await binding.testExtension(
      WidgetsServiceExtensions.profileUserWidgetBuilds.name,
      <String, String>{'enabled': 'false'},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugProfileBuildsEnabledUserWidgets, false);

    result = await binding.testExtension(
      WidgetsServiceExtensions.profileUserWidgetBuilds.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugProfileBuildsEnabledUserWidgets, false);

    expect(binding.frameScheduled, isFalse);

    testedExtensions.add(WidgetsServiceExtensions.profileUserWidgetBuilds.name);
  });

  test('Service extensions - profileRenderObjectPaints', () async {
    Map<String, dynamic> result;

    expect(binding.frameScheduled, isFalse);
    expect(debugProfileBuildsEnabled, false);

    result = await binding.testExtension(
      RenderingServiceExtensions.profileRenderObjectPaints.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugProfilePaintsEnabled, false);

    result = await binding.testExtension(
      RenderingServiceExtensions.profileRenderObjectPaints.name,
      <String, String>{'enabled': 'true'},
    );
    expect(result, <String, String>{'enabled': 'true'});
    expect(debugProfilePaintsEnabled, true);

    result = await binding.testExtension(
      RenderingServiceExtensions.profileRenderObjectPaints.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'true'});
    expect(debugProfilePaintsEnabled, true);

    result = await binding.testExtension(
      RenderingServiceExtensions.profileRenderObjectPaints.name,
      <String, String>{'enabled': 'false'},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugProfilePaintsEnabled, false);

    result = await binding.testExtension(
      RenderingServiceExtensions.profileRenderObjectPaints.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugProfilePaintsEnabled, false);

    expect(binding.frameScheduled, isFalse);

    testedExtensions.add(RenderingServiceExtensions.profileRenderObjectPaints.name);
  });

  test('Service extensions - profileRenderObjectLayouts', () async {
    Map<String, dynamic> result;

    expect(binding.frameScheduled, isFalse);
    expect(debugProfileLayoutsEnabled, false);

    result = await binding.testExtension(
      RenderingServiceExtensions.profileRenderObjectLayouts.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugProfileLayoutsEnabled, false);

    result = await binding.testExtension(
      RenderingServiceExtensions.profileRenderObjectLayouts.name,
      <String, String>{'enabled': 'true'},
    );
    expect(result, <String, String>{'enabled': 'true'});
    expect(debugProfileLayoutsEnabled, true);

    result = await binding.testExtension(
      RenderingServiceExtensions.profileRenderObjectLayouts.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'true'});
    expect(debugProfileLayoutsEnabled, true);

    result = await binding.testExtension(
      RenderingServiceExtensions.profileRenderObjectLayouts.name,
      <String, String>{'enabled': 'false'},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugProfileLayoutsEnabled, false);

    result = await binding.testExtension(
      RenderingServiceExtensions.profileRenderObjectLayouts.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugProfileLayoutsEnabled, false);

    expect(binding.frameScheduled, isFalse);

    testedExtensions.add(RenderingServiceExtensions.profileRenderObjectLayouts.name);
  });

  test('Service extensions - profilePlatformChannels', () async {
    Map<String, dynamic> result;

    expect(debugProfilePlatformChannels, false);

    result = await binding.testExtension(
      ServicesServiceExtensions.profilePlatformChannels.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugProfilePlatformChannels, false);

    result = await binding.testExtension(
      ServicesServiceExtensions.profilePlatformChannels.name,
      <String, String>{'enabled': 'true'},
    );
    expect(result, <String, String>{'enabled': 'true'});
    expect(debugProfilePlatformChannels, true);

    result = await binding.testExtension(
      ServicesServiceExtensions.profilePlatformChannels.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'true'});
    expect(debugProfilePlatformChannels, true);

    result = await binding.testExtension(
      ServicesServiceExtensions.profilePlatformChannels.name,
      <String, String>{'enabled': 'false'},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugProfilePlatformChannels, false);

    result = await binding.testExtension(
      ServicesServiceExtensions.profilePlatformChannels.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugProfilePlatformChannels, false);

    testedExtensions.add(ServicesServiceExtensions.profilePlatformChannels.name);
  });

  test('Service extensions - evict', () async {
    Map<String, dynamic> result;
    bool completed;

    completed = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMessageHandler(
      'flutter/assets',
      (ByteData? message) async {
        expect(utf8.decode(message!.buffer.asUint8List()), 'test');
        completed = true;
        return ByteData(5); // 0x0000000000
      },
    );
    bool data;
    data = await rootBundle.loadStructuredData<bool>('test', (String value) async {
      expect(value, '\x00\x00\x00\x00\x00');
      return true;
    });
    expect(data, isTrue);
    expect(completed, isTrue);
    completed = false;
    data = await rootBundle.loadStructuredData('test', (String value) async {
      throw Error();
    });
    expect(data, isTrue);
    expect(completed, isFalse);
    result = await binding.testExtension(ServicesServiceExtensions.evict.name, <String, String>{
      'value': 'test',
    });
    expect(result, <String, String>{'value': ''});
    expect(completed, isFalse);
    data = await rootBundle.loadStructuredData<bool>('test', (String value) async {
      expect(value, '\x00\x00\x00\x00\x00');
      return false;
    });
    expect(data, isFalse);
    expect(completed, isTrue);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMessageHandler(
      'flutter/assets',
      null,
    );

    testedExtensions.add(ServicesServiceExtensions.evict.name);
  });

  test('Service extensions - exit', () async {
    // no test for _calling_ 'exit', because that should terminate the process!
    // Not expecting extension to be available for web platform.
    expect(binding.extensions.containsKey(FoundationServiceExtensions.exit.name), !isBrowser);

    testedExtensions.add(FoundationServiceExtensions.exit.name);
  });

  test('Service extensions - platformOverride', () async {
    final Iterable<Map<String, dynamic>> extensionChangedEvents = binding
        .getServiceExtensionStateChangedEvents('ext.flutter.platformOverride');
    Map<String, dynamic> extensionChangedEvent;
    Map<String, dynamic> result;

    expect(binding.reassembled, 0);
    expect(defaultTargetPlatform, TargetPlatform.android);
    result = await binding.testExtension(
      FoundationServiceExtensions.platformOverride.name,
      <String, String>{},
    );
    expect(result, <String, String>{'value': 'android'});
    expect(defaultTargetPlatform, TargetPlatform.android);
    expect(extensionChangedEvents, isEmpty);
    result = await hasReassemble(
      binding.testExtension(FoundationServiceExtensions.platformOverride.name, <String, String>{
        'value': 'iOS',
      }),
    );
    expect(result, <String, String>{'value': 'iOS'});
    expect(binding.reassembled, 1);
    expect(defaultTargetPlatform, TargetPlatform.iOS);
    expect(extensionChangedEvents.length, 1);
    extensionChangedEvent = extensionChangedEvents.last;
    expect(extensionChangedEvent['extension'], 'ext.flutter.platformOverride');
    expect(extensionChangedEvent['value'], 'iOS');
    result = await hasReassemble(
      binding.testExtension(FoundationServiceExtensions.platformOverride.name, <String, String>{
        'value': 'macOS',
      }),
    );
    expect(result, <String, String>{'value': 'macOS'});
    expect(binding.reassembled, 2);
    expect(defaultTargetPlatform, TargetPlatform.macOS);
    expect(extensionChangedEvents.length, 2);
    extensionChangedEvent = extensionChangedEvents.last;
    expect(extensionChangedEvent['extension'], 'ext.flutter.platformOverride');
    expect(extensionChangedEvent['value'], 'macOS');
    result = await hasReassemble(
      binding.testExtension(FoundationServiceExtensions.platformOverride.name, <String, String>{
        'value': 'android',
      }),
    );
    expect(result, <String, String>{'value': 'android'});
    expect(binding.reassembled, 3);
    expect(defaultTargetPlatform, TargetPlatform.android);
    expect(extensionChangedEvents.length, 3);
    extensionChangedEvent = extensionChangedEvents.last;
    expect(extensionChangedEvent['extension'], 'ext.flutter.platformOverride');
    expect(extensionChangedEvent['value'], 'android');
    result = await hasReassemble(
      binding.testExtension(FoundationServiceExtensions.platformOverride.name, <String, String>{
        'value': 'fuchsia',
      }),
    );
    expect(result, <String, String>{'value': 'fuchsia'});
    expect(binding.reassembled, 4);
    expect(defaultTargetPlatform, TargetPlatform.fuchsia);
    expect(extensionChangedEvents.length, 4);
    extensionChangedEvent = extensionChangedEvents.last;
    expect(extensionChangedEvent['extension'], 'ext.flutter.platformOverride');
    expect(extensionChangedEvent['value'], 'fuchsia');
    result = await hasReassemble(
      binding.testExtension(FoundationServiceExtensions.platformOverride.name, <String, String>{
        'value': 'default',
      }),
    );
    expect(result, <String, String>{'value': 'android'});
    expect(binding.reassembled, 5);
    expect(defaultTargetPlatform, TargetPlatform.android);
    expect(extensionChangedEvents.length, 5);
    extensionChangedEvent = extensionChangedEvents.last;
    expect(extensionChangedEvent['extension'], 'ext.flutter.platformOverride');
    expect(extensionChangedEvent['value'], 'android');
    result = await hasReassemble(
      binding.testExtension(FoundationServiceExtensions.platformOverride.name, <String, String>{
        'value': 'iOS',
      }),
    );
    expect(result, <String, String>{'value': 'iOS'});
    expect(binding.reassembled, 6);
    expect(defaultTargetPlatform, TargetPlatform.iOS);
    expect(extensionChangedEvents.length, 6);
    extensionChangedEvent = extensionChangedEvents.last;
    expect(extensionChangedEvent['extension'], 'ext.flutter.platformOverride');
    expect(extensionChangedEvent['value'], 'iOS');
    result = await hasReassemble(
      binding.testExtension(FoundationServiceExtensions.platformOverride.name, <String, String>{
        'value': 'linux',
      }),
    );
    expect(result, <String, String>{'value': 'linux'});
    expect(binding.reassembled, 7);
    expect(defaultTargetPlatform, TargetPlatform.linux);
    expect(extensionChangedEvents.length, 7);
    extensionChangedEvent = extensionChangedEvents.last;
    expect(extensionChangedEvent['extension'], 'ext.flutter.platformOverride');
    expect(extensionChangedEvent['value'], 'linux');
    result = await hasReassemble(
      binding.testExtension(FoundationServiceExtensions.platformOverride.name, <String, String>{
        'value': 'windows',
      }),
    );
    expect(result, <String, String>{'value': 'windows'});
    expect(binding.reassembled, 8);
    expect(defaultTargetPlatform, TargetPlatform.windows);
    expect(extensionChangedEvents.length, 8);
    extensionChangedEvent = extensionChangedEvents.last;
    expect(extensionChangedEvent['extension'], 'ext.flutter.platformOverride');
    expect(extensionChangedEvent['value'], 'windows');
    result = await hasReassemble(
      binding.testExtension(FoundationServiceExtensions.platformOverride.name, <String, String>{
        'value': 'bogus',
      }),
    );
    expect(result, <String, String>{'value': 'android'});
    expect(binding.reassembled, 9);
    expect(defaultTargetPlatform, TargetPlatform.android);
    expect(extensionChangedEvents.length, 9);
    extensionChangedEvent = extensionChangedEvents.last;
    expect(extensionChangedEvent['extension'], 'ext.flutter.platformOverride');
    expect(extensionChangedEvent['value'], 'android');
    binding.reassembled = 0;

    testedExtensions.add(FoundationServiceExtensions.platformOverride.name);
  });

  test('Service extensions - repaintRainbow', () async {
    Map<String, dynamic> result;
    Future<Map<String, dynamic>> pendingResult;
    bool completed;

    expect(binding.frameScheduled, isFalse);
    expect(debugRepaintRainbowEnabled, false);
    result = await binding.testExtension(
      RenderingServiceExtensions.repaintRainbow.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugRepaintRainbowEnabled, false);
    expect(binding.frameScheduled, isFalse);
    pendingResult = binding.testExtension(
      RenderingServiceExtensions.repaintRainbow.name,
      <String, String>{'enabled': 'true'},
    );
    completed = false;
    unawaited(
      pendingResult.whenComplete(() {
        completed = true;
      }),
    );
    await binding.flushMicrotasks();
    expect(completed, true);
    expect(binding.frameScheduled, isFalse);
    result = await pendingResult;
    expect(result, <String, String>{'enabled': 'true'});
    expect(debugRepaintRainbowEnabled, true);
    result = await binding.testExtension(
      RenderingServiceExtensions.repaintRainbow.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'true'});
    expect(debugRepaintRainbowEnabled, true);
    expect(binding.frameScheduled, isFalse);
    pendingResult = binding.testExtension(
      RenderingServiceExtensions.repaintRainbow.name,
      <String, String>{'enabled': 'false'},
    );
    completed = false;
    unawaited(
      pendingResult.whenComplete(() {
        completed = true;
      }),
    );
    await binding.flushMicrotasks();
    expect(completed, isTrue);
    expect(binding.frameScheduled, isTrue);
    await binding.doFrame();
    await binding.flushMicrotasks();
    expect(completed, true);
    expect(binding.frameScheduled, isFalse);
    result = await pendingResult;
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugRepaintRainbowEnabled, false);
    result = await binding.testExtension(
      RenderingServiceExtensions.repaintRainbow.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugRepaintRainbowEnabled, false);
    expect(binding.frameScheduled, isFalse);

    testedExtensions.add(RenderingServiceExtensions.repaintRainbow.name);
  });

  test('Service extensions - debugDisableClipLayers', () async {
    Map<String, dynamic> result;
    Future<Map<String, dynamic>> pendingResult;
    bool completed;

    expect(binding.frameScheduled, isFalse);
    expect(debugDisableClipLayers, false);
    result = await binding.testExtension(
      RenderingServiceExtensions.debugDisableClipLayers.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugDisableClipLayers, false);
    expect(binding.frameScheduled, isFalse);
    pendingResult = binding.testExtension(
      RenderingServiceExtensions.debugDisableClipLayers.name,
      <String, String>{'enabled': 'true'},
    );
    completed = false;
    unawaited(
      pendingResult.whenComplete(() {
        completed = true;
      }),
    );
    await binding.flushMicrotasks();
    expect(binding.frameScheduled, isTrue);
    expect(completed, isTrue);
    await binding.doFrame();
    await binding.flushMicrotasks();
    expect(completed, isTrue);
    expect(binding.frameScheduled, isFalse);
    result = await pendingResult;
    expect(result, <String, String>{'enabled': 'true'});
    expect(debugDisableClipLayers, true);
    result = await binding.testExtension(
      RenderingServiceExtensions.debugDisableClipLayers.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'true'});
    expect(debugDisableClipLayers, true);
    expect(binding.frameScheduled, isFalse);
    pendingResult = binding.testExtension(
      RenderingServiceExtensions.debugDisableClipLayers.name,
      <String, String>{'enabled': 'false'},
    );
    await binding.flushMicrotasks();
    expect(binding.frameScheduled, isTrue);
    await binding.doFrame();
    expect(binding.frameScheduled, isFalse);
    result = await pendingResult;
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugDisableClipLayers, false);
    result = await binding.testExtension(
      RenderingServiceExtensions.debugDisableClipLayers.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugDisableClipLayers, false);
    expect(binding.frameScheduled, isFalse);

    testedExtensions.add(RenderingServiceExtensions.debugDisableClipLayers.name);
  });

  test('Service extensions - debugDisablePhysicalShapeLayers', () async {
    Map<String, dynamic> result;
    Future<Map<String, dynamic>> pendingResult;
    bool completed;

    expect(binding.frameScheduled, isFalse);
    expect(debugDisablePhysicalShapeLayers, false);
    result = await binding.testExtension(
      RenderingServiceExtensions.debugDisablePhysicalShapeLayers.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugDisablePhysicalShapeLayers, false);
    expect(binding.frameScheduled, isFalse);
    pendingResult = binding.testExtension(
      RenderingServiceExtensions.debugDisablePhysicalShapeLayers.name,
      <String, String>{'enabled': 'true'},
    );
    completed = false;
    unawaited(
      pendingResult.whenComplete(() {
        completed = true;
      }),
    );
    await binding.flushMicrotasks();
    expect(binding.frameScheduled, isTrue);
    expect(completed, isTrue);
    await binding.doFrame();
    await binding.flushMicrotasks();
    expect(completed, isTrue);
    expect(binding.frameScheduled, isFalse);
    result = await pendingResult;
    expect(result, <String, String>{'enabled': 'true'});
    expect(debugDisablePhysicalShapeLayers, true);
    result = await binding.testExtension(
      RenderingServiceExtensions.debugDisablePhysicalShapeLayers.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'true'});
    expect(debugDisablePhysicalShapeLayers, true);
    expect(binding.frameScheduled, isFalse);
    pendingResult = binding.testExtension(
      RenderingServiceExtensions.debugDisablePhysicalShapeLayers.name,
      <String, String>{'enabled': 'false'},
    );
    await binding.flushMicrotasks();
    expect(binding.frameScheduled, isTrue);
    await binding.doFrame();
    expect(binding.frameScheduled, isFalse);
    result = await pendingResult;
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugDisablePhysicalShapeLayers, false);
    result = await binding.testExtension(
      RenderingServiceExtensions.debugDisablePhysicalShapeLayers.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugDisablePhysicalShapeLayers, false);
    expect(binding.frameScheduled, isFalse);

    testedExtensions.add(RenderingServiceExtensions.debugDisablePhysicalShapeLayers.name);
  });

  test('Service extensions - debugDisableOpacityLayers', () async {
    Map<String, dynamic> result;
    Future<Map<String, dynamic>> pendingResult;
    bool completed;

    expect(binding.frameScheduled, isFalse);
    expect(debugDisableOpacityLayers, false);
    result = await binding.testExtension(
      RenderingServiceExtensions.debugDisableOpacityLayers.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugDisableOpacityLayers, false);
    expect(binding.frameScheduled, isFalse);
    pendingResult = binding.testExtension(
      RenderingServiceExtensions.debugDisableOpacityLayers.name,
      <String, String>{'enabled': 'true'},
    );
    completed = false;
    unawaited(
      pendingResult.whenComplete(() {
        completed = true;
      }),
    );
    await binding.flushMicrotasks();
    expect(binding.frameScheduled, isTrue);
    expect(completed, isTrue);
    await binding.doFrame();
    await binding.flushMicrotasks();
    expect(completed, isTrue);
    expect(binding.frameScheduled, isFalse);
    result = await pendingResult;
    expect(result, <String, String>{'enabled': 'true'});
    expect(debugDisableOpacityLayers, true);
    result = await binding.testExtension(
      RenderingServiceExtensions.debugDisableOpacityLayers.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'true'});
    expect(debugDisableOpacityLayers, true);
    expect(binding.frameScheduled, isFalse);
    pendingResult = binding.testExtension(
      RenderingServiceExtensions.debugDisableOpacityLayers.name,
      <String, String>{'enabled': 'false'},
    );
    await binding.flushMicrotasks();
    expect(binding.frameScheduled, isTrue);
    await binding.doFrame();
    expect(binding.frameScheduled, isFalse);
    result = await pendingResult;
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugDisableOpacityLayers, false);
    result = await binding.testExtension(
      RenderingServiceExtensions.debugDisableOpacityLayers.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(debugDisableOpacityLayers, false);
    expect(binding.frameScheduled, isFalse);

    testedExtensions.add(RenderingServiceExtensions.debugDisableOpacityLayers.name);
  });

  test('Service extensions - reassemble', () async {
    Map<String, dynamic> result;
    Future<Map<String, dynamic>> pendingResult;
    bool completed;

    completed = false;
    expect(binding.reassembled, 0);
    pendingResult = binding.testExtension(
      FoundationServiceExtensions.reassemble.name,
      <String, String>{},
    );
    unawaited(
      pendingResult.whenComplete(() {
        completed = true;
      }),
    );
    await binding.flushMicrotasks();
    expect(binding.frameScheduled, isTrue);
    expect(completed, false);
    await binding.flushMicrotasks();
    await binding.doFrame();
    await binding.flushMicrotasks();
    expect(completed, true);
    expect(binding.frameScheduled, isFalse);
    result = await pendingResult;
    expect(result, <String, String>{});
    expect(binding.reassembled, 1);
    binding.reassembled = 0;

    testedExtensions.add(FoundationServiceExtensions.reassemble.name);
  });

  test('Service extensions - showPerformanceOverlay', () async {
    Map<String, dynamic> result;

    // The performance overlay service extension is disabled on the web.
    if (kIsWeb) {
      expect(
        binding.extensions.containsKey(WidgetsServiceExtensions.showPerformanceOverlay.name),
        isFalse,
      );
      testedExtensions.add(WidgetsServiceExtensions.showPerformanceOverlay.name);
      return;
    }

    expect(binding.frameScheduled, isFalse);
    expect(WidgetsApp.showPerformanceOverlayOverride, false);
    result = await binding.testExtension(
      WidgetsServiceExtensions.showPerformanceOverlay.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(WidgetsApp.showPerformanceOverlayOverride, false);
    result = await binding.testExtension(
      WidgetsServiceExtensions.showPerformanceOverlay.name,
      <String, String>{'enabled': 'true'},
    );
    expect(result, <String, String>{'enabled': 'true'});
    expect(WidgetsApp.showPerformanceOverlayOverride, true);
    result = await binding.testExtension(
      WidgetsServiceExtensions.showPerformanceOverlay.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'true'});
    expect(WidgetsApp.showPerformanceOverlayOverride, true);
    result = await binding.testExtension(
      WidgetsServiceExtensions.showPerformanceOverlay.name,
      <String, String>{'enabled': 'false'},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(WidgetsApp.showPerformanceOverlayOverride, false);
    result = await binding.testExtension(
      WidgetsServiceExtensions.showPerformanceOverlay.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(WidgetsApp.showPerformanceOverlayOverride, false);
    expect(binding.frameScheduled, isFalse);

    testedExtensions.add(WidgetsServiceExtensions.showPerformanceOverlay.name);
  });

  test('Service extensions - showSemanticsDebugger', () async {
    final Iterable<Map<String, dynamic>> extensionChangedEvents = binding
        .getServiceExtensionStateChangedEvents('ext.flutter.showSemanticsDebugger');
    var notifications = 0;
    void onChanged() => notifications += 1;
    binding.debugShowSemanticsDebuggerOverrideNotifier.addListener(onChanged);
    addTearDown(() => binding.debugShowSemanticsDebuggerOverrideNotifier.removeListener(onChanged));
    final int reassembledBefore = binding.reassembled;
    Map<String, dynamic> extensionChangedEvent;
    Map<String, dynamic> result;

    expect(binding.frameScheduled, isFalse);
    expect(binding.debugShowSemanticsDebuggerOverride, false);
    result = await binding.testExtension(
      WidgetsServiceExtensions.showSemanticsDebugger.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(binding.debugShowSemanticsDebuggerOverride, false);
    expect(notifications, 0);
    expect(extensionChangedEvents, isEmpty);
    result = await binding.testExtension(
      WidgetsServiceExtensions.showSemanticsDebugger.name,
      <String, String>{'enabled': 'true'},
    );
    expect(result, <String, String>{'enabled': 'true'});
    expect(binding.debugShowSemanticsDebuggerOverride, true);
    expect(notifications, 1);
    expect(extensionChangedEvents.length, 1);
    extensionChangedEvent = extensionChangedEvents.last;
    expect(extensionChangedEvent['extension'], 'ext.flutter.showSemanticsDebugger');
    expect(extensionChangedEvent['value'], 'true');
    result = await binding.testExtension(
      WidgetsServiceExtensions.showSemanticsDebugger.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'true'});
    expect(binding.debugShowSemanticsDebuggerOverride, true);
    expect(notifications, 1);
    expect(extensionChangedEvents.length, 1);
    result = await binding.testExtension(
      WidgetsServiceExtensions.showSemanticsDebugger.name,
      <String, String>{'enabled': 'false'},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(binding.debugShowSemanticsDebuggerOverride, false);
    expect(notifications, 2);
    expect(extensionChangedEvents.length, 2);
    extensionChangedEvent = extensionChangedEvents.last;
    expect(extensionChangedEvent['extension'], 'ext.flutter.showSemanticsDebugger');
    expect(extensionChangedEvent['value'], 'false');
    result = await binding.testExtension(
      WidgetsServiceExtensions.showSemanticsDebugger.name,
      <String, String>{},
    );
    expect(result, <String, String>{'enabled': 'false'});
    expect(binding.debugShowSemanticsDebuggerOverride, false);
    expect(notifications, 2);
    expect(extensionChangedEvents.length, 2);
    expect(binding.reassembled, reassembledBefore);
    expect(binding.frameScheduled, isFalse);

    testedExtensions.add(WidgetsServiceExtensions.showSemanticsDebugger.name);
  });

  test('Service extensions - timeDilation', () async {
    final Iterable<Map<String, dynamic>> extensionChangedEvents = binding
        .getServiceExtensionStateChangedEvents('ext.flutter.timeDilation');
    Map<String, dynamic> extensionChangedEvent;
    Map<String, dynamic> result;

    expect(binding.frameScheduled, isFalse);
    expect(timeDilation, 1.0);
    result = await binding.testExtension(
      SchedulerServiceExtensions.timeDilation.name,
      <String, String>{},
    );
    expect(result, <String, String>{SchedulerServiceExtensions.timeDilation.name: 1.0.toString()});
    expect(timeDilation, 1.0);
    expect(extensionChangedEvents, isEmpty);
    result = await binding.testExtension(
      SchedulerServiceExtensions.timeDilation.name,
      <String, String>{SchedulerServiceExtensions.timeDilation.name: '100.0'},
    );
    expect(result, <String, String>{
      SchedulerServiceExtensions.timeDilation.name: 100.0.toString(),
    });
    expect(timeDilation, 100.0);
    expect(extensionChangedEvents.length, 1);
    extensionChangedEvent = extensionChangedEvents.last;
    expect(
      extensionChangedEvent['extension'],
      'ext.flutter.${SchedulerServiceExtensions.timeDilation.name}',
    );
    expect(extensionChangedEvent['value'], 100.0.toString());
    result = await binding.testExtension(
      SchedulerServiceExtensions.timeDilation.name,
      <String, String>{},
    );
    expect(result, <String, String>{
      SchedulerServiceExtensions.timeDilation.name: 100.0.toString(),
    });
    expect(timeDilation, 100.0);
    expect(extensionChangedEvents.length, 1);
    result = await binding.testExtension(
      SchedulerServiceExtensions.timeDilation.name,
      <String, String>{SchedulerServiceExtensions.timeDilation.name: '1.0'},
    );
    expect(result, <String, String>{SchedulerServiceExtensions.timeDilation.name: 1.0.toString()});
    expect(timeDilation, 1.0);
    expect(extensionChangedEvents.length, 2);
    extensionChangedEvent = extensionChangedEvents.last;
    expect(
      extensionChangedEvent['extension'],
      'ext.flutter.${SchedulerServiceExtensions.timeDilation.name}',
    );
    expect(extensionChangedEvent['value'], 1.0.toString());
    result = await binding.testExtension(
      SchedulerServiceExtensions.timeDilation.name,
      <String, String>{},
    );
    expect(result, <String, String>{SchedulerServiceExtensions.timeDilation.name: 1.0.toString()});
    expect(timeDilation, 1.0);
    expect(extensionChangedEvents.length, 2);
    expect(binding.frameScheduled, isFalse);

    testedExtensions.add(SchedulerServiceExtensions.timeDilation.name);
  });

  test('Service extensions - brightnessOverride', () async {
    final int viewId = binding.platformDispatcher.implicitView!.viewId;
    addTearDown(debugClearViewMetricsOverrides);
    final Iterable<Map<String, dynamic>> brightnessEvents = binding
        .getServiceExtensionStateChangedEventsFromNow(
          'ext.flutter.${FoundationServiceExtensions.brightnessOverride.name}',
        );
    final Iterable<Map<String, dynamic>> viewMetricsEvents = binding
        .getServiceExtensionStateChangedEventsFromNow(
          'ext.flutter.${FoundationServiceExtensions.viewMetricsOverride.name}',
        );
    Future<Map<String, dynamic>> call([String? value]) {
      return binding.testExtension(
        FoundationServiceExtensions.brightnessOverride.name,
        <String, String>{'value': ?value},
      );
    }

    final platform = ui.PlatformDispatcher.instance.platformBrightness.toString();

    // A read reports the brightness the binding's dispatcher reports.
    expect(await call(), <String, String>{'value': platform});
    expect(debugAllViewsMetricsOverride, isNull);
    expect(brightnessEvents, isEmpty);

    // A value sets the brightness of the override for every view, which the
    // dispatcher then reports. Clients that track viewMetricsOverride hear
    // about the change too.
    expect(await call('Brightness.dark'), <String, String>{'value': 'Brightness.dark'});
    expect(
      debugAllViewsMetricsOverride,
      const DebugViewMetricsOverride(platformBrightness: ui.Brightness.dark),
    );
    expect(debugViewMetricsOverrides, isEmpty);
    expect(brightnessEvents.length, 1);
    expect(brightnessEvents.last['value'], 'Brightness.dark');
    expect(viewMetricsEvents.length, 1);
    expect(json.decode(json.encode(viewMetricsEvents.last['value'])), <String, Object?>{
      'all': <String, Object?>{'platformBrightness': 'dark'},
    });

    // Asking for the same brightness changes nothing, and posts nothing.
    expect(await call('Brightness.dark'), <String, String>{'value': 'Brightness.dark'});
    expect(brightnessEvents.length, 1);
    expect(viewMetricsEvents.length, 1);

    // Only the brightness of the override is replaced.
    debugAllViewsMetricsOverride = const DebugViewMetricsOverride(
      platformBrightness: ui.Brightness.dark,
      boldText: true,
    );
    expect(await call('Brightness.light'), <String, String>{'value': 'Brightness.light'});
    expect(
      debugAllViewsMetricsOverride,
      const DebugViewMetricsOverride(platformBrightness: ui.Brightness.light, boldText: true),
    );
    expect(brightnessEvents.length, 2);
    expect(viewMetricsEvents.length, 2);

    // Any other value stops overriding the brightness, and only the brightness.
    expect(await call('system'), <String, String>{'value': platform});
    expect(debugAllViewsMetricsOverride, const DebugViewMetricsOverride(boldText: true));
    expect(brightnessEvents.length, 3);
    expect(brightnessEvents.last['value'], platform);
    expect(viewMetricsEvents.length, 3);

    // The implicit view's own entry outranks the override for every view, so
    // the reply reports the brightness from that entry.
    debugSetViewMetricsOverride(
      viewId,
      const DebugViewMetricsOverride(platformBrightness: ui.Brightness.light),
    );
    expect(await call('Brightness.dark'), <String, String>{'value': 'Brightness.light'});
    expect(brightnessEvents.length, 4);

    // Nothing is reassembled.
    expect(binding.reassembled, 0);

    testedExtensions.add(FoundationServiceExtensions.brightnessOverride.name);
  });

  test('Service extensions - viewMetricsOverride', () async {
    final int viewId = binding.platformDispatcher.views.single.viewId;
    // Every test in this file starts with no frame scheduled, and changing an
    // override schedules one. Tear-downs run last-registered-first, so this
    // runs after the registry is cleared, which can schedule another, and runs
    // even when an expectation below fails.
    addTearDown(() async {
      if (binding.frameScheduled) {
        await binding.doFrame();
      }
    });
    addTearDown(debugClearViewMetricsOverrides);
    // Every client listening for extension state changes has to learn about an
    // override, not just the one that asked for it.
    final Iterable<Map<String, dynamic>> extensionChangedEvents = binding
        .getServiceExtensionStateChangedEventsFromNow(
          'ext.flutter.${FoundationServiceExtensions.viewMetricsOverride.name}',
        );
    // The brightness of the override for every view is also the state of the
    // brightnessOverride extension.
    final Iterable<Map<String, dynamic>> brightnessEvents = binding
        .getServiceExtensionStateChangedEventsFromNow(
          'ext.flutter.${FoundationServiceExtensions.brightnessOverride.name}',
        );
    // The service extension machinery encodes the reply and the event as JSON
    // before a client sees them, so the assertions below are on that form.
    Object? encoded(Object? value) => json.decode(json.encode(value));
    Future<Object?> call(Map<String, String> parameters) async {
      return encoded(
        await binding.testExtension(
          FoundationServiceExtensions.viewMetricsOverride.name,
          parameters,
        ),
      );
    }

    Object? lastEventValue() => encoded(extensionChangedEvents.last['value']);

    const firstOverride = <String, Object?>{'devicePixelRatio': 3.5, 'boldText': true};
    const firstOverrideJson = '{"boldText": true, "devicePixelRatio": 3.5}';
    const secondOverride = <String, Object?>{
      'textScaling': <Object?>[
        <Object?>[1.0, 2.0],
      ],
    };
    final firstOverrideReply = <String, Object?>{
      'overrides': <String, Object?>{'$viewId': firstOverride},
    };

    // Reading with no override installed, with and without a viewId.
    expect(await call(<String, String>{'viewId': '$viewId'}), <String, Object?>{
      'overrides': <String, Object?>{},
    });
    expect(await call(<String, String>{}), <String, Object?>{'overrides': <String, Object?>{}});
    expect(extensionChangedEvents, isEmpty);

    // Installing an override. The reply and the event both carry the whole
    // registry, whatever the call was.
    expect(
      await call(<String, String>{'viewId': '$viewId', 'overrides': firstOverrideJson}),
      firstOverrideReply,
    );
    expect(
      debugViewMetricsOverrides[viewId],
      const DebugViewMetricsOverride(devicePixelRatio: 3.5, boldText: true),
    );
    expect(extensionChangedEvents.length, 1);
    expect(lastEventValue(), <String, Object?>{'$viewId': firstOverride});

    // Installing the same override again changes nothing, and says nothing.
    expect(
      await call(<String, String>{'viewId': '$viewId', 'overrides': firstOverrideJson}),
      firstOverrideReply,
    );
    expect(extensionChangedEvents.length, 1);

    // A second view's override: the event reports the whole registry, so that a
    // client that missed the earlier ones is not left with half of it.
    await call(<String, String>{
      'viewId': '${viewId + 1}',
      'overrides': '{"textScaling": [[1, 2]]}',
    });
    expect(extensionChangedEvents.length, 2);
    expect(lastEventValue(), <String, Object?>{
      '$viewId': firstOverride,
      '${viewId + 1}': secondOverride,
    });

    // A parameterless read returns the whole registry.
    expect(await call(<String, String>{}), <String, Object?>{
      'overrides': <String, Object?>{'$viewId': firstOverride, '${viewId + 1}': secondOverride},
    });
    expect(extensionChangedEvents.length, 2);

    await call(<String, String>{'viewId': '${viewId + 1}', 'overrides': '{}'});
    expect(extensionChangedEvents.length, 3);

    // Reading it back.
    expect(await call(<String, String>{'viewId': '$viewId'}), firstOverrideReply);
    expect(extensionChangedEvents.length, 3);

    // Setting partial padding and systemGestureInsets works and defaults omitted edges to 0.
    expect(
      await call(<String, String>{
        'viewId': '$viewId',
        'overrides': '{"padding": {"top": 48}, "systemGestureInsets": {"left": 20, "right": 20}}',
      }),
      <String, Object?>{
        'overrides': <String, Object?>{
          '$viewId': <String, Object?>{
            'padding': <String, Object?>{'left': 0.0, 'top': 48.0, 'right': 0.0, 'bottom': 0.0},
            'systemGestureInsets': <String, Object?>{
              'left': 20.0,
              'top': 0.0,
              'right': 20.0,
              'bottom': 0.0,
            },
          },
        },
      },
    );
    expect(
      debugViewMetricsOverrides[viewId],
      const DebugViewMetricsOverride(
        padding: FakeViewPadding(top: 48),
        systemGestureInsets: FakeViewPadding(left: 20, right: 20),
      ),
    );
    expect(extensionChangedEvents.length, 4);

    // Restore for subsequent checks.
    await call(<String, String>{'viewId': '$viewId', 'overrides': firstOverrideJson});
    expect(extensionChangedEvents.length, 5);

    // A malformed payload is rejected and leaves the installed override alone.
    await expectLater(
      call(<String, String>{'viewId': '$viewId', 'overrides': '{"devicePixelRatio": 0}'}),
      throwsA(isA<FormatException>()),
    );
    expect(
      debugViewMetricsOverrides[viewId],
      const DebugViewMetricsOverride(devicePixelRatio: 3.5, boldText: true),
    );

    // An unparsable viewId is rejected.
    await expectLater(
      call(<String, String>{'viewId': 'not-a-number'}),
      throwsA(isA<FormatException>()),
    );

    // A negative viewId is rejected.
    await expectLater(call(<String, String>{'viewId': '-1'}), throwsA(isA<FormatException>()));

    // A missing viewId is rejected when overrides is provided.
    await expectLater(call(<String, String>{'overrides': '{}'}), throwsA(isA<FormatException>()));

    // An overrides parameter that is not a JSON object, including null, is
    // rejected and leaves the installed override alone.
    for (final overrides in <String>['123', 'null']) {
      await expectLater(
        call(<String, String>{'viewId': '$viewId', 'overrides': overrides}),
        throwsA(isA<FormatException>()),
      );
    }
    expect(
      debugViewMetricsOverrides[viewId],
      const DebugViewMetricsOverride(devicePixelRatio: 3.5, boldText: true),
    );

    // Parameters the extension does not use, such as the isolateId that every
    // service extension call carries, are ignored.
    expect(
      await call(<String, String>{'viewId': '$viewId', 'isolateId': 'isolates/123'}),
      firstOverrideReply,
    );

    // Only a clearAll of 'true' clears.
    expect(
      await call(<String, String>{'viewId': '$viewId', 'clearAll': 'false'}),
      firstOverrideReply,
    );
    expect(extensionChangedEvents.length, 5);

    // Setting overrides to an empty object removes the entry.
    expect(await call(<String, String>{'viewId': '$viewId', 'overrides': '{}'}), <String, Object?>{
      'overrides': <String, Object?>{},
    });
    expect(debugViewMetricsOverrides, isEmpty);
    expect(extensionChangedEvents.length, 6);
    expect(lastEventValue(), <String, Object?>{});

    // Re-installing for the clearAll test below.
    await call(<String, String>{'viewId': '$viewId', 'overrides': firstOverrideJson});
    expect(extensionChangedEvents.length, 7);

    // Clearing everything ignores the other parameters.
    expect(
      await call(<String, String>{
        'clearAll': 'true',
        'viewId': '$viewId',
        'overrides': '{"boldText": true}',
      }),
      <String, Object?>{'overrides': <String, Object?>{}},
    );
    expect(debugViewMetricsOverrides, isEmpty);
    expect(extensionChangedEvents.length, 8);
    expect(lastEventValue(), <String, Object?>{});

    // Clearing again removes nothing, and says nothing.
    await call(<String, String>{'clearAll': 'true'});
    expect(extensionChangedEvents.length, 8);

    // A viewId of all names the override every view applies. The reply and the
    // event report it under all, next to the views' own entries.
    const allViewsOverride = <String, Object?>{'boldText': true};
    expect(
      await call(<String, String>{'viewId': 'all', 'overrides': '{"boldText": true}'}),
      <String, Object?>{
        'overrides': <String, Object?>{'all': allViewsOverride},
      },
    );
    expect(debugAllViewsMetricsOverride, const DebugViewMetricsOverride(boldText: true));
    expect(debugViewMetricsOverrides, isEmpty);
    expect(extensionChangedEvents.length, 9);
    expect(lastEventValue(), <String, Object?>{'all': allViewsOverride});

    // Writing it again changes nothing, and says nothing.
    await call(<String, String>{'viewId': 'all', 'overrides': '{"boldText": true}'});
    expect(extensionChangedEvents.length, 9);

    await call(<String, String>{'viewId': '$viewId', 'overrides': firstOverrideJson});
    expect(extensionChangedEvents.length, 10);
    expect(lastEventValue(), <String, Object?>{'all': allViewsOverride, '$viewId': firstOverride});

    // Naming it in a read returns every override, as any read does.
    expect(await call(<String, String>{'viewId': 'all'}), <String, Object?>{
      'overrides': <String, Object?>{'all': allViewsOverride, '$viewId': firstOverride},
    });

    // An empty object removes it, and leaves the views' entries alone.
    expect(await call(<String, String>{'viewId': 'all', 'overrides': '{}'}), firstOverrideReply);
    expect(debugAllViewsMetricsOverride, isNull);
    expect(extensionChangedEvents.length, 11);

    // clearAll removes it too.
    await call(<String, String>{'viewId': 'all', 'overrides': '{"boldText": true}'});
    expect(extensionChangedEvents.length, 12);
    expect(await call(<String, String>{'clearAll': 'true'}), <String, Object?>{
      'overrides': <String, Object?>{},
    });
    expect(debugAllViewsMetricsOverride, isNull);
    expect(extensionChangedEvents.length, 13);

    // The extension is the way tooling installs overrides, so the whole path,
    // from the handler and the registry to the replay and the binding, is
    // exercised once end to end.
    final observer = _MetricsObserver();
    binding.addObserver(observer);
    addTearDown(() => binding.removeObserver(observer));
    final double realRatio = binding.platformDispatcher.implicitView!.devicePixelRatio;

    await call(<String, String>{'viewId': '$viewId', 'overrides': '{"devicePixelRatio": 3.5}'});
    expect(observer.metricsChanged, 1);
    expect(binding.platformDispatcher.implicitView!.devicePixelRatio, 3.5);

    await call(<String, String>{'clearAll': 'true'});
    expect(observer.metricsChanged, 2);
    expect(binding.platformDispatcher.implicitView!.devicePixelRatio, realRatio);

    await call(<String, String>{'viewId': 'all', 'overrides': '{"devicePixelRatio": 2.5}'});
    expect(observer.metricsChanged, 3);
    expect(binding.platformDispatcher.implicitView!.devicePixelRatio, 2.5);

    await call(<String, String>{'clearAll': 'true'});
    expect(observer.metricsChanged, 4);
    expect(binding.platformDispatcher.implicitView!.devicePixelRatio, realRatio);
    expect(extensionChangedEvents.length, 17);

    // A change of the brightness of the override for every view also posts the
    // brightnessOverride event.
    expect(brightnessEvents, isEmpty);
    final platform = ui.PlatformDispatcher.instance.platformBrightness.toString();
    await call(<String, String>{'viewId': 'all', 'overrides': '{"platformBrightness": "dark"}'});
    expect(brightnessEvents.length, 1);
    expect(brightnessEvents.last['value'], 'Brightness.dark');

    // A change of its other metrics is not a change of its brightness, and
    // neither is a change of a view's own brightness.
    await call(<String, String>{
      'viewId': 'all',
      'overrides': '{"platformBrightness": "dark", "boldText": true}',
    });
    await call(<String, String>{
      'viewId': '$viewId',
      'overrides': '{"platformBrightness": "light"}',
    });
    expect(brightnessEvents.length, 1);

    // Removing it, or every override, removes its brightness.
    await call(<String, String>{'viewId': '$viewId', 'overrides': '{}'});
    await call(<String, String>{'viewId': 'all', 'overrides': '{}'});
    expect(brightnessEvents.length, 2);
    expect(brightnessEvents.last['value'], platform);
    await call(<String, String>{'viewId': 'all', 'overrides': '{"platformBrightness": "dark"}'});
    await call(<String, String>{'clearAll': 'true'});
    expect(brightnessEvents.length, 4);
    expect(brightnessEvents.last['value'], platform);
    expect(extensionChangedEvents.length, 24);

    testedExtensions.add(FoundationServiceExtensions.viewMetricsOverride.name);
  });

  test('Service extensions - activeDevToolsServerAddress', () async {
    Map<String, dynamic> result;
    result = await binding.testExtension(
      FoundationServiceExtensions.activeDevToolsServerAddress.name,
      <String, String>{},
    );
    var serverAddress = result['value'] as String;
    expect(serverAddress, '');
    result = await binding.testExtension(
      FoundationServiceExtensions.activeDevToolsServerAddress.name,
      <String, String>{'value': 'http://127.0.0.1:9101'},
    );
    serverAddress = result['value'] as String;
    expect(serverAddress, 'http://127.0.0.1:9101');
    result = await binding.testExtension(
      FoundationServiceExtensions.activeDevToolsServerAddress.name,
      <String, String>{'value': 'http://127.0.0.1:9102'},
    );
    serverAddress = result['value'] as String;
    expect(serverAddress, 'http://127.0.0.1:9102');

    testedExtensions.add(FoundationServiceExtensions.activeDevToolsServerAddress.name);
  });

  test('Service extensions - connectedVmServiceUri', () async {
    Map<String, dynamic> result;
    result = await binding.testExtension(
      FoundationServiceExtensions.connectedVmServiceUri.name,
      <String, String>{},
    );
    var serverAddress = result['value'] as String;
    expect(serverAddress, '');
    result = await binding.testExtension(
      FoundationServiceExtensions.connectedVmServiceUri.name,
      <String, String>{'value': 'http://127.0.0.1:54669/kMUMseKAnog=/'},
    );
    serverAddress = result['value'] as String;
    expect(serverAddress, 'http://127.0.0.1:54669/kMUMseKAnog=/');
    result = await binding.testExtension(
      FoundationServiceExtensions.connectedVmServiceUri.name,
      <String, String>{'value': 'http://127.0.0.1:54000/kMUMseKAnog=/'},
    );
    serverAddress = result['value'] as String;
    expect(serverAddress, 'http://127.0.0.1:54000/kMUMseKAnog=/');

    testedExtensions.add(FoundationServiceExtensions.connectedVmServiceUri.name);
  });
}

class _MetricsObserver with WidgetsBindingObserver {
  int metricsChanged = 0;

  @override
  void didChangeMetrics() => metricsChanged += 1;
}
