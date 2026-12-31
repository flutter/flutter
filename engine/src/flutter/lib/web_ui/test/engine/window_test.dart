// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/ui.dart' as ui;
import 'package:ui/ui_web/src/ui_web.dart' as ui_web;

import '../common/matchers.dart';
import '../common/test_initialization.dart';

const int kPhysicalKeyA = 0x00070004;
const int kLogicalKeyA = 0x00000000061;

EnginePlatformDispatcher get dispatcher => EnginePlatformDispatcher.instance;
EngineFlutterWindow get myWindow => dispatcher.implicitView!;

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

void testMain() {
  setUpImplicitView();

  test('onTextScaleFactorChanged preserves the zone', () {
    final Zone innerZone = Zone.current.fork();

    innerZone.runGuarded(() {
      void callback() {
        expect(Zone.current, innerZone);
      }

      myWindow.onTextScaleFactorChanged = callback;

      // Test that the getter returns the exact same callback, e.g. it doesn't wrap it.
      expect(myWindow.onTextScaleFactorChanged, same(callback));
    });

    EnginePlatformDispatcher.instance.invokeOnTextScaleFactorChanged();
  });

  test('onPlatformBrightnessChanged preserves the zone', () {
    final Zone innerZone = Zone.current.fork();

    innerZone.runGuarded(() {
      void callback() {
        expect(Zone.current, innerZone);
      }

      myWindow.onPlatformBrightnessChanged = callback;

      // Test that the getter returns the exact same callback, e.g. it doesn't wrap it.
      expect(myWindow.onPlatformBrightnessChanged, same(callback));
    });

    EnginePlatformDispatcher.instance.invokeOnPlatformBrightnessChanged();
  });

  test('onMetricsChanged preserves the zone', () {
    final Zone innerZone = Zone.current.fork();

    innerZone.runGuarded(() {
      void callback() {
        expect(Zone.current, innerZone);
      }

      myWindow.onMetricsChanged = callback;

      // Test that the getter returns the exact same callback, e.g. it doesn't wrap it.
      expect(myWindow.onMetricsChanged, same(callback));
    });

    EnginePlatformDispatcher.instance.invokeOnMetricsChanged();
  });

  test('onLocaleChanged preserves the zone', () {
    final Zone innerZone = Zone.current.fork();

    innerZone.runGuarded(() {
      void callback() {
        expect(Zone.current, innerZone);
      }

      myWindow.onLocaleChanged = callback;

      // Test that the getter returns the exact same callback, e.g. it doesn't wrap it.
      expect(myWindow.onLocaleChanged, same(callback));
    });

    EnginePlatformDispatcher.instance.invokeOnLocaleChanged();
  });

  test('onBeginFrame preserves the zone', () {
    final Zone innerZone = Zone.current.fork();

    innerZone.runGuarded(() {
      void callback(Duration _) {
        expect(Zone.current, innerZone);
      }

      myWindow.onBeginFrame = callback;

      // Test that the getter returns the exact same callback, e.g. it doesn't wrap it.
      expect(myWindow.onBeginFrame, same(callback));
    });

    EnginePlatformDispatcher.instance.invokeOnBeginFrame(Duration.zero);
  });

  test('onReportTimings preserves the zone', () {
    final Zone innerZone = Zone.current.fork();

    innerZone.runGuarded(() {
      void callback(List<dynamic> _) {
        expect(Zone.current, innerZone);
      }

      myWindow.onReportTimings = callback;

      // Test that the getter returns the exact same callback, e.g. it doesn't wrap it.
      expect(myWindow.onReportTimings, same(callback));
    });

    EnginePlatformDispatcher.instance.invokeOnReportTimings(<ui.FrameTiming>[]);
  });

  test('onDrawFrame preserves the zone', () {
    final Zone innerZone = Zone.current.fork();

    innerZone.runGuarded(() {
      void callback() {
        expect(Zone.current, innerZone);
      }

      myWindow.onDrawFrame = callback;

      // Test that the getter returns the exact same callback, e.g. it doesn't wrap it.
      expect(myWindow.onDrawFrame, same(callback));
    });

    EnginePlatformDispatcher.instance.invokeOnDrawFrame();
  });

  test('onPointerDataPacket preserves the zone', () {
    final Zone innerZone = Zone.current.fork();

    innerZone.runGuarded(() {
      void callback(ui.PointerDataPacket _) {
        expect(Zone.current, innerZone);
      }

      myWindow.onPointerDataPacket = callback;

      // Test that the getter returns the exact same callback, e.g. it doesn't wrap it.
      expect(myWindow.onPointerDataPacket, same(callback));
    });

    EnginePlatformDispatcher.instance.invokeOnPointerDataPacket(const ui.PointerDataPacket());
  });

  test('invokeOnKeyData returns normally when onKeyData is null', () {
    const keyData = ui.KeyData(
      timeStamp: Duration(milliseconds: 1),
      type: ui.KeyEventType.repeat,
      physical: kPhysicalKeyA,
      logical: kLogicalKeyA,
      character: 'a',
      synthesized: true,
    );
    expect(() {
      EnginePlatformDispatcher.instance.invokeOnKeyData(keyData, (bool result) {
        expect(result, isFalse);
      });
    }, returnsNormally);
  });

  test('onKeyData preserves the zone', () {
    final Zone innerZone = Zone.current.fork();

    innerZone.runGuarded(() {
      bool onKeyData(ui.KeyData _) {
        expect(Zone.current, innerZone);
        return false;
      }

      myWindow.onKeyData = onKeyData;

      // Test that the getter returns the exact same onKeyData, e.g. it doesn't
      // wrap it.
      expect(myWindow.onKeyData, same(onKeyData));
    });

    const keyData = ui.KeyData(
      timeStamp: Duration(milliseconds: 1),
      type: ui.KeyEventType.repeat,
      physical: kPhysicalKeyA,
      logical: kLogicalKeyA,
      character: 'a',
      synthesized: true,
    );
    EnginePlatformDispatcher.instance.invokeOnKeyData(keyData, (bool result) {
      expect(result, isFalse);
    });

    myWindow.onKeyData = null;
  });

  test('onSemanticsEnabledChanged preserves the zone', () {
    final Zone innerZone = Zone.current.fork();

    innerZone.runGuarded(() {
      void callback() {
        expect(Zone.current, innerZone);
      }

      myWindow.onSemanticsEnabledChanged = callback;

      // Test that the getter returns the exact same callback, e.g. it doesn't wrap it.
      expect(myWindow.onSemanticsEnabledChanged, same(callback));
    });

    EnginePlatformDispatcher.instance.invokeOnSemanticsEnabledChanged();
  });

  test('onSemanticsActionEvent preserves the zone', () {
    final Zone innerZone = Zone.current.fork();

    innerZone.runGuarded(() {
      void callback(ui.SemanticsActionEvent _) {
        expect(Zone.current, innerZone);
      }

      ui.PlatformDispatcher.instance.onSemanticsActionEvent = callback;

      // Test that the getter returns the exact same callback, e.g. it doesn't wrap it.
      expect(ui.PlatformDispatcher.instance.onSemanticsActionEvent, same(callback));
    });

    EnginePlatformDispatcher.instance.invokeOnSemanticsAction(
      myWindow.viewId,
      0,
      ui.SemanticsAction.tap,
      null,
    );
  });

  test('onSemanticsActionEvent delays action until after frame', () async {
    final eventLog = <ui.SemanticsAction>[];

    void callback(ui.SemanticsActionEvent event) {
      eventLog.add(event.type);
    }

    ui.PlatformDispatcher.instance.onSemanticsActionEvent = callback;

    // Outside frame: action must be sent immediately
    EnginePlatformDispatcher.instance.invokeOnSemanticsAction(
      myWindow.viewId,
      0,
      ui.SemanticsAction.focus,
      null,
    );

    expect(eventLog, [ui.SemanticsAction.focus]);
    eventLog.clear();

    var tapCalled = false;
    EnginePlatformDispatcher.instance.onBeginFrame = (_) {
      // Inside onBeginFrame: should be delayed
      EnginePlatformDispatcher.instance.invokeOnSemanticsAction(
        myWindow.viewId,
        0,
        ui.SemanticsAction.tap,
        null,
      );
      tapCalled = true;
    };

    var increaseCalled = false;
    EnginePlatformDispatcher.instance.onDrawFrame = () {
      // Inside onDrawFrame: should be delayed
      EnginePlatformDispatcher.instance.invokeOnSemanticsAction(
        myWindow.viewId,
        0,
        ui.SemanticsAction.increase,
        null,
      );
      increaseCalled = true;
    };

    final frameCompleter = Completer<void>();
    FrameService.instance.onFinishedRenderingFrame = () {
      frameCompleter.complete();
    };

    FrameService.instance.scheduleFrame();
    await frameCompleter.future;

    // Even though invokeOnSemanticsAction was called for tap and increase
    // actions the actions have not yet been delivered to the framework, because
    // the actions happened inside onBeginFrame and onDrawFrame. The events are
    // queues in zero-length timers.
    expect(tapCalled, isTrue);
    expect(increaseCalled, isTrue);
    expect(eventLog, isEmpty);

    // Flush the timers after the frame.
    await Future<void>.delayed(Duration.zero);

    // Now the events should be delivered.
    expect(eventLog, [ui.SemanticsAction.tap, ui.SemanticsAction.increase]);
  });

  test('onAccessibilityFeaturesChanged preserves the zone', () {
    final Zone innerZone = Zone.current.fork();

    innerZone.runGuarded(() {
      void callback() {
        expect(Zone.current, innerZone);
      }

      myWindow.onAccessibilityFeaturesChanged = callback;

      // Test that the getter returns the exact same callback, e.g. it doesn't wrap it.
      expect(myWindow.onAccessibilityFeaturesChanged, same(callback));
    });

    EnginePlatformDispatcher.instance.invokeOnAccessibilityFeaturesChanged();
  });

  test('onAccessibilityFeaturesChanged is called when semantics is enabled', () {
    var a11yChangeInvoked = false;
    myWindow.onAccessibilityFeaturesChanged = () {
      a11yChangeInvoked = true;
    };

    expect(EngineSemantics.instance.semanticsEnabled, isFalse);
    EngineSemantics.instance.semanticsEnabled = true;

    expect(EngineSemantics.instance.semanticsEnabled, isTrue);
    expect(a11yChangeInvoked, isTrue);
  });

  test('onPlatformMessage preserves the zone', () {
    final Zone innerZone = Zone.current.fork();

    innerZone.runGuarded(() {
      void callback(String _, ByteData? _, void Function(ByteData?)? _) {
        expect(Zone.current, innerZone);
      }

      myWindow.onPlatformMessage = callback;

      // Test that the getter returns the exact same callback, e.g. it doesn't wrap it.
      expect(myWindow.onPlatformMessage, same(callback));
    });

    EnginePlatformDispatcher.instance.invokeOnPlatformMessage('foo', null, (ByteData? data) {
      // Not testing anything here.
    });
  });

  test('sendPlatformMessage preserves the zone', () async {
    final completer = Completer<void>();
    final Zone innerZone = Zone.current.fork();

    innerZone.runGuarded(() {
      final inputData = ByteData(4);
      inputData.setUint32(0, 42);
      myWindow.sendPlatformMessage('flutter/debug-echo', inputData, (ByteData? outputData) {
        expect(Zone.current, innerZone);
        completer.complete();
      });
    });

    await completer.future;
  });

  test('sendPlatformMessage responds even when channel is unknown', () async {
    var responded = false;

    final inputData = ByteData(4);
    inputData.setUint32(0, 42);
    myWindow.sendPlatformMessage('flutter/__unknown__channel__', null, (ByteData? outputData) {
      responded = true;
      expect(outputData, isNull);
    });

    await Future<void>.delayed(const Duration(milliseconds: 1));
    expect(responded, isTrue);
  });

  test('onFrameDataChanged preserves the zone', () {
    final Zone innerZone = Zone.current.fork();

    innerZone.runGuarded(() {
      void callback() {
        expect(Zone.current, innerZone);
      }

      myWindow.onFrameDataChanged = callback;

      // Test that the getter returns the exact same callback, e.g. it doesn't wrap it.
      expect(myWindow.onFrameDataChanged, same(callback));
    });

    EnginePlatformDispatcher.instance.invokeOnFrameDataChanged();
  });

  // Emulates the framework sending a request for screen orientation lock.
  Future<bool> sendSetPreferredOrientations(List<dynamic> orientations) {
    final completer = Completer<bool>();
    final ByteData? inputData = const JSONMethodCodec().encodeMethodCall(
      MethodCall('SystemChrome.setPreferredOrientations', orientations),
    );

    myWindow.sendPlatformMessage('flutter/platform', inputData, (ByteData? outputData) {
      const MethodCodec codec = JSONMethodCodec();
      completer.complete(codec.decodeEnvelope(outputData!) as bool);
    });

    return completer.future;
  }

  // Regression test for https://github.com/flutter/flutter/issues/88269
  test('sets preferred screen orientation', () async {
    final DomScreen? original = domWindow.screen;

    final lockCalls = <String>[];
    var unlockCount = 0;
    var simulateError = false;

    // The `orientation` property cannot be overridden, so this test overrides the entire `screen`.
    domWindow['screen'] = <String, Object?>{
      'orientation': <String, Object?>{
        'lock': (String lockType) {
          lockCalls.add(lockType);
          if (simulateError) {
            throw Error();
          }
          return Future<JSNumber>.value(0.toJS).toJS;
        }.toJS,
        'unlock': () {
          unlockCount += 1;
        }.toJS,
      },
    }.jsify();

    // Sanity-check the test setup.
    expect(lockCalls, <String>[]);
    expect(unlockCount, 0);
    await domWindow.screen!.orientation!.lock('hi');
    domWindow.screen!.orientation!.unlock();
    expect(lockCalls, <String>['hi']);
    expect(unlockCount, 1);
    lockCalls.clear();
    unlockCount = 0;

    expect(await sendSetPreferredOrientations(<dynamic>['DeviceOrientation.portraitUp']), isTrue);
    expect(lockCalls, <String>[ScreenOrientation.lockTypePortraitPrimary]);
    expect(unlockCount, 0);
    lockCalls.clear();
    unlockCount = 0;

    expect(await sendSetPreferredOrientations(<dynamic>['DeviceOrientation.portraitDown']), isTrue);
    expect(lockCalls, <String>[ScreenOrientation.lockTypePortraitSecondary]);
    expect(unlockCount, 0);
    lockCalls.clear();
    unlockCount = 0;

    expect(
      await sendSetPreferredOrientations(<dynamic>['DeviceOrientation.landscapeLeft']),
      isTrue,
    );
    expect(lockCalls, <String>[ScreenOrientation.lockTypeLandscapePrimary]);
    expect(unlockCount, 0);
    lockCalls.clear();
    unlockCount = 0;

    expect(
      await sendSetPreferredOrientations(<dynamic>['DeviceOrientation.landscapeRight']),
      isTrue,
    );
    expect(lockCalls, <String>[ScreenOrientation.lockTypeLandscapeSecondary]);
    expect(unlockCount, 0);
    lockCalls.clear();
    unlockCount = 0;

    expect(await sendSetPreferredOrientations(<dynamic>[]), isTrue);
    expect(lockCalls, <String>[]);
    expect(unlockCount, 1);
    lockCalls.clear();
    unlockCount = 0;

    simulateError = true;
    expect(
      await sendSetPreferredOrientations(<dynamic>['DeviceOrientation.portraitDown']),
      isFalse,
    );
    expect(lockCalls, <String>[ScreenOrientation.lockTypePortraitSecondary]);
    expect(unlockCount, 0);

    domWindow['screen'] = original;
  });

  /// Regression test for https://github.com/flutter/flutter/issues/66128.
  test("setPreferredOrientation responds even if browser doesn't support api", () async {
    final DomScreen? original = domWindow.screen;

    // The `orientation` property cannot be overridden, so this test overrides the entire `screen`.
    domWindow['screen'] = <Object?, Object?>{'orientation': null}.jsify();
    expect(domWindow.screen!.orientation, isNull);
    expect(await sendSetPreferredOrientations(<dynamic>[]), isFalse);
    domWindow['screen'] = original;
  });

  test('SingletonFlutterWindow implements locale, locales, and locale change notifications', () {
    // This will count how many times we notified about locale changes.
    var localeChangedCount = 0;
    myWindow.onLocaleChanged = () {
      localeChangedCount += 1;
    };

    // We populate the initial list of locales automatically (only test that we
    // got some locales; some contributors may be in different locales, so we
    // can't test the exact contents).
    expect(myWindow.locale, isA<ui.Locale>());
    expect(myWindow.locales, isNotEmpty);

    // Trigger a change notification (reset locales because the notification
    // doesn't actually change the list of languages; the test only observes
    // that the list is populated again).
    EnginePlatformDispatcher.instance.debugResetLocales();
    expect(myWindow.locales, isEmpty);
    expect(myWindow.locale, equals(const ui.Locale.fromSubtags()));
    expect(localeChangedCount, 0);
    domWindow.dispatchEvent(createDomEvent('Event', 'languagechange'));
    expect(myWindow.locales, isNotEmpty);
    expect(localeChangedCount, 1);
  });

  test('dispatches browser event asynchronously on flutter/service_worker channel', () async {
    // Each dispatcher tracks its own first frame, and only the first one. The
    // singleton's is already over by now, because previous tests pump frames on
    // it, so this test brings its own dispatcher, like 'registration' below, to
    // make the frame it pumps really the first one.
    final ownDispatcher = EnginePlatformDispatcher();
    addTearDown(ownDispatcher.dispose);

    var eventCount = 0;
    final DomEventListener listener = createDomEventListener((DomEvent e) => eventCount++);
    domWindow.addEventListener('flutter-first-frame', listener);
    addTearDown(() => domWindow.removeEventListener('flutter-first-frame', listener));

    // The event is dispatched from an animation frame callback, so an animation
    // frame is long enough to observe one that was sent.
    Future<void> awaitAnimationFrame() {
      final completer = Completer<void>();
      domWindow.requestAnimationFrame((_) => Timer.run(completer.complete));
      return completer.future;
    }

    ownDispatcher.sendPlatformMessage(
      'flutter/service_worker',
      ByteData(0),
      (ByteData? outputData) {},
    );

    // The event waits for the first frame to be on screen, which hasn't happened
    // yet.
    await awaitAnimationFrame();
    expect(eventCount, 0);

    // This frame renders no scene, but a first frame that rendered nothing is
    // still a first frame, so ending it releases the event with nothing left to
    // wait for. Ending the frame resolves what the dispatch is waiting on
    // synchronously, so the dispatch is queued from a microtask, which runs
    // before the animation frame below.
    ownDispatcher.invokeOnDrawFrame();
    await awaitAnimationFrame();
    expect(eventCount, 1);
  });

  test('sets global html attributes', () {
    final DomElement host = createDomHTMLDivElement();
    final view = EngineFlutterView(dispatcher, host);

    expect(host.getAttribute('flt-renderer'), 'canvaskit');
    expect(host.getAttribute('flt-build-mode'), 'debug');

    view.dispose();
  });

  test('in full-page mode, Flutter window replaces viewport meta tags', () {
    final DomHTMLMetaElement existingMeta = createDomHTMLMetaElement()
      ..name = 'viewport'
      ..content = 'foo=bar';
    domDocument.head!.append(existingMeta);
    expect(existingMeta.isConnected, isTrue);

    final EngineFlutterWindow implicitView = EngineFlutterView.implicit(dispatcher, null);
    // The existing viewport meta tag should've been removed.
    expect(existingMeta.isConnected, isFalse);
    // And a new one should've been added.
    final newMeta = domDocument.head!.querySelector('meta[name="viewport"]') as DomHTMLMetaElement?;
    expect(newMeta, isNotNull);
    newMeta!;
    expect(newMeta.getAttribute('flt-viewport'), isNotNull);
    expect(newMeta.name, 'viewport');
    expect(newMeta.content, contains('width=device-width'));
    expect(newMeta.content, contains('initial-scale=1.0'));
    // WCAG 2 compliance checks
    expect(newMeta.content, contains('maximum-scale=5.0'));
    expect(
      newMeta.content,
      allOf(isNot(contains('maximum-scale=1.0')), isNot(contains('user-scalable=no'))),
    );
    implicitView.dispose();
  });

  test('auto-view-id', () {
    final DomElement host = createDomHTMLDivElement();
    final EngineFlutterView implicit1 = EngineFlutterView.implicit(dispatcher, host);
    final EngineFlutterView implicit2 = EngineFlutterView.implicit(dispatcher, host);

    expect(implicit1.viewId, kImplicitViewId);
    expect(implicit2.viewId, kImplicitViewId);

    final view1 = EngineFlutterView(dispatcher, host);
    final view2 = EngineFlutterView(dispatcher, host);
    final view3 = EngineFlutterView(dispatcher, host);

    expect(view1.viewId, isNot(kImplicitViewId));
    expect(view2.viewId, isNot(kImplicitViewId));
    expect(view3.viewId, isNot(kImplicitViewId));

    expect(view1.viewId, isNot(view2.viewId));
    expect(view2.viewId, isNot(view3.viewId));
    expect(view3.viewId, isNot(view1.viewId));

    implicit1.dispose();
    implicit2.dispose();
    view1.dispose();
    view2.dispose();
    view3.dispose();
  });

  test('registration', () {
    final DomHTMLDivElement host = createDomHTMLDivElement();
    final dispatcher = EnginePlatformDispatcher();
    expect(dispatcher.viewManager.views, isEmpty);

    // Creating the view shouldn't register it.
    final view = EngineFlutterView(dispatcher, host);
    expect(dispatcher.viewManager.views, isEmpty);
    dispatcher.viewManager.registerView(view);
    expect(dispatcher.viewManager.views, <EngineFlutterView>[view]);

    // Disposing the view shouldn't unregister it.
    view.dispose();
    expect(dispatcher.viewManager.views, <EngineFlutterView>[view]);

    dispatcher.dispose();
  });

  test('dispose', () {
    final DomHTMLDivElement host = createDomHTMLDivElement();
    final view = EngineFlutterView(EnginePlatformDispatcher.instance, host);

    // First, let's make sure the view's root element was inserted into the
    // host, and the dimensions provider is active.
    expect(view.dom.rootElement.parentElement, host);
    expect(view.dimensionsProvider.isClosed, isFalse);

    // Now, let's dispose the view and make sure its root element was removed,
    // and the dimensions provider is closed.
    view.dispose();
    expect(view.dom.rootElement.parentElement, isNull);
    expect(view.dimensionsProvider.isClosed, isTrue);

    // Can't render into a disposed view.
    expect(() => view.render(ui.SceneBuilder().build()), throwsAssertionError);

    // Can't update semantics on a disposed view.
    expect(() => view.updateSemantics(ui.SemanticsUpdateBuilder().build()), throwsAssertionError);
  });

  group('resizing', () {
    late DomHTMLDivElement host;
    late EngineFlutterView view;
    late int metricsChangedCount;

    setUp(() async {
      EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(2.5);
      host = createDomHTMLDivElement();
      view = EngineFlutterView(EnginePlatformDispatcher.instance, host);

      host.style
        ..width = '10px'
        ..height = '10px';
      domDocument.body!.append(host);

      // Let the DOM settle before starting the test, so we don't get the first
      // 10,10 Size in the test. Otherwise, the ResizeObserver may trigger
      // unexpectedly after the test has started, and break our "first" result.
      await view.onResize.first;

      metricsChangedCount = 0;
      view.platformDispatcher.onMetricsChanged = () {
        metricsChangedCount++;
      };
    });

    tearDown(() {
      view.dispose();
      host.remove();
      EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(null);
      view.platformDispatcher.onMetricsChanged = null;
    });

    test('listens to resize', () async {
      // Initial size is 10x10, with a 2.5 dpr, is equal to 25x25 physical pixels.
      expect(view.physicalSize, const ui.Size(25.0, 25.0));
      expect(metricsChangedCount, 0);

      // Simulate the browser resizing the host to 20x20.
      host.style
        ..width = '20px'
        ..height = '20px';
      await view.onResize.first;
      expect(view.physicalSize, const ui.Size(50.0, 50.0));
      expect(metricsChangedCount, 1);
    });

    test('maintains debugPhysicalSizeOverride', () async {
      // Initial size is 10x10, with a 2.5 dpr, is equal to 25x25 physical pixels.
      expect(view.physicalSize, const ui.Size(25.0, 25.0));

      view.debugPhysicalSizeOverride = const ui.Size(100.0, 100.0);
      view.debugForceResize();
      expect(view.physicalSize, const ui.Size(100.0, 100.0));

      // Resize the host to 20x20.
      host.style
        ..width = '20px'
        ..height = '20px';
      await view.onResize.first;
      // The view should maintain the debugPhysicalSizeOverride.
      expect(view.physicalSize, const ui.Size(100.0, 100.0));
    });

    test('can resize host', () async {
      // Reset host style, so it tightly wraps the rootElement of the view.
      // This style change will trigger a "onResize" event when all the DOM
      // operations settle that we must await before taking measurements.
      host.style
        ..display = 'inline-block'
        ..width = 'auto'
        ..height = 'auto';

      // Resize the host to 20x20 (physical pixels).
      view.handleFrameworkResize(const ui.Size.square(50));

      // The view's physicalSize should be updated too.
      expect(view.physicalSize, const ui.Size(50.0, 50.0));

      await view.onResize.first;

      // The host tightly wraps the rootElement:
      expect(view.physicalSize, const ui.Size(50.0, 50.0));

      // Inspect the rootElement directly:
      expect(view.dom.rootElement.clientWidth, 50 / view.devicePixelRatio);
      expect(view.dom.rootElement.clientHeight, 50 / view.devicePixelRatio);
    });
  });

  group('physicalConstraints', () {
    const dpr = 2.5;
    late DomHTMLDivElement host;
    late EngineFlutterView view;

    setUp(() async {
      EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(dpr);
      host = createDomHTMLDivElement()
        ..style.width = '640px'
        ..style.height = '480px';
      domDocument.body!.append(host);
    });

    tearDown(() {
      host.remove();
      EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(null);
    });

    test('JsViewConstraints are passed and used to compute physicalConstraints', () {
      view = EngineFlutterView(
        EnginePlatformDispatcher.instance,
        host,
        viewConstraints: JsViewConstraints(minHeight: 320, maxHeight: double.infinity),
      );

      // All the metrics until now have been expressed in logical pixels, because
      // they're coming from CSS/the browser, which works in logical pixels.
      expect(
        view.physicalConstraints,
        const ViewConstraints(
              minHeight: 320,
              // ignore: avoid_redundant_argument_values
              maxHeight: double.infinity,
              minWidth: 640,
              maxWidth: 640,
              // However the framework expects physical pixels, so we multiply our expectations
              // by the current DPR (2.5)
            ) *
            dpr,
      );
    });
  });

  group('accessibility placeholder', () {
    late DomHTMLDivElement host;

    setUp(() {
      // A view only gets a placeholder while semantics is off, so make sure
      // no earlier test left it enabled.
      EngineSemantics.instance.semanticsEnabled = false;
      host = createDomHTMLDivElement()
        ..style.width = '640px'
        ..style.height = '480px';
      domDocument.body!.append(host);
    });

    tearDown(() {
      host.remove();
      EngineSemantics.instance.semanticsEnabled = false;
    });

    // These tests are about the contract `EngineFlutterView` owns: it tells the
    // semantics helper when a view appears and disappears. Where the
    // placeholder actually lands differs by form factor and is covered in
    // `semantics_helper_test.dart`.
    //
    // A recorder is swapped in *after* the implicit view has registered, so
    // each test sees only the calls made by the view it creates. Asserting on
    // global placeholder counts instead would be ambiguous: on desktop all
    // views share one placeholder, so the count does not move.
    // See https://github.com/flutter/flutter/issues/152838
    late _RecordingSemanticsEnabler recorder;

    void useRecordingEnabler() {
      final SemanticsHelper helper = EngineSemantics.instance.semanticsHelper;
      final SemanticsEnabler original = helper.semanticsEnabler;
      recorder = _RecordingSemanticsEnabler();
      helper.semanticsEnabler = recorder;
      // Put the real enabler back before the implicit view is disposed, so it
      // can still clean up the placeholder it registered.
      addTearDown(() => helper.semanticsEnabler = original);
    }

    test('is registered when a view is created', () {
      useRecordingEnabler();

      final view = EngineFlutterView(EnginePlatformDispatcher.instance, host);
      addTearDown(view.dispose);

      expect(recorder.added, <DomElement>[view.dom.rootElement]);
      expect(recorder.removed, isEmpty);
    });

    test('is deregistered when the view is disposed', () {
      useRecordingEnabler();

      final view = EngineFlutterView(EnginePlatformDispatcher.instance, host);
      view.dispose();

      // A placeholder left behind by a disposed view would be detached, and
      // its 0x0 bounding box would make the mobile activation check read a tap
      // at the page origin as a hit on its center.
      expect(recorder.removed, <DomElement>[view.dom.rootElement]);
    });

    test('is not registered when semantics is already enabled', () {
      EngineSemantics.instance.semanticsEnabled = true;
      useRecordingEnabler();

      final view = EngineFlutterView(EnginePlatformDispatcher.instance, host);
      addTearDown(view.dispose);

      expect(recorder.added, isEmpty);
    });

    test('every placeholder goes away when semantics turns on', () {
      final DomHTMLDivElement secondHost = createDomHTMLDivElement();
      domDocument.body!.append(secondHost);
      addTearDown(() => secondHost.remove());

      final firstView = EngineFlutterView(EnginePlatformDispatcher.instance, host);
      addTearDown(firstView.dispose);
      final secondView = EngineFlutterView(EnginePlatformDispatcher.instance, secondHost);
      addTearDown(secondView.dispose);

      // The real enablers, and the real activation path a semantics update
      // takes.
      EngineSemantics.instance.didReceiveSemanticsUpdate();

      expect(EngineSemantics.instance.semanticsEnabled, isTrue);
      expect(EngineSemantics.instance.semanticsHelper.semanticsEnabler.placeholders, isEmpty);
      expect(domDocument.querySelector('flt-semantics-placeholder'), isNull);
    });
  });

  group('keyboard resize behavior', () {
    setUp(() {
      // Simulate keyboard being up.
      textEditing.isEditing = true;
      ui_web.browser.debugOperatingSystemOverride = ui_web.OperatingSystem.android;
    });

    tearDown(() {
      textEditing.isEditing = false;
      ui_web.browser.debugOperatingSystemOverride = null;
    });

    // Makes the view measure `size` as the size of the viewport (or its actual
    // size, for null), and has the browser tell the view about the resize.
    Future<void> resizeViewport(ui.Size? size) async {
      myWindow.debugPhysicalSizeOverride = size;
      final Future<void> resized = myWindow.onResize.first;
      (domWindow.visualViewport ?? domWindow).dispatchEvent(createDomEvent('Event', 'resize'));
      await resized;
    }

    test('physicalSize remains unchanged when keyboard is up', () {
      final ui.Size initialPhysicalSize = myWindow.physicalSize;

      // Pick a smaller size.
      final ui.Size newSize = initialPhysicalSize ~/ 2;
      myWindow.handleFrameworkResize(newSize);

      // View's `physicalSize` should remain unchanged.
      expect(myWindow.physicalSize, initialPhysicalSize);
    });

    test('physicalSize remains unchanged when the viewport gets shorter', () async {
      final ui.Size fullSize = myWindow.physicalSize;

      // The keyboard comes up and covers half of the viewport.
      await resizeViewport(ui.Size(fullSize.width, fullSize.height / 2));

      expect(myWindow.physicalSize, fullSize);
    });

    test('physicalSize is updated when the viewport gets taller than the preserved size', () async {
      final ui.Size fullSize = myWindow.physicalSize;

      // The keyboard was already up when the text editing started, e.g. for an
      // input inside an iframe, so the view only has the size of what the
      // keyboard left visible.
      final keyboardReducedSize = ui.Size(fullSize.width, fullSize.height / 2);
      myWindow.debugPhysicalSizeOverride = keyboardReducedSize;
      myWindow.debugForceResize();
      expect(myWindow.physicalSize, keyboardReducedSize);

      // The keyboard is dismissed, which gives the viewport its full size back.
      await resizeViewport(null);

      expect(myWindow.physicalSize, fullSize);
      expect(myWindow.viewInsets.bottom, 0);
    });

    test('physicalSize is updated when the device is rotated', () async {
      final double shortSide = myWindow.physicalSize.height;
      final portraitSize = ui.Size(shortSide, shortSide * 2);
      myWindow.debugPhysicalSizeOverride = portraitSize;
      myWindow.debugForceResize();
      expect(myWindow.physicalSize, portraitSize);

      // The rotation makes the viewport shorter, like the keyboard does, but it
      // changes its width too.
      final landscapeSize = ui.Size(shortSide * 2, shortSide);
      await resizeViewport(landscapeSize);

      expect(myWindow.physicalSize, landscapeSize);
    });
  });

  group('keyboard resize behavior on iOS', () {
    final fakes = <(JSObject, String)>[];

    final JSObject visualViewport = globalContext.getProperty<JSObject>('visualViewport'.toJS);
    final JSObject documentElement = globalContext
        .getProperty<JSObject>('document'.toJS)
        .getProperty<JSObject>('documentElement'.toJS);

    // Shadows a read-only browser property with a fixed value until tearDown.
    void fake(JSObject target, String name, double value) {
      objectConstructor.defineProperty(
        target,
        name,
        DomPropertyDataDescriptor(value: value, configurable: true),
      );
      fakes.add((target, name));
    }

    // Makes the browser report an iPhone document of the given size, with the
    // on-screen keyboard leaving `viewportHeight` visible, and tells the view
    // about the resize.
    Future<void> resizeIPhone({
      required double width,
      required double height,
      required double viewportHeight,
    }) async {
      fake(documentElement, 'clientWidth', width);
      fake(documentElement, 'clientHeight', height);
      fake(visualViewport, 'width', width);
      fake(visualViewport, 'height', viewportHeight);
      final Future<void> resized = myWindow.onResize.first;
      (domWindow.visualViewport ?? domWindow).dispatchEvent(createDomEvent('Event', 'resize'));
      await resized;
    }

    setUp(() async {
      ui_web.browser.debugOperatingSystemOverride = ui_web.OperatingSystem.iOs;
      EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(2);
      myWindow.debugPhysicalSizeOverride = null;

      // The page is laid out in portrait before the text field is focused.
      fake(documentElement, 'clientWidth', 430);
      fake(documentElement, 'clientHeight', 775);
      fake(visualViewport, 'width', 430);
      fake(visualViewport, 'height', 775);
      myWindow.debugForceResize();
      textEditing.isEditing = true;
    });

    tearDown(() {
      textEditing.isEditing = false;
      for (final (JSObject target, String name) in fakes) {
        target.delete(name.toJS);
      }
      fakes.clear();
      ui_web.browser.debugOperatingSystemOverride = null;
      EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(null);
      myWindow.debugForceResize();
    });

    test('keeps the keyboard inset when the device is rotated with the keyboard up', () async {
      // The keyboard comes up in portrait.
      await resizeIPhone(width: 430, height: 775, viewportHeight: 426);
      expect(myWindow.physicalSize, const ui.Size(430 * 2, 775 * 2));
      expect(myWindow.viewInsets.bottom, (775 - 426) * 2);

      // The device is rotated to landscape with the keyboard still up.
      await resizeIPhone(width: 932, height: 380, viewportHeight: 190);
      expect(myWindow.physicalSize, const ui.Size(932 * 2, 380 * 2));
      expect(myWindow.viewInsets.bottom, (380 - 190) * 2);

      // And back to portrait.
      await resizeIPhone(width: 430, height: 775, viewportHeight: 426);
      expect(myWindow.physicalSize, const ui.Size(430 * 2, 775 * 2));
      expect(myWindow.viewInsets.bottom, (775 - 426) * 2);
    });

    test('ignores a visual viewport left over from the other orientation', () async {
      await resizeIPhone(width: 430, height: 775, viewportHeight: 426);

      // Mid-rotation, the document is already in landscape, but the visual
      // viewport still reports the portrait size.
      fake(documentElement, 'clientWidth', 932);
      fake(documentElement, 'clientHeight', 380);
      fake(visualViewport, 'width', 430);
      fake(visualViewport, 'height', 426);
      final Future<void> resized = myWindow.onResize.first;
      (domWindow.visualViewport ?? domWindow).dispatchEvent(createDomEvent('Event', 'resize'));
      await resized;

      expect(myWindow.physicalSize, const ui.Size(932 * 2, 380 * 2));
      expect(myWindow.viewInsets.bottom, 0);
    });

    test('keeps the keyboard inset when rotated from landscape to portrait', () async {
      // The page is laid out in landscape before the text field is focused.
      textEditing.isEditing = false;
      await resizeIPhone(width: 932, height: 380, viewportHeight: 380);
      textEditing.isEditing = true;

      await resizeIPhone(width: 932, height: 380, viewportHeight: 190);
      expect(myWindow.physicalSize, const ui.Size(932 * 2, 380 * 2));
      expect(myWindow.viewInsets.bottom, (380 - 190) * 2);

      await resizeIPhone(width: 430, height: 775, viewportHeight: 426);
      expect(myWindow.physicalSize, const ui.Size(430 * 2, 775 * 2));
      expect(myWindow.viewInsets.bottom, (775 - 426) * 2);
    });

    test('reports no inset when the keyboard is dismissed after a rotation', () async {
      await resizeIPhone(width: 430, height: 775, viewportHeight: 426);
      await resizeIPhone(width: 932, height: 380, viewportHeight: 190);

      // The keyboard is dismissed in landscape.
      textEditing.isEditing = false;
      await resizeIPhone(width: 932, height: 380, viewportHeight: 380);
      expect(myWindow.physicalSize, const ui.Size(932 * 2, 380 * 2));
      expect(myWindow.viewInsets.bottom, 0);
    });

    test('reports no inset when rotated without the keyboard', () async {
      textEditing.isEditing = false;

      await resizeIPhone(width: 932, height: 380, viewportHeight: 380);
      expect(myWindow.physicalSize, const ui.Size(932 * 2, 380 * 2));
      expect(myWindow.viewInsets.bottom, 0);

      await resizeIPhone(width: 430, height: 775, viewportHeight: 775);
      expect(myWindow.physicalSize, const ui.Size(430 * 2, 775 * 2));
      expect(myWindow.viewInsets.bottom, 0);
    });
  });

  group('viewPadding', () {
    const dpr = 2.5;
    // The insets a notched phone reports in portrait.
    const double logicalTopInset = 44;
    const double logicalBottomInset = 34;
    late DomElement viewportMeta;
    late String originalViewportContent;

    setUp(() {
      EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(dpr);

      // Opt the page into a full-bleed layout, the way an app does by declaring
      // `viewport-fit=cover` in its `index.html`.
      viewportMeta = domDocument.querySelector('meta[name="viewport"][flt-viewport]')!;
      originalViewportContent = viewportMeta.getAttribute('content')!;
      viewportMeta.setAttribute('content', '$originalViewportContent, viewport-fit=cover');

      // A desktop test browser reports no safe area of its own, so put the
      // values of a notched phone in the probe that the engine measures.
      final provider = myWindow.dimensionsProvider as FullPageDimensionsProvider;
      provider.safeAreaProbe.style
        ..setProperty('padding-top', '${logicalTopInset}px', 'important')
        ..setProperty('padding-bottom', '${logicalBottomInset}px', 'important');
    });

    tearDown(() {
      viewportMeta.setAttribute('content', originalViewportContent);
      EngineFlutterDisplay.instance.debugOverrideDevicePixelRatio(null);
    });

    test('reports the safe area of the device in the full page mode', () {
      myWindow.debugForceResize();

      expect(myWindow.viewPadding.top, logicalTopInset * dpr);
      expect(myWindow.viewPadding.bottom, logicalBottomInset * dpr);
      // Nothing else is covering the safe area, so `padding` matches it.
      expect(myWindow.padding.top, logicalTopInset * dpr);
      expect(myWindow.padding.bottom, logicalBottomInset * dpr);
    });

    test('is refreshed by a real browser resize, not just `debugForceResize`', () async {
      // `_handleBrowserResize` is the only production path that refreshes the
      // cached padding, so it is exercised here through an actual resize event
      // rather than through the debug seam.
      myWindow.debugForceResize();
      expect(myWindow.viewPadding.bottom, logicalBottomInset * dpr);

      // Simulate a rotation that takes the home indicator out of play.
      final provider = myWindow.dimensionsProvider as FullPageDimensionsProvider;
      provider.safeAreaProbe.style.setProperty('padding-bottom', '0px', 'important');

      final Future<void> resized = myWindow.onResize.first;
      (domWindow.visualViewport ?? domWindow).dispatchEvent(createDomEvent('Event', 'resize'));
      await resized;

      expect(myWindow.viewPadding.bottom, 0);
    });

    test('is zero when the app did not opt into a full-bleed layout', () {
      viewportMeta.setAttribute('content', originalViewportContent);

      myWindow.debugForceResize();

      expect(myWindow.viewPadding.top, 0);
      expect(myWindow.viewPadding.bottom, 0);
      expect(myWindow.padding.bottom, 0);
    });

    test('is zero for a view embedded in a custom element', () {
      final DomHTMLDivElement host = createDomHTMLDivElement();
      domDocument.body!.append(host);
      final view = EngineFlutterView(EnginePlatformDispatcher.instance, host);
      addTearDown(() {
        view.dispose();
        host.remove();
      });

      expect(view.viewPadding.bottom, 0);
      expect(view.padding.bottom, 0);
    });
  });

  group('ViewPadding.minus', () {
    const padding = ViewPadding(left: 10, top: 20, right: 30, bottom: 40);

    test('leaves the padding alone when nothing is covering the view', () {
      final ViewPadding result = padding.minus(
        const ViewPadding(left: 0, top: 0, right: 0, bottom: 0),
      );

      expect(result.left, 10);
      expect(result.top, 20);
      expect(result.right, 30);
      expect(result.bottom, 40);
    });

    test('subtracts an inset that partially covers the safe area', () {
      // A keyboard that is shorter than the bottom safe area.
      final ViewPadding result = padding.minus(
        const ViewPadding(left: 0, top: 0, right: 0, bottom: 15),
      );

      expect(result.bottom, 25);
    });

    test('clamps to zero for an inset that fully covers the safe area', () {
      // A keyboard that is taller than the bottom safe area.
      final ViewPadding result = padding.minus(
        const ViewPadding(left: 0, top: 0, right: 0, bottom: 400),
      );

      expect(result.bottom, 0, reason: 'Padding should never go negative.');
      expect(result.top, 20, reason: 'The other sides should be untouched.');
    });
  });
}

/// Records the view lifecycle calls that [EngineFlutterView] makes, without
/// creating or placing any DOM.
class _RecordingSemanticsEnabler implements SemanticsEnabler {
  final List<DomElement> added = <DomElement>[];
  final List<DomElement> removed = <DomElement>[];

  @override
  void addPlaceholderForView(DomElement viewRoot) => added.add(viewRoot);

  @override
  void removePlaceholderForView(DomElement viewRoot) => removed.add(viewRoot);

  @override
  List<DomElement> get placeholders => <DomElement>[];

  @override
  DomElement? placeholderHostFor(DomElement viewRoot) => throw UnimplementedError();

  @override
  void removeAllPlaceholders() {}

  @override
  void retirePlaceholders() {}

  @override
  bool get isWaitingToEnableSemantics => false;

  @override
  bool shouldEnableSemantics(DomEvent event) => true;

  @override
  bool tryEnableSemantics(DomEvent event) => true;

  @override
  void updatePlaceholderLabel(String message) {}

  @override
  void dispose() {}
}
