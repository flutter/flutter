// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// JavaScript API a Flutter Web application can use to configure the Web
/// Engine.
///
/// The configuration is passed from JavaScript to the engine as part of the
/// bootstrap process, through the `FlutterEngineInitializer.initializeEngine`
/// JS method, with an (optional) object of type [JsFlutterConfiguration].
///
/// This library also supports the legacy method of setting a plain JavaScript
/// object set as the `flutterConfiguration` property of the top-level `window`
/// object, but that approach is now deprecated and will warn users.
///
/// Both methods are **disallowed** to be used at the same time.
///
/// Example:
///
///     _flutter.loader.loadEntrypoint({
///       // ...
///       onEntrypointLoaded: async function(engineInitializer) {
///         let appRunner = await engineInitializer.initializeEngine({
///           // JsFlutterConfiguration goes here...
///           canvasKitBaseUrl: "https://example.com/my-custom-canvaskit/",
///         });
///         appRunner.runApp();
///       }
///     });
///
/// Example of the **deprecated** style (this will issue a JS console warning!):
///
///     <script>
///       window.flutterConfiguration = {
///         canvasKitBaseUrl: "https://example.com/my-custom-canvaskit/"
///       };
///     </script>
///
/// Configuration properties supplied via this object override those supplied
/// using the corresponding environment variables. For example, if both the
/// `canvasKitBaseUrl` config entry and the `FLUTTER_WEB_CANVASKIT_URL`
/// environment variables are provided, the `canvasKitBaseUrl` entry is used.

@JS()
library configuration;

import 'dart:js_interop';

import 'package:meta/meta.dart';
import 'package:ui/ui_web/src/ui_web.dart' as ui_web;

import 'dom.dart';

export 'package:ui/ui_web/src/ui_web.dart' show WebEngineConfiguration;

/// The Web Engine configuration for the current application.
ui_web.WebEngineConfiguration get configuration {
  if (_debugConfiguration != null) {
    return _debugConfiguration!;
  }
  return _configuration ??= FlutterConfiguration.legacy(_jsConfiguration);
}

ui_web.WebEngineConfiguration? _configuration;

ui_web.WebEngineConfiguration? _debugConfiguration;

/// Overrides the initial test configuration with new values coming from `newConfig`.
///
/// The initial test configuration (AKA `_jsConfiguration`) is set in the
/// `test_platform.dart` file. See: `window.flutterConfiguration` in `_testBootstrapHandler`.
///
/// The result of calling this method each time is:
///
///     [configuration] = _jsConfiguration + newConfig
///
/// Subsequent calls to this method don't *add* more to an already overridden
/// configuration; this method always starts from an original `_jsConfiguration`,
/// and adds `newConfig` to it.
///
/// If `newConfig` is null, [configuration] resets to the initial `_jsConfiguration`.
///
/// This must be called before the engine is initialized. Calling it after the
/// engine is initialized will result in some of the properties not taking
/// effect because they are consumed during initialization.
@visibleForTesting
void debugOverrideJsConfiguration(JsFlutterConfiguration? newConfig) {
  if (newConfig != null) {
    final newJsConfig = objectConstructor.assign(
      <String, Object>{}.jsify(),
      _jsConfiguration.jsify(),
      newConfig.jsify(),
    ) as JsFlutterConfiguration;

    _debugConfiguration = FlutterConfiguration.legacy(newJsConfig);
  } else {
    _debugConfiguration = null;
  }
}

extension FlutterConfiguration on ui_web.WebEngineConfiguration {
  static ui_web.WebEngineConfiguration legacy(JsFlutterConfiguration? config) {
    if (config == null) {
      return const ui_web.WebEngineConfiguration();
    }

    // Warn the user of the deprecated behavior.
    assert(() {
      domWindow.console.warn(
        'window.flutterConfiguration is now deprecated.\n'
        'Use engineInitializer.initializeEngine(config) instead.\n'
        'See: https://docs.flutter.dev/development/platform-integration/web/initialization',
      );

      if (_requestedRendererType != null) {
        domWindow.console.warn(
          'window.flutterWebRenderer is now deprecated.\n'
          'Use engineInitializer.initializeEngine(config) instead.\n'
          'See: https://docs.flutter.dev/development/platform-integration/web/initialization',
        );
      }
      return true;
    }());

    _usedLegacyConfigStyle = true;
    return fromJS(config);
  }

  static ui_web.WebEngineConfiguration fromJS(JsFlutterConfiguration config) {
    return ui_web.WebEngineConfiguration(
      assetBase: config.assetBase,
      canvasKitBaseUrl: config.canvasKitBaseUrl,
      canvasKitVariant: switch (config.canvasKitVariant) {
        String variant => ui_web.CanvasKitVariant.values.byName(variant),
        null => null,
      },
      canvasKitForceCpuOnly: config.canvasKitForceCpuOnly,
      canvasKitForceMultiSurfaceRasterizer: config.canvasKitForceMultiSurfaceRasterizer,
      canvasKitMaximumSurfaces: switch (config.canvasKitMaximumSurfaces?.toInt()) {
        int maximumSurfaces when maximumSurfaces < 1 => 1,
        int maximumSurfaces => maximumSurfaces,
        null => null,
      },
      preferWebParagraph: config.preferWebParagraph ?? false,
      debugShowSemanticsNodes: config.debugShowSemanticsNodes,
      hostElement: config.hostElement,
      multiViewEnabled: config.multiViewEnabled ?? false,
      nonce: config.nonce,
      requestedRendererType: config.renderer ?? _requestedRendererType,
      fontFallbackBaseUrl: config.fontFallbackBaseUrl,
      debugSkipFontRetryDelay: config.debugSkipFontRetryDelay ?? false,
      forceSingleThreadedSkwasm: config.forceSingleThreadedSkwasm ?? false,
      wasmAllowList: switch (config.wasmAllowList.dartify()) {
        Map<Object?, Object?> map => <String, bool>{
          for (final MapEntry<Object?, Object?> entry in map.entries)
            if (entry.key is String && entry.value is bool)
              entry.key! as String: entry.value! as bool,
        },
        _ => null,
      },
    );
  }

  static bool _usedLegacyConfigStyle = false;

  // Static constant parameters.
  //
  // These properties affect tree shaking and therefore cannot be supplied at
  // runtime. They must be static constants for the compiler to remove dead code
  // effectively.

  /// Whether to use the Skwasm rendering backend.
  ///
  /// If this is `false`, the engine will use the CanvasKit rendering backend.
  ///
  /// Using flutter tools option "--web-renderer=skwasm" sets this to `true`.
  static const bool flutterWebUseSkwasm = bool.fromEnvironment('FLUTTER_WEB_USE_SKWASM');

  /// Whether to use the CanvasKit rendering backend.
  ///
  /// If this is `false`, the engine will use the Skwasm rendering backend.
  ///
  /// Using flutter tools option "--web-renderer=canvaskit" sets this to `true`.
  static const bool useSkia = bool.fromEnvironment('FLUTTER_WEB_USE_SKIA');

  /// Sets [configuration] to [userConfig].
  ///
  /// This method is called by the engine initialization process, through the
  /// [initEngineServices] method.
  ///
  /// This method throws an AssertionError, if the configuration object has
  /// been set to anything non-null through the [FlutterConfiguration.legacy]
  /// constructor.
  static void setUserConfiguration(ui_web.WebEngineConfiguration? userConfig) {
    if (userConfig == null) {
      return;
    }

    assert(
      !_usedLegacyConfigStyle,
      'Use engineInitializer.initializeEngine(config) only. '
      'Using the (deprecated) window.flutterConfiguration and initializeEngine '
      'configuration simultaneously is not supported.',
    );
    assert(
      _requestedRendererType == null || userConfig.requestedRendererType == null,
      'Use engineInitializer.initializeEngine(config) only. '
      'Using the (deprecated) window.flutterWebRenderer and initializeEngine '
      'configuration simultaneously is not supported.',
    );

    _configuration = userConfig;
  }

  /// The host element, as the engine-internal [DomElement] type, which can't
  /// appear in `dart:ui_web`.
  DomElement? get hostDomElement {
    assert(
      hostElement.isA<DomElement>(),
      '`hostElement` in WebEngineConfiguration must be a DOM Element.',
    );
    return hostElement as DomElement?;
  }
}

@JS('window.flutterConfiguration')
external JsFlutterConfiguration? get _jsConfiguration;

/// The JS bindings for the object that's set as `window.flutterConfiguration`.
extension type JsFlutterConfiguration._(JSObject _) implements JSObject {
  external JsFlutterConfiguration({
    String? assetBase,
    String? canvasKitBaseUrl,
    String? canvasKitVariant,
    bool? canvasKitForceCpuOnly,
    bool? canvasKitForceMultiSurfaceRasterizer,
    double? canvasKitMaximumSurfaces,
    bool? debugShowSemanticsNodes,
    DomElement? hostElement,
    bool? multiViewEnabled,
    String? nonce,
    String? renderer,
    String? fontFallbackBaseUrl,
    bool? debugSkipFontRetryDelay,
    bool? forceSingleThreadedSkwasm,
    JSObject? wasmAllowList,
  });

  external String? get assetBase;
  external String? get canvasKitBaseUrl;
  external String? get canvasKitVariant;
  external bool? get canvasKitForceCpuOnly;
  external bool? get canvasKitForceMultiSurfaceRasterizer;
  external double? get canvasKitMaximumSurfaces;
  external bool? get preferWebParagraph;
  external bool? get debugShowSemanticsNodes;
  external DomElement? get hostElement;
  external bool? get multiViewEnabled;
  external String? get nonce;
  external String? get renderer;
  external String? get fontFallbackBaseUrl;
  external bool? get debugSkipFontRetryDelay;
  external bool? get forceSingleThreadedSkwasm;
  external JSObject? get wasmAllowList;
}

/// A JavaScript entrypoint that allows developer to set rendering backend
/// at runtime before launching the application.
@JS('window.flutterWebRenderer')
external String? get _requestedRendererType;
