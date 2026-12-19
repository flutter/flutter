// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:ui/src/engine.dart';
import 'package:ui/ui.dart' as ui;

import 'asset_manager.dart';
import 'configuration.dart';
import 'flutter_views_proxy.dart';

/// Bootstraps the Flutter Web engine and app.
///
/// If the app uses plugins, then the [registerPlugins] callback can be provided
/// to register those plugins. This is done typically by calling
/// `registerPlugins` from the auto-generated `web_plugin_registrant.dart` file.
///
/// The [runApp] callback is invoked to run the app after the engine is fully
/// initialized.
///
/// For more information, see what the `flutter_tools` does in the entrypoint
/// that it generates around the app's main method:
///
/// * https://github.com/flutter/flutter/blob/95be76ab7e3dca2def54454313e97f94f4ac4582/packages/flutter_tools/lib/src/web/file_generators/main_dart.dart#L14-L43
///
/// By default, engine initialization and app startup occur immediately and back
/// to back. They can be programmatically controlled by setting
/// `FlutterLoader.didCreateEngineInitializer`. For more information, see how
/// `flutter.js` does it:
///
/// * https://github.com/flutter/flutter/blob/95be76ab7e3dca2def54454313e97f94f4ac4582/packages/flutter_tools/lib/src/web/file_generators/js/flutter.js
Future<void> bootstrapEngine({ui.VoidCallback? registerPlugins, ui.VoidCallback? runApp}) async {
  // Create the object that knows how to bootstrap an app from JS and Dart.
  final bootstrap = AppBootstrap(
    initializeEngine: ([WebEngineConfiguration? configuration]) async {
      await initializeEngineServices(engineConfiguration: configuration);
    },
    runApp: () async {
      if (registerPlugins != null) {
        registerPlugins();
      }
      await initializeEngineUi();
      if (runApp != null) {
        runApp();
      }
    },
  );

  final FlutterLoader? loader = flutter?.loader;
  if (loader == null || loader.isAutoStart) {
    // The user does not want control of the app, bootstrap immediately.
    await bootstrap.autoStart();
  } else {
    // Yield control of the bootstrap procedure to the user.
    loader.didCreateEngineInitializer(bootstrap.prepareEngineInitializer());
  }
}

/// Initializes the [AssetManager] used by the Flutter Web Engine.
///
/// This should be called before [bootstrapEngineServices] (for example, by
/// external plugins or tools during early plugin registration). Calling this
/// with a non-null [manager] after [bootstrapEngineServices] replaces the
/// current [assetManager], but fonts and the asset manifest already loaded from
/// the previous manager will not be reloaded.
///
/// Calling this early causes [WebEngineConfiguration.assetBase] to be ignored
/// during later engine initialization.
///
/// If no [assetManager] is set and [manager] is omitted, a default [AssetManager] is used.
/// If an [assetManager] is already set, calling this with no argument is a no-op.
void initializeAssetManager([AssetManager? manager]) {
  setAssetManager(manager);
}

/// Bootstraps the non-UI services of the Flutter Web engine.
///
/// This applies the [configuration], sets up the [assetManager], initializes the
/// renderer (CanvasKit or Skwasm), and downloads the fonts from the font manifest.
/// It doesn't add any Flutter UI to the page.
///
/// Use this function along with [bootstrapEngineUi] when taking manual control over
/// engine initialization from a Dart web application (e.g. when embedding Flutter
/// inside an existing web page or framework) instead of the default [bootstrapEngine]
/// and `flutter_bootstrap.js`.
///
/// This must be called at most once and cannot be retried on failure (repeated
/// calls throw a [StateError]). A call to [bootstrapEngineServices] must be
/// followed by a call to [bootstrapEngineUi] before any Flutter views can be
/// rendered.
///
/// The renderer is chosen from the compile-time `FLUTTER_WEB_USE_SKIA` and
/// `FLUTTER_WEB_USE_SKWASM` defines (a [StateError] is thrown if neither is set).
/// Dart hosts not built by the Flutter tool must pass
/// `--dart-define=FLUTTER_WEB_USE_SKIA=true` for CanvasKit; Skwasm currently
/// requires `flutter.js` to set up `window._flutter_skwasmInstance`.
///
/// The [assetManager] can be explicitly supplied. If omitted, the one set by
/// [initializeAssetManager] is used, and `assetBase` from [configuration] is
/// ignored. If none was set, a new [AssetManager] is created with that `assetBase`.
Future<void> bootstrapEngineServices({
  AssetManager? assetManager,
  WebEngineConfiguration? configuration,
}) async {
  await initializeEngineServices(assetManager: assetManager, engineConfiguration: configuration);
}

/// Bootstraps the UI services of the Flutter Web engine.
///
/// Initializes the keyboard bindings and, when `multiViewEnabled` is false, creates
/// the implicit view and attaches it to the page.
///
/// Must only be used when manually initializing the engine from Dart. This must
/// be called once after [bootstrapEngineServices] completes (calling it out of
/// order or more than once throws a [StateError]), and cannot be retried on
/// failure.
///
/// Once this future completes, the engine is ready to accept views created via
/// [FlutterViewManagerProxy.addView] and render widget trees.
Future<void> bootstrapEngineUi() async {
  await initializeEngineUi();
}
