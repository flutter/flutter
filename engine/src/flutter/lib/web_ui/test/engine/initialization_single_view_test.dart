// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart' as engine;
import 'package:ui/ui_web/src/ui_web.dart' as ui_web;

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

void testMain() {
  test(
    'bootstrapEngineServices and bootstrapEngineUi support single-view mode with null hostElement',
    () async {
      engine.debugResetEngineInitializationState();
      engine.debugResetConfiguration();
      addTearDown(() {
        engine.debugResetEngineInitializationState();
        engine.debugResetConfiguration();
      });

      const engineConfiguration = ui_web.WebEngineConfiguration();
      await ui_web.bootstrapEngineServices(configuration: engineConfiguration);
      expect(engine.initializationState, engine.DebugEngineInitializationState.initializedServices);
      expect(engine.configuration.multiViewEnabled, isFalse);
      expect(engine.configuration.hostElement, isNull);

      await ui_web.bootstrapEngineUi();
      expect(engine.initializationState, engine.DebugEngineInitializationState.initialized);
    },
    skip: ui_web.browser.isFirefox, // https://github.com/flutter/flutter/issues/160096
  );
}
