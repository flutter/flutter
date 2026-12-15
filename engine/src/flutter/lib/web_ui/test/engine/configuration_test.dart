// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

@TestOn('browser')
library;

import 'dart:js_interop';

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/ui_web/src/ui_web.dart' show CanvasKitVariant, WebEngineConfiguration;

import '../common/matchers.dart';

@JS('window.flutterConfiguration')
external set _windowFlutterConfiguration(JsFlutterConfiguration? value);

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

void testMain() {
  tearDown(debugResetConfiguration);

  group('Default configuration values', () {
    const defaultConfig = WebEngineConfiguration();

    test('canvasKitVariant', () {
      expect(defaultConfig.canvasKitVariant, CanvasKitVariant.auto);
    });

    test('multiViewEnabled', () {
      expect(defaultConfig.multiViewEnabled, isFalse);
    });
  });

  group('JsFlutterConfiguration.toDart', () {
    test('can receive non-existing properties without crashing', () {
      expect(() {
        (<String, Object?>{'nonexistentProperty': 32.0}.jsify()! as JsFlutterConfiguration)
            .toDart();
      }, returnsNormally);
    });

    group('canvasKitVariant', () {
      test('value undefined - defaults to "auto"', () {
        final WebEngineConfiguration config =
            // With an empty map, the canvasKitVariant is undefined in JS.
            (<String, Object?>{}.jsify()! as JsFlutterConfiguration).toDart();

        expect(config.canvasKitVariant, CanvasKitVariant.auto);
      });

      test('value - converts to CanvasKitVariant enum (or falls back to auto)', () {
        final WebEngineConfiguration unknownConfig =
            (<String, Object?>{'canvasKitVariant': 'foo'}.jsify()! as JsFlutterConfiguration)
                .toDart();
        expect(unknownConfig.canvasKitVariant, CanvasKitVariant.auto);

        final WebEngineConfiguration autoConfig =
            (<String, Object?>{'canvasKitVariant': 'auto'}.jsify()! as JsFlutterConfiguration)
                .toDart();
        expect(autoConfig.canvasKitVariant, CanvasKitVariant.auto);

        final WebEngineConfiguration fullConfig =
            (<String, Object?>{'canvasKitVariant': 'full'}.jsify()! as JsFlutterConfiguration)
                .toDart();
        expect(fullConfig.canvasKitVariant, CanvasKitVariant.full);

        final WebEngineConfiguration chromiumConfig =
            (<String, Object?>{'canvasKitVariant': 'chromium'}.jsify()! as JsFlutterConfiguration)
                .toDart();
        expect(chromiumConfig.canvasKitVariant, CanvasKitVariant.chromium);
      });
    });

    test('multiViewEnabled', () {
      final WebEngineConfiguration config =
          (<String, Object?>{'multiViewEnabled': true}.jsify()! as JsFlutterConfiguration).toDart();
      expect(config.multiViewEnabled, isTrue);
    });
  });

  group('setUserConfiguration', () {
    test('stores config if JS configuration was null', () async {
      FlutterConfiguration.legacy(null);

      FlutterConfiguration.setUserConfiguration(
        const WebEngineConfiguration(canvasKitBaseUrl: '/one_more_url/'),
      );

      expect(configuration.canvasKitBaseUrl, '/one_more_url/');
    });

    test('throws assertion error if window.flutterConfiguration is set', () async {
      _windowFlutterConfiguration =
          <String, Object?>{'canvasKitBaseUrl': '/some_other_url/'}.jsify()!
              as JsFlutterConfiguration;
      addTearDown(() => _windowFlutterConfiguration = null);

      expect(() {
        FlutterConfiguration.setUserConfiguration(
          const WebEngineConfiguration(canvasKitBaseUrl: '/yet_another_url/'),
        );
      }, throwsAssertionError);
    });

    test('throws assertion error if already initialized from JS', () async {
      FlutterConfiguration.legacy(
        <String, Object?>{'canvasKitBaseUrl': '/some_other_url/'}.jsify()!
            as JsFlutterConfiguration,
      );

      expect(() {
        FlutterConfiguration.setUserConfiguration(
          const WebEngineConfiguration(canvasKitBaseUrl: '/yet_another_url/'),
        );
      }, throwsAssertionError);
    });
  });

  group('FlutterConfiguration.legacy', () {
    test('initializes with null', () async {
      final WebEngineConfiguration config = FlutterConfiguration.legacy(null);

      expect(config.canvasKitBaseUrl, 'canvaskit/'); // _defaultCanvasKitBaseUrl
    });

    test('legacy constructor initializes with a Js Object', () async {
      final WebEngineConfiguration config = FlutterConfiguration.legacy(
        <String, Object?>{'canvasKitBaseUrl': '/some_other_url/'}.jsify()!
            as JsFlutterConfiguration,
      );

      expect(config.canvasKitBaseUrl, '/some_other_url/');
    });
  });
}
