// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

@TestOn('browser')
library;

import 'dart:js_interop';

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/ui_web/src/ui_web.dart' show CanvasKitVariant;

import '../common/matchers.dart';

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

void testMain() {
  group('Default configuration values', () {
    const defaultConfig = WebEngineConfiguration();

    test('canvasKitVariant', () {
      expect(defaultConfig.canvasKitVariant, CanvasKitVariant.auto);
    });

    test('multiViewEnabled', () {
      expect(defaultConfig.multiViewEnabled, isFalse);
    });
  });

  group('FlutterConfiguration.fromJS', () {
    test('can receive non-existing properties without crashing', () {
      expect(() {
        FlutterConfiguration.fromJS(
          <String, Object?>{'nonexistentProperty': 32.0}.jsify()! as JsFlutterConfiguration,
        );
      }, returnsNormally);
    });

    group('canvasKitVariant', () {
      test('value undefined - defaults to "auto"', () {
        final WebEngineConfiguration config = FlutterConfiguration.fromJS(
          // With an empty map, the canvasKitVariant is undefined in JS.
          <String, Object?>{}.jsify()! as JsFlutterConfiguration,
        );

        expect(config.canvasKitVariant, CanvasKitVariant.auto);
      });

      test('value - converts to CanvasKitVariant enum (or throw)', () {
        expect(
          () => FlutterConfiguration.fromJS(
            <String, Object?>{'canvasKitVariant': 'foo'}.jsify()! as JsFlutterConfiguration,
          ),
          throwsArgumentError,
        );

        final WebEngineConfiguration autoConfig = FlutterConfiguration.fromJS(
          <String, Object?>{'canvasKitVariant': 'auto'}.jsify()! as JsFlutterConfiguration,
        );
        expect(autoConfig.canvasKitVariant, CanvasKitVariant.auto);

        final WebEngineConfiguration fullConfig = FlutterConfiguration.fromJS(
          <String, Object?>{'canvasKitVariant': 'full'}.jsify()! as JsFlutterConfiguration,
        );
        expect(fullConfig.canvasKitVariant, CanvasKitVariant.full);

        final WebEngineConfiguration chromiumConfig = FlutterConfiguration.fromJS(
          <String, Object?>{'canvasKitVariant': 'chromium'}.jsify()! as JsFlutterConfiguration,
        );
        expect(chromiumConfig.canvasKitVariant, CanvasKitVariant.chromium);
      });
    });

    test('multiViewEnabled', () {
      final WebEngineConfiguration config = FlutterConfiguration.fromJS(
        <String, Object?>{'multiViewEnabled': true}.jsify()! as JsFlutterConfiguration,
      );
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
