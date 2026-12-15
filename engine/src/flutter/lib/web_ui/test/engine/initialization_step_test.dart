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
  test('initializeAssetManager sets ui_web.assetManager', () {
    // Calling with no argument when unset creates a default AssetManager.
    ui_web.initializeAssetManager();
    expect(ui_web.assetManager, isNotNull);

    // Calling with an explicit manager replaces it.
    final customManager = ui_web.AssetManager(assetsDir: 'custom_assets');
    ui_web.initializeAssetManager(customManager);
    expect(ui_web.assetManager, customManager);

    // Calling with no argument when already set is a no-op.
    ui_web.initializeAssetManager();
    expect(ui_web.assetManager, customManager);
  });

  test(
    'bootstrapEngineServices and bootstrapEngineUi initialize engine in steps',
    () async {
      // Reset the engine
      engine.debugResetEngineInitializationState();
      engine.debugResetConfiguration();
      addTearDown(() {
        engine.debugResetEngineInitializationState();
        engine.debugResetConfiguration();
      });

      expect(engine.initializationState, engine.DebugEngineInitializationState.uninitialized);

      final customManager = ui_web.AssetManager(assetsDir: 'custom_assets');
      ui_web.initializeAssetManager(customManager);

      expect(ui_web.assetManager, customManager);

      const engineConfiguration = ui_web.WebEngineConfiguration(multiViewEnabled: true);
      await ui_web.bootstrapEngineServices(configuration: engineConfiguration);

      expect(engine.initializationState, engine.DebugEngineInitializationState.initializedServices);
      expect(engine.configuration.multiViewEnabled, isTrue);
      expect(
        ui_web.assetManager,
        customManager,
      ); // This must not change after engine initialization.

      await ui_web.bootstrapEngineUi();

      expect(engine.initializationState, engine.DebugEngineInitializationState.initialized);
    },
    skip: ui_web.browser.isFirefox, // https://github.com/flutter/flutter/issues/160096
  );
}
