// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/ui.dart' as ui;
import 'package:ui/ui_web/src/ui_web.dart' as ui_web;

import '../../common/test_initialization.dart';
import '../semantics/semantics_tester.dart';

EngineSemantics semantics() => EngineSemantics.instance;
EngineSemanticsOwner owner() => EnginePlatformDispatcher.instance.implicitView!.semantics;

/// Creates a DOM mouse event with fractional coordinates to avoid triggering
/// assistive technology detection logic.
///
/// The platform dispatcher's _isIntegerCoordinateNavigation() method detects
/// assistive technology clicks by checking for integer coordinates. Tests
/// should use fractional coordinates to simulate normal user clicks.
DomMouseEvent createTestClickEvent({
  double clientX = 1.5,
  double clientY = 1.5,
  bool bubbles = true,
}) {
  return createDomMouseEvent('click', <String, Object>{
    'clientX': clientX,
    'clientY': clientY,
    'bubbles': bubbles,
  });
}

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

void testMain() {
  group('PlatformDispatcher', () {
    late EnginePlatformDispatcher dispatcher;

    setUpAll(() async {
      await bootstrapAndRunApp(withImplicitView: true);
    });

    setUp(() {
      dispatcher = EnginePlatformDispatcher();
    });

    tearDown(() {
      dispatcher.dispose();
    });

    test('reports at least one display', () {
      expect(ui.PlatformDispatcher.instance.displays.length, greaterThan(0));
    });

    test('AppLifecycleState transitions through all states', () {
      final states = <ui.AppLifecycleState>[];
      void listener(ui.AppLifecycleState state) {
        states.add(state);
      }

      final mockAppLifecycleState = MockAppLifecycleState();

      expect(mockAppLifecycleState.appLifecycleState, ui.AppLifecycleState.resumed);

      mockAppLifecycleState.addListener(listener);
      expect(mockAppLifecycleState.activeCallCount, 1);

      expect(states, equals(<ui.AppLifecycleState>[ui.AppLifecycleState.resumed]));

      mockAppLifecycleState.inactive();
      expect(mockAppLifecycleState.appLifecycleState, ui.AppLifecycleState.inactive);
      expect(
        states,
        equals(<ui.AppLifecycleState>[ui.AppLifecycleState.resumed, ui.AppLifecycleState.inactive]),
      );

      // consecutive same states are skipped
      mockAppLifecycleState.inactive();
      expect(
        states,
        equals(<ui.AppLifecycleState>[ui.AppLifecycleState.resumed, ui.AppLifecycleState.inactive]),
      );

      mockAppLifecycleState.hidden();
      expect(mockAppLifecycleState.appLifecycleState, ui.AppLifecycleState.hidden);
      expect(
        states,
        equals(<ui.AppLifecycleState>[
          ui.AppLifecycleState.resumed,
          ui.AppLifecycleState.inactive,
          ui.AppLifecycleState.hidden,
        ]),
      );

      mockAppLifecycleState.resume();
      expect(mockAppLifecycleState.appLifecycleState, ui.AppLifecycleState.resumed);
      expect(
        states,
        equals(<ui.AppLifecycleState>[
          ui.AppLifecycleState.resumed,
          ui.AppLifecycleState.inactive,
          ui.AppLifecycleState.hidden,
          ui.AppLifecycleState.resumed,
        ]),
      );

      mockAppLifecycleState.detach();
      expect(mockAppLifecycleState.appLifecycleState, ui.AppLifecycleState.detached);
      expect(
        states,
        equals(<ui.AppLifecycleState>[
          ui.AppLifecycleState.resumed,
          ui.AppLifecycleState.inactive,
          ui.AppLifecycleState.hidden,
          ui.AppLifecycleState.resumed,
          ui.AppLifecycleState.detached,
        ]),
      );

      mockAppLifecycleState.removeListener(listener);
      expect(mockAppLifecycleState.deactivateCallCount, 1);

      // No more states should be recorded after the listener is removed.
      mockAppLifecycleState.resume();
      expect(
        states,
        equals(<ui.AppLifecycleState>[
          ui.AppLifecycleState.resumed,
          ui.AppLifecycleState.inactive,
          ui.AppLifecycleState.hidden,
          ui.AppLifecycleState.resumed,
          ui.AppLifecycleState.detached,
        ]),
      );
    });

    test('responds to flutter/skia Skia.setResourceCacheMaxBytes', () async {
      const MethodCodec codec = JSONMethodCodec();
      final completer = Completer<ByteData?>();
      ui.PlatformDispatcher.instance.sendPlatformMessage(
        'flutter/skia',
        codec.encodeMethodCall(
          const MethodCall('Skia.setResourceCacheMaxBytes', 512 * 1000 * 1000),
        ),
        completer.complete,
      );

      final ByteData? response = await completer.future;
      expect(response, isNotNull);
      expect(codec.decodeEnvelope(response!), <bool>[true]);
    });

    test('responds to flutter/platform HapticFeedback.vibrate', () async {
      const MethodCodec codec = JSONMethodCodec();
      final completer = Completer<ByteData?>();
      ui.PlatformDispatcher.instance.sendPlatformMessage(
        'flutter/platform',
        codec.encodeMethodCall(const MethodCall('HapticFeedback.vibrate')),
        completer.complete,
      );

      final ByteData? response = await completer.future;
      expect(response, isNotNull);
      expect(codec.decodeEnvelope(response!), true);
    });

    test('responds to flutter/platform SystemChrome.setSystemUIOverlayStyle', () async {
      const MethodCodec codec = JSONMethodCodec();
      final completer = Completer<ByteData?>();
      ui.PlatformDispatcher.instance.sendPlatformMessage(
        'flutter/platform',
        codec.encodeMethodCall(
          const MethodCall('SystemChrome.setSystemUIOverlayStyle', <String, dynamic>{}),
        ),
        completer.complete,
      );

      final ByteData? response = await completer.future;
      expect(response, isNotNull);
      expect(codec.decodeEnvelope(response!), true);
    });

    test('responds to flutter/contextmenu enable', () async {
      const MethodCodec codec = JSONMethodCodec();
      final completer = Completer<ByteData?>();
      ui.PlatformDispatcher.instance.sendPlatformMessage(
        'flutter/contextmenu',
        codec.encodeMethodCall(const MethodCall('enableContextMenu')),
        completer.complete,
      );

      final ByteData? response = await completer.future;
      expect(response, isNotNull);
      expect(codec.decodeEnvelope(response!), true);
    });

    test('responds to flutter/contextmenu disable', () async {
      const MethodCodec codec = JSONMethodCodec();
      final completer = Completer<ByteData?>();
      ui.PlatformDispatcher.instance.sendPlatformMessage(
        'flutter/contextmenu',
        codec.encodeMethodCall(const MethodCall('disableContextMenu')),
        completer.complete,
      );

      final ByteData? response = await completer.future;
      expect(response, isNotNull);
      expect(codec.decodeEnvelope(response!), true);
    });

    test('can set application locale', () async {
      final DomElement host1 = createDomHTMLDivElement();
      final view1 = EngineFlutterView(dispatcher, host1);
      final EngineFlutterView view2 = EngineFlutterView.implicit(dispatcher, null);
      dispatcher.viewManager
        ..registerView(view1)
        ..registerView(view2);

      dispatcher.setApplicationLocale(const ui.Locale('es', 'MX'));
      expect(host1.getAttribute('lang'), 'es-MX');
      expect(domDocument.querySelector('html')!.getAttribute('lang'), 'es-MX');
    });

    test('can find text scale factor', () async {
      const deltaTolerance = 1e-5;

      final DomElement root = domDocument.documentElement!;
      final String oldFontSize = root.style.fontSize;

      addTearDown(() {
        root.style.fontSize = oldFontSize;
      });

      root.style.fontSize = '16px';
      expect(findBrowserTextScaleFactor(), 1.0);

      root.style.fontSize = '20px';
      expect(findBrowserTextScaleFactor(), 1.25);

      root.style.fontSize = '24px';
      expect(findBrowserTextScaleFactor(), 1.5);

      root.style.fontSize = '14.4px';
      expect(findBrowserTextScaleFactor(), closeTo(0.9, deltaTolerance));

      root.style.fontSize = '12.8px';
      expect(findBrowserTextScaleFactor(), closeTo(0.8, deltaTolerance));

      root.style.fontSize = '';
      expect(findBrowserTextScaleFactor(), 1.0);
    });

    // Regression test for https://github.com/flutter/flutter/issues/178271.
    test("calls onTextScaleFactorChanged when the <html> element's font-size changes", () async {
      final DomElement root = domDocument.documentElement!;
      final String oldFontSize = root.style.fontSize;
      final ui.VoidCallback? oldCallback = ui.PlatformDispatcher.instance.onTextScaleFactorChanged;

      addTearDown(() {
        root.style.fontSize = oldFontSize;
        ui.PlatformDispatcher.instance.onTextScaleFactorChanged = oldCallback;
      });

      // Wait for next frame.
      Future<void> waitForResizeObserver() {
        final completer = Completer<void>();
        domWindow.requestAnimationFrame((_) {
          Timer.run(completer.complete);
        });
        return completer.future;
      }

      root.style.fontSize = '16px';

      var isCalled = false;
      ui.PlatformDispatcher.instance.onTextScaleFactorChanged = () {
        isCalled = true;
      };

      root.style.fontSize = '20px';
      await waitForResizeObserver();
      expect(root.style.fontSize, '20px');
      expect(isCalled, isTrue);
      expect(ui.PlatformDispatcher.instance.textScaleFactor, 1.25); // = 20px / 16px

      isCalled = false;

      root.style.fontSize = '16px';
      await waitForResizeObserver();
      expect(root.style.fontSize, '16px');
      expect(isCalled, isTrue);
      expect(ui.PlatformDispatcher.instance.textScaleFactor, 1.0); // = 16px / 16px
    });

    test('calls onMetricsChanged when the typography measurement element size changes', () async {
      final DomElement root = domDocument.documentElement!;
      final DomElement style = createDomHTMLStyleElement(null);
      final ui.VoidCallback? oldCallback = ui.PlatformDispatcher.instance.onMetricsChanged;

      // Wait for next frame.
      Future<void> waitForResizeObserver() {
        final completer = Completer<void>();
        domWindow.requestAnimationFrame((_) {
          Timer.run(completer.complete);
        });
        return completer.future;
      }

      addTearDown(() {
        style.text = null;
        style.remove();
        ui.PlatformDispatcher.instance.onMetricsChanged = oldCallback;
      });

      var isCalled = false;
      ui.PlatformDispatcher.instance.onMetricsChanged = () {
        isCalled = true;
      };

      const expectedLineHeightScaleFactor = 2.0;
      const expectedLetterSpacing = 1.0;
      const expectedWordSpacing = 4.0;
      const expectedParagraphSpacing = 10.0;

      style.text = 'html *{ line-height: 2 !important; word-spacing: 4px !important; letter-spacing: 1px !important; margin-bottom: 10px !important; }';
      root.append(style);
      await waitForResizeObserver();
      expect(root.contains(style), isTrue);
      expect(isCalled, isTrue);
      expect(
        ui.PlatformDispatcher.instance.lineHeightScaleFactorOverride,
        expectedLineHeightScaleFactor,
      );
      expect(ui.PlatformDispatcher.instance.letterSpacingOverride, expectedLetterSpacing);
      expect(ui.PlatformDispatcher.instance.wordSpacingOverride, expectedWordSpacing);
      expect(ui.PlatformDispatcher.instance.paragraphSpacingOverride, expectedParagraphSpacing);

      isCalled = false;

      style.remove();
      await waitForResizeObserver();
      expect(root.contains(style), isFalse);
      expect(isCalled, isTrue);
      expect(ui.PlatformDispatcher.instance.lineHeightScaleFactorOverride, null);
      expect(ui.PlatformDispatcher.instance.letterSpacingOverride, null);
      expect(ui.PlatformDispatcher.instance.wordSpacingOverride, null);
      expect(ui.PlatformDispatcher.instance.paragraphSpacingOverride, null);

      isCalled = false;

      root.append(style);
      await waitForResizeObserver();
      expect(root.contains(style), isTrue);
      expect(isCalled, isTrue);
      expect(
        ui.PlatformDispatcher.instance.lineHeightScaleFactorOverride,
        expectedLineHeightScaleFactor,
      );
      expect(ui.PlatformDispatcher.instance.letterSpacingOverride, expectedLetterSpacing);
      expect(ui.PlatformDispatcher.instance.wordSpacingOverride, expectedWordSpacing);
      expect(ui.PlatformDispatcher.instance.paragraphSpacingOverride, expectedParagraphSpacing);
    });

    // Regression test for https://github.com/flutter/flutter/issues/178856.
    test('updates lineHeightScaleFactorOverride only when line-height is explicitly set', () async {
      final DomElement root = domDocument.documentElement!;
      final DomElement style = createDomHTMLStyleElement(null);

      // Wait for next frame.
      Future<void> waitForResizeObserver() {
        final completer = Completer<void>();
        domWindow.requestAnimationFrame((_) {
          Timer.run(completer.complete);
        });
        return completer.future;
      }

      addTearDown(() {
        style.text = null;
        style.remove();
      });

      style.text = '*{ font-size: 20px !important; }';
      root.append(style);
      await waitForResizeObserver();
      expect(root.contains(style), isTrue);
      expect(ui.PlatformDispatcher.instance.textScaleFactor, 1.25); // = 20px / 16px
      expect(ui.PlatformDispatcher.instance.lineHeightScaleFactorOverride, null);

      style.remove();
      await waitForResizeObserver();
      expect(root.contains(style), isFalse);
      expect(ui.PlatformDispatcher.instance.textScaleFactor, 1.0); // = 16px / 16px
      expect(ui.PlatformDispatcher.instance.lineHeightScaleFactorOverride, null);

      style.text = '*{ font-size: 20px !important; line-height: 2 !important; }';
      root.append(style);
      await waitForResizeObserver();
      expect(root.contains(style), isTrue);
      expect(ui.PlatformDispatcher.instance.textScaleFactor, 1.25); // = 20px / 16px
      expect(ui.PlatformDispatcher.instance.lineHeightScaleFactorOverride, 2.0);

      style.remove();
      await waitForResizeObserver();
      expect(root.contains(style), isFalse);
      expect(ui.PlatformDispatcher.instance.textScaleFactor, 1.0); // = 16px / 16px
      expect(ui.PlatformDispatcher.instance.lineHeightScaleFactorOverride, null);

      style.text = '*{ font-size: 32px !important; line-height: 3 !important; }';
      root.append(style);
      await waitForResizeObserver();
      expect(root.contains(style), isTrue);
      expect(ui.PlatformDispatcher.instance.textScaleFactor, 2.0); // = 32px / 16px
      expect(ui.PlatformDispatcher.instance.lineHeightScaleFactorOverride, 3.0);

      style.remove();
      await waitForResizeObserver();
      expect(root.contains(style), isFalse);
      expect(ui.PlatformDispatcher.instance.textScaleFactor, 1.0); // = 16px / 16px
      expect(ui.PlatformDispatcher.instance.lineHeightScaleFactorOverride, null);
    });

    test('does not detect override when initialized with browser zoom', () {
      final DomElement root = domDocument.documentElement!;
      final DomElement style = createDomHTMLStyleElement(null);

      // Simulate a browser zoom of 1.25x (20px / 16px) by forcing a global font-size.
      style.text = '*{ font-size: 20px !important; }';
      root.append(style);

      try {
        // Create a new dispatcher while the zoom is active.
        final testDispatcher = EnginePlatformDispatcher();

        // It should have textScaleFactor of 1.25.
        expect(testDispatcher.textScaleFactor, 1.25);

        // It should NOT have a line-height override because we measured the
        // baseline while the zoom was already active.
        expect(testDispatcher.lineHeightScaleFactorOverride, null);

        // Clean up the test dispatcher to stop its observer and remove its element.
        testDispatcher.dispose();
      } finally {
        style.remove();
      }
    });

    test('disposes all its views', () {
      final view1 = EngineFlutterView(dispatcher, createDomHTMLDivElement());
      final view2 = EngineFlutterView(dispatcher, createDomHTMLDivElement());
      final view3 = EngineFlutterView(dispatcher, createDomHTMLDivElement());

      dispatcher.viewManager
        ..registerView(view1)
        ..registerView(view2)
        ..registerView(view3);

      expect(view1.isDisposed, isFalse);
      expect(view2.isDisposed, isFalse);
      expect(view3.isDisposed, isFalse);

      dispatcher.dispose();
      expect(view1.isDisposed, isTrue);
      expect(view2.isDisposed, isTrue);
      expect(view3.isDisposed, isTrue);
    });

    test('connects view disposal to metrics changed event', () {
      final view1 = EngineFlutterView(dispatcher, createDomHTMLDivElement());
      final view2 = EngineFlutterView(dispatcher, createDomHTMLDivElement());

      dispatcher.viewManager
        ..registerView(view1)
        ..registerView(view2);

      expect(view1.isDisposed, isFalse);
      expect(view2.isDisposed, isFalse);

      var onMetricsChangedCalled = false;
      dispatcher.onMetricsChanged = () {
        onMetricsChangedCalled = true;
      };

      expect(onMetricsChangedCalled, isFalse);

      dispatcher.viewManager.disposeAndUnregisterView(view2.viewId);

      expect(onMetricsChangedCalled, isTrue, reason: 'onMetricsChanged should have been called.');

      dispatcher.dispose();
    });

    test('disconnects view disposal event on dispose', () {
      final view1 = EngineFlutterView(dispatcher, createDomHTMLDivElement());

      dispatcher.viewManager.registerView(view1);

      expect(view1.isDisposed, isFalse);

      var onMetricsChangedCalled = false;
      dispatcher.onMetricsChanged = () {
        onMetricsChangedCalled = true;
      };

      dispatcher.dispose();

      expect(onMetricsChangedCalled, isFalse);
      expect(view1.isDisposed, isTrue);
    });

    test('invokeOnViewFocusChange calls onViewFocusChange', () {
      final dispatchedViewFocusEvents = <ui.ViewFocusEvent>[];
      const viewFocusEvent = ui.ViewFocusEvent(
        viewId: 0,
        state: ui.ViewFocusState.focused,
        direction: ui.ViewFocusDirection.undefined,
      );

      dispatcher.onViewFocusChange = dispatchedViewFocusEvents.add;
      dispatcher.invokeOnViewFocusChange(viewFocusEvent);

      expect(dispatchedViewFocusEvents, hasLength(1));
      expect(dispatchedViewFocusEvents.single, viewFocusEvent);
    });

    test('invokeOnViewFocusChange preserves the zone', () {
      final Zone zone1 = Zone.current.fork();
      final Zone zone2 = Zone.current.fork();
      const viewFocusEvent = ui.ViewFocusEvent(
        viewId: 0,
        state: ui.ViewFocusState.focused,
        direction: ui.ViewFocusDirection.undefined,
      );

      zone1.runGuarded(() {
        dispatcher.onViewFocusChange = (_) {
          expect(Zone.current, zone1);
        };
      });

      zone2.runGuarded(() {
        dispatcher.invokeOnViewFocusChange(viewFocusEvent);
      });
    });

    test('invokeOnAlwaysUse24HourFormatChanged calls onAlwaysUse24HourFormatChanged', () {
      var called = false;
      void callback() {
        called = true;
      }

      dispatcher.onAlwaysUse24HourFormatChanged = callback;
      expect(dispatcher.onAlwaysUse24HourFormatChanged, same(callback));

      dispatcher.invokeOnAlwaysUse24HourFormatChanged();
      expect(called, isTrue);
    });

    test('invokeOnAlwaysUse24HourFormatChanged preserves the zone', () {
      final Zone zone1 = Zone.current.fork();
      final Zone zone2 = Zone.current.fork();
      Zone? invokedZone;

      zone1.runGuarded(() {
        dispatcher.onAlwaysUse24HourFormatChanged = () {
          invokedZone = Zone.current;
        };
      });

      zone2.runGuarded(() {
        dispatcher.invokeOnAlwaysUse24HourFormatChanged();
      });

      expect(invokedZone, same(zone1));
    });

    test('adds the accessibility placeholder', () {
      final DomElement placeholder = domDocument.querySelector('flt-semantics-placeholder')!;
      expect(placeholder.isConnected, isTrue);

      // Where it goes depends on the form factor. The mobile placeholder fills
      // its view, so it has to live inside that view or it would swallow taps
      // meant for the HTML around an embedded app. The desktop one is 1x1 and
      // parked offscreen, and has to stay in the page so it remains the first
      // tab stop. See https://github.com/flutter/flutter/issues/152838
      if (isMobile) {
        final DomElement rootElement =
            EnginePlatformDispatcher.instance.implicitView!.dom.rootElement;
        expect(placeholder.parent, rootElement);
        expect(rootElement.children.first, placeholder);
      } else {
        expect(placeholder.parent, domDocument.body);
        expect(domDocument.body!.children.first, placeholder);
      }
    });

    test('accessibility placeholder label can be updated', () {
      final DomElement placeholder = domDocument.querySelector('flt-semantics-placeholder')!;

      const testLabel = 'Test accessibility label';
      ui_web.accessibilityPlaceholderMessage = testLabel;
      expect(placeholder.getAttribute('aria-label'), testLabel);

      ui_web.accessibilityPlaceholderMessage = 'Enable accessibility';
      expect(placeholder.getAttribute('aria-label'), 'Enable accessibility');
    });

    test('scheduleWarmupFrame should call both callbacks', () async {
      var beginFrameCalled = false;
      final drawFrameCalled = Completer<void>();
      dispatcher.scheduleWarmUpFrame(
        beginFrame: () {
          expect(drawFrameCalled.isCompleted, false);
          expect(beginFrameCalled, false);
          beginFrameCalled = true;
        },
        drawFrame: () {
          expect(beginFrameCalled, true);
          expect(drawFrameCalled.isCompleted, false);
          drawFrameCalled.complete();
        },
      );
      await drawFrameCalled.future;
      expect(beginFrameCalled, true);
      expect(drawFrameCalled.isCompleted, true);
    });

    group('Media query values', () {
      late EnginePlatformDispatcher dispatcher;

      setUp(() {
        dispatcher = EnginePlatformDispatcher();
      });

      tearDown(() {
        dispatcher.dispose();
      });

      test('high contrast in accessibilityFeatures has the correct value', () {
        const String mediaQuery = MediaQueryManager.FORCED_COLORS;

        mediaQueries.debugTriggerListener(
          mediaQuery,
          event: createDomMediaQueryListEvent('change', {'media': mediaQuery, 'matches': false}),
        );

        expect(dispatcher.accessibilityFeatures.highContrast, isFalse);

        mediaQueries.debugTriggerListener(
          mediaQuery,
          event: createDomMediaQueryListEvent('change', {'media': mediaQuery, 'matches': true}),
        );

        expect(dispatcher.accessibilityFeatures.highContrast, isTrue);
      });

      test('configuration.platformBrightness (dark mode) has the correct value', () {
        const String mediaQuery = MediaQueryManager.DARK_MODE;

        mediaQueries.debugTriggerListener(
          mediaQuery,
          event: createDomMediaQueryListEvent('change', {'media': mediaQuery, 'matches': false}),
        );

        expect(dispatcher.configuration.platformBrightness, ui.Brightness.light);

        mediaQueries.debugTriggerListener(
          mediaQuery,
          event: createDomMediaQueryListEvent('change', {'media': mediaQuery, 'matches': true}),
        );

        expect(dispatcher.configuration.platformBrightness, ui.Brightness.dark);
      });

      test('reduced motion (disable animations) has the correct value', () {
        const String mediaQuery = MediaQueryManager.REDUCED_MOTION;

        mediaQueries.debugTriggerListener(
          mediaQuery,
          event: createDomMediaQueryListEvent('change', {'media': mediaQuery, 'matches': false}),
        );

        expect(
          dispatcher.accessibilityFeatures.reduceMotion,
          isFalse,
          reason: 'reduceMotion is wrong',
        );
        expect(
          dispatcher.accessibilityFeatures.disableAnimations,
          isFalse,
          reason: 'disableAnimations is wrong',
        );

        mediaQueries.debugTriggerListener(
          mediaQuery,
          event: createDomMediaQueryListEvent('change', {'media': mediaQuery, 'matches': true}),
        );

        expect(
          dispatcher.accessibilityFeatures.reduceMotion,
          isTrue,
          reason: 'reduceMotion is wrong',
        );
        expect(
          dispatcher.accessibilityFeatures.disableAnimations,
          isTrue,
          reason: 'disableAnimations is wrong',
        );
      });
    });

    group('NavigationTarget', () {
      test('creates with element and nodeId', () {
        final DomElement element = createDomHTMLDivElement();
        const nodeId = 123;

        final target = NavigationTarget(element, nodeId);

        expect(target.element, equals(element));
        expect(target.nodeId, equals(nodeId));
      });
    });

    group('parseBrowserLanguages', () {
      test('returns the default locale when no browser languages are present', () {
        EnginePlatformDispatcher.debugOverrideBrowserLanguages([]);
        addTearDown(() => EnginePlatformDispatcher.debugOverrideBrowserLanguages(null));

        expect(EnginePlatformDispatcher.parseBrowserLanguages(), const [ui.Locale('en', 'US')]);
      });

      test('returns locales list parsed from browser languages', () {
        EnginePlatformDispatcher.debugOverrideBrowserLanguages([
          'uk-UA',
          'en',
          'ar-Arab-SA',
          'zh-Hant-HK',
          'de-DE',
        ]);
        addTearDown(() => EnginePlatformDispatcher.debugOverrideBrowserLanguages(null));

        expect(EnginePlatformDispatcher.parseBrowserLanguages(), const [
          ui.Locale('uk', 'UA'),
          ui.Locale('en'),
          ui.Locale.fromSubtags(languageCode: 'ar', scriptCode: 'Arab', countryCode: 'SA'),
          ui.Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant', countryCode: 'HK'),
          ui.Locale('de', 'DE'),
        ]);
      });

      test('skips invalid tags such as en-US@posix and falls back to default locale', () {
        // Chromium on Linux with LANG unset can report en-US@posix, which
        // Intl.Locale rejects. The parse path must not throw during bootstrap.
        EnginePlatformDispatcher.debugOverrideBrowserLanguages(['en-US@posix']);
        addTearDown(() => EnginePlatformDispatcher.debugOverrideBrowserLanguages(null));

        expect(EnginePlatformDispatcher.parseBrowserLanguages(), const [ui.Locale('en', 'US')]);
      });

      test('keeps valid locales when some browser language tags are invalid', () {
        EnginePlatformDispatcher.debugOverrideBrowserLanguages(['en-US@posix', 'fr-FR', 'de-DE']);
        addTearDown(() => EnginePlatformDispatcher.debugOverrideBrowserLanguages(null));

        expect(EnginePlatformDispatcher.parseBrowserLanguages(), const [
          ui.Locale('fr', 'FR'),
          ui.Locale('de', 'DE'),
        ]);
      });
    });

    group('findBrowserAlwaysUse24HourFormat', () {
      test('defaults to false for 12-hour locale without hour cycle extension', () {
        EnginePlatformDispatcher.debugOverrideBrowserLanguages(['en-US']);
        addTearDown(() => EnginePlatformDispatcher.debugOverrideBrowserLanguages(null));

        expect(EnginePlatformDispatcher.findBrowserAlwaysUse24HourFormat(), isFalse);
      });

      test('detects 24-hour format for 24-hour locale without hour cycle extension', () {
        EnginePlatformDispatcher.debugOverrideBrowserLanguages(['fr-FR']);
        addTearDown(() => EnginePlatformDispatcher.debugOverrideBrowserLanguages(null));

        expect(EnginePlatformDispatcher.findBrowserAlwaysUse24HourFormat(), isTrue);
      });

      test('skips invalid language tags and resolves valid subsequent locale', () {
        EnginePlatformDispatcher.debugOverrideBrowserLanguages(['en-US@posix', 'fr-FR']);
        addTearDown(() => EnginePlatformDispatcher.debugOverrideBrowserLanguages(null));

        expect(EnginePlatformDispatcher.findBrowserAlwaysUse24HourFormat(), isTrue);
      });

      test('detects 24-hour format from language tag with hour cycle extension', () {
        EnginePlatformDispatcher.debugOverrideBrowserLanguages(['en-US-u-hc-h23']);
        addTearDown(() => EnginePlatformDispatcher.debugOverrideBrowserLanguages(null));

        expect(EnginePlatformDispatcher.findBrowserAlwaysUse24HourFormat(), isTrue);
      });

      test('detects 12-hour format from language tag with hour cycle extension', () {
        EnginePlatformDispatcher.debugOverrideBrowserLanguages(['en-US-u-hc-h12']);
        addTearDown(() => EnginePlatformDispatcher.debugOverrideBrowserLanguages(null));

        expect(EnginePlatformDispatcher.findBrowserAlwaysUse24HourFormat(), isFalse);
      });

      test('debugOverrideBrowserAlwaysUse24HourFormat overrides value', () {
        EnginePlatformDispatcher.debugOverrideBrowserAlwaysUse24HourFormat(true);
        addTearDown(() => EnginePlatformDispatcher.debugOverrideBrowserAlwaysUse24HourFormat(null));

        expect(EnginePlatformDispatcher.findBrowserAlwaysUse24HourFormat(), isTrue);
      });

      test('updateAlwaysUse24HourFormat notifies onAlwaysUse24HourFormatChanged', () {
        var callbackCalled = false;
        dispatcher.onAlwaysUse24HourFormatChanged = () {
          callbackCalled = true;
        };
        EnginePlatformDispatcher.debugOverrideBrowserAlwaysUse24HourFormat(true);
        addTearDown(() => EnginePlatformDispatcher.debugOverrideBrowserAlwaysUse24HourFormat(null));

        dispatcher.updateAlwaysUse24HourFormat();
        expect(dispatcher.alwaysUse24HourFormat, isTrue);
        expect(callbackCalled, isTrue);
      });
    });

    group('AT Focus Handler Integration', () {
      test('navigation focus handler is registered during initialization', () {
        final DomElement navButton = createDomHTMLButtonElement();
        navButton.setAttribute('id', '${kFlutterSemanticNodePrefix}123');
        navButton.setAttribute('role', 'button');
        navButton.tabIndex = 0;
        domDocument.body!.append(navButton);

        addTearDown(() {
          navButton.remove();
        });

        final DomMouseEvent atClickEvent = createDomMouseEvent('click', <String, Object>{
          'clientX': 0,
          'clientY': 0,
          'bubbles': true,
        });

        navButton.dispatchEvent(atClickEvent);

        expect(navButton.isConnected, isTrue);
      });

      test('does not interfere with normal click events', () {
        final DomElement navButton = createDomHTMLButtonElement();
        navButton.setAttribute('id', '${kFlutterSemanticNodePrefix}456');
        navButton.setAttribute('role', 'button');
        navButton.tabIndex = 0;
        domDocument.body!.append(navButton);

        addTearDown(() {
          navButton.remove();
        });

        final DomMouseEvent normalClickEvent = createDomMouseEvent('click', <String, Object>{
          'clientX': 150.5,
          'clientY': 200.7,
          'bubbles': true,
        });

        navButton.dispatchEvent(normalClickEvent);

        expect(navButton.isConnected, isTrue);
      });

      test('handles events from multiple navigation element types', () {
        final navElements = <DomElement>[
          createDomHTMLButtonElement()..setAttribute('role', 'button'),
          createDomElement('a')..setAttribute('role', 'link'),
          createDomHTMLDivElement()..setAttribute('role', 'tab'),
        ];

        for (var i = 0; i < navElements.length; i++) {
          final DomElement element = navElements[i];
          element.setAttribute('id', '$kFlutterSemanticNodePrefix${100 + i}');
          element.tabIndex = 0;
          domDocument.body!.append(element);
        }

        addTearDown(() {
          for (final element in navElements) {
            element.remove();
          }
        });

        for (final element in navElements) {
          final DomMouseEvent atEvent = createTestClickEvent();

          expect(() => element.dispatchEvent(atEvent), returnsNormally);
        }
      });

      test('properly manages focus state detection', () {
        final DomElement navButton = createDomHTMLButtonElement();
        navButton.setAttribute('id', '${kFlutterSemanticNodePrefix}999');
        navButton.setAttribute('role', 'button');
        navButton.tabIndex = 0;
        domDocument.body!.append(navButton);

        addTearDown(() {
          navButton.remove();
        });

        final DomMouseEvent atEvent = createTestClickEvent(clientX: 0.5, clientY: 0.5);

        expect(() => navButton.dispatchEvent(atEvent), returnsNormally);
        expect(navButton.isConnected, isTrue);
      });

      test('handles elements with semantics focus action but no tabindex', () {
        semantics().semanticsEnabled = true;

        final tester = SemanticsTester(owner());
        tester.updateNode(
          id: 0,
          children: <SemanticsNodeUpdate>[
            tester.updateNode(id: 500, rect: const ui.Rect.fromLTRB(0, 0, 100, 50), hasFocus: true),
          ],
        );
        final Map<int, SemanticsObject> tree = tester.apply();

        final SemanticsObject semanticsObject = tree[500]!;
        final DomElement focusableElement = semanticsObject.element;

        focusableElement.removeAttribute('tabindex');

        domDocument.body!.append(focusableElement);

        addTearDown(() {
          focusableElement.remove();
          semantics().semanticsEnabled = false;
        });

        final DomMouseEvent atEvent = createTestClickEvent();

        expect(() => focusableElement.dispatchEvent(atEvent), returnsNormally);
        expect(focusableElement.isConnected, isTrue);
      });

      test('prioritizes tabindex over semantics focus action for focus finding', () {
        semantics().semanticsEnabled = true;

        final tester = SemanticsTester(owner());
        tester.updateNode(
          id: 0,
          children: <SemanticsNodeUpdate>[
            tester.updateNode(id: 600, rect: const ui.Rect.fromLTRB(0, 0, 100, 50), hasFocus: true),
          ],
        );
        final Map<int, SemanticsObject> tree = tester.apply();

        final SemanticsObject semanticsObject = tree[600]!;
        final DomElement elementWithBoth = semanticsObject.element;
        elementWithBoth.tabIndex = 0;
        domDocument.body!.append(elementWithBoth);

        addTearDown(() {
          elementWithBoth.remove();
          semantics().semanticsEnabled = false;
        });

        final DomMouseEvent atEvent = createTestClickEvent(clientX: 0.5, clientY: 0.5);

        expect(() => elementWithBoth.dispatchEvent(atEvent), returnsNormally);
        expect(elementWithBoth.isConnected, isTrue);
        expect(elementWithBoth.tabIndex, equals(0));
      });

      test('finds child elements with semantics focus action', () {
        semantics().semanticsEnabled = true;

        final tester = SemanticsTester(owner());
        tester.updateNode(
          id: 0,
          children: <SemanticsNodeUpdate>[
            tester.updateNode(id: 700, rect: const ui.Rect.fromLTRB(0, 0, 100, 50), hasFocus: true),
          ],
        );
        final Map<int, SemanticsObject> tree = tester.apply();

        final SemanticsObject semanticsObject = tree[700]!;
        final DomElement childElement = semanticsObject.element;

        childElement.removeAttribute('tabindex');

        final DomElement parentElement = createDomHTMLDivElement();
        parentElement.append(childElement);
        domDocument.body!.append(parentElement);

        addTearDown(() {
          parentElement.remove();
          semantics().semanticsEnabled = false;
        });

        final DomMouseEvent atEvent = createTestClickEvent();

        expect(() => parentElement.dispatchEvent(atEvent), returnsNormally);
        expect(parentElement.isConnected, isTrue);
        expect(childElement.isConnected, isTrue);
      });
    });

    group('flutter-tester emulation (ignorePlatformMessages)', () {
      setUp(() {
        ui_web.TestEnvironment.setUp(const ui_web.TestEnvironment(ignorePlatformMessages: true));
      });

      tearDown(() {
        ui_web.TestEnvironment.tearDown();
      });

      test('replies null asynchronously to an unhandled channel', () async {
        var called = false;
        final completer = Completer<ByteData?>();
        ui.PlatformDispatcher.instance.sendPlatformMessage('flutter/test-unhandled', null, (
          ByteData? reply,
        ) {
          called = true;
          completer.complete(reply);
        });
        expect(called, isFalse);

        final ByteData? reply = await completer.future.timeout(const Duration(seconds: 2));
        expect(called, isTrue);
        expect(reply, isNull);
      });

      test('replies null to flutter/assets without fetching', () async {
        final warnings = <String>[];
        final void Function(String) oldPrintWarning = printWarning;
        printWarning = warnings.add;
        addTearDown(() {
          printWarning = oldPrintWarning;
        });

        final completer = Completer<ByteData?>();
        ui.PlatformDispatcher.instance.sendPlatformMessage(
          'flutter/assets',
          ByteData.sublistView(utf8.encode('does-not-exist')),
          completer.complete,
        );

        final ByteData? reply = await completer.future.timeout(const Duration(seconds: 2));
        expect(reply, isNull);
        expect(warnings, isEmpty);
      });

      test('invokes the callback in the registration zone', () async {
        Object? callbackMarker;
        final completer = Completer<ByteData?>();
        runZoned(() {
          ui.PlatformDispatcher.instance.sendPlatformMessage('flutter/test-unhandled', null, (
            ByteData? reply,
          ) {
            callbackMarker = Zone.current[#marker];
            completer.complete(reply);
          });
        }, zoneValues: <Object?, Object?>{#marker: 'x'});

        final ByteData? reply = await completer.future.timeout(const Duration(seconds: 2));
        expect(callbackMarker, 'x');
        expect(reply, isNull);
      });

      test('does not create FakeAsync timers', () async {
        var called = false;
        final completer = Completer<ByteData?>();
        FakeAsync().run((FakeAsync async) {
          ui.PlatformDispatcher.instance.sendPlatformMessage('flutter/test-unhandled', null, (
            ByteData? reply,
          ) {
            called = true;
            completer.complete(reply);
          });
          expect(async.nonPeriodicTimerCount, 0);
          expect(async.microtaskCount, 0);
          async.elapse(const Duration(seconds: 1));
          expect(called, isFalse);
        });

        final ByteData? reply = await completer.future.timeout(const Duration(seconds: 2));
        expect(called, isTrue);
        expect(reply, isNull);
      });

      test(
        'handles null callbacks, null data, and flutter/debug-echo without side effects',
        () async {
          ui.PlatformDispatcher.instance.sendPlatformMessage('flutter/assets', null, null);
          ui.PlatformDispatcher.instance.sendPlatformMessage('', ByteData(0), null);

          final payload = ByteData(4)..setUint32(0, 0xdeadbeef);
          final completer = Completer<ByteData?>();
          ui.PlatformDispatcher.instance.sendPlatformMessage(
            'flutter/debug-echo',
            payload,
            completer.complete,
          );

          final ByteData? reply = await completer.future.timeout(const Duration(seconds: 2));
          expect(reply, isNull);
        },
      );

      test(
        'delivers in-flight null reply across tearDown and resumes normal dispatch afterward',
        () async {
          ui_web.TestEnvironment.setUp(const ui_web.TestEnvironment.flutterTester());
          final payload = ByteData(4)..setUint32(0, 42);
          final inFlight = Completer<ByteData?>();
          ui.PlatformDispatcher.instance.sendPlatformMessage(
            'flutter/debug-echo',
            payload,
            inFlight.complete,
          );

          ui_web.TestEnvironment.tearDown();
          // Verify tearDown() is idempotent.
          ui_web.TestEnvironment.tearDown();

          final afterTearDown = Completer<ByteData?>();
          ui.PlatformDispatcher.instance.sendPlatformMessage(
            'flutter/debug-echo',
            payload,
            afterTearDown.complete,
          );

          expect(await inFlight.future.timeout(const Duration(seconds: 2)), isNull);
          final ByteData? echoed = await afterTearDown.future.timeout(const Duration(seconds: 2));
          expect(echoed, isNotNull);
          expect(echoed!.getUint32(0), 42);
        },
      );

      test('delivers burst of messages across engine channels in FIFO order', () async {
        const channels = <String>[
          'flutter/platform',
          'flutter/assets',
          'flutter/debug-echo',
          'flutter/skia',
          'flutter/navigation',
        ];
        final order = <int>[];
        final replies = <ByteData?>[];
        final done = Completer<void>();

        for (var i = 0; i < channels.length; i++) {
          ui.PlatformDispatcher.instance.sendPlatformMessage(channels[i], ByteData(0), (
            ByteData? reply,
          ) {
            order.add(i);
            replies.add(reply);
            if (order.length == channels.length) {
              done.complete();
            }
          });
        }
        expect(order, isEmpty);

        await done.future.timeout(const Duration(seconds: 2));
        expect(order, <int>[0, 1, 2, 3, 4]);
        expect(replies, everyElement(isNull));
      });
    });
  }, skip: ui_web.browser.isFirefox);
}

class MockAppLifecycleState extends AppLifecycleState {
  int activeCallCount = 0;
  int deactivateCallCount = 0;

  void detach() {
    onAppLifecycleStateChange(ui.AppLifecycleState.detached);
  }

  void resume() {
    onAppLifecycleStateChange(ui.AppLifecycleState.resumed);
  }

  void inactive() {
    onAppLifecycleStateChange(ui.AppLifecycleState.inactive);
  }

  void hidden() {
    onAppLifecycleStateChange(ui.AppLifecycleState.hidden);
  }

  @override
  void activate() {
    activeCallCount++;
  }

  @override
  void deactivate() {
    deactivateCallCount++;
  }
}
