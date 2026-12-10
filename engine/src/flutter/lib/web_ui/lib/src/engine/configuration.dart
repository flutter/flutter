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

/// The Web Engine configuration for the current application.
ui_web.WebEngineConfiguration get configuration {
  if (_debugConfiguration != null) {
    return _debugConfiguration!;
  }
  return _configuration ??= FlutterConfiguration.legacy(_jsConfiguration);
}

ui_web.WebEngineConfiguration? _configuration;

ui_web.WebEngineConfiguration? _debugConfiguration;

/// Overrides the active configuration with new values coming from `newConfig`.
///
/// Subsequent calls to this method layer `newConfig` on top of the active
/// [configuration].
///
/// If `newConfig` is null, [configuration] resets to the underlying
/// configuration (without debug overrides).
///
/// This must be called before the engine is initialized. Calling it after the
/// engine is initialized will result in some of the properties not taking
/// effect because they are consumed during initialization.
@visibleForTesting
void debugOverrideJsConfiguration(JsFlutterConfiguration? newConfig) {
  if (newConfig != null) {
    _debugConfiguration = configuration._withJsOverrides(newConfig);
  } else {
    _debugConfiguration = null;
  }
}

/// Resets the engine configuration state for testing.
@visibleForTesting
void debugResetConfiguration() {
  _configuration = null;
  _debugConfiguration = null;
}

extension FlutterConfiguration on ui_web.WebEngineConfiguration {
  static ui_web.WebEngineConfiguration legacy(JsFlutterConfiguration? config) {
    // Warn the user of the deprecated behavior.
    assert(() {
      if (config != null) {
        domWindow.console.warn(
          'window.flutterConfiguration is now deprecated.\n'
          'Use engineInitializer.initializeEngine(config) instead.\n'
          'See: https://docs.flutter.dev/development/platform-integration/web/initialization',
        );
      }

      if (_requestedRendererType != null) {
        domWindow.console.warn(
          'window.flutterWebRenderer is now deprecated.\n'
          'Use engineInitializer.initializeEngine(config) instead.\n'
          'See: https://docs.flutter.dev/development/platform-integration/web/initialization',
        );
      }
      return true;
    }());

    if (config == null) {
      return const ui_web.WebEngineConfiguration();
    }

    return config.toDart();
  }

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
      _configuration?.jsConfiguration == null && _jsConfiguration == null,
      'Use engineInitializer.initializeEngine(config) only. '
      'Using the (deprecated) window.flutterConfiguration and initializeEngine '
      'configuration simultaneously is not supported.',
    );

    _configuration = userConfig;
  }

  /// The host element, as the engine-internal [DomElement] type, which can't
  /// appear in `dart:ui_web`.
  DomElement? get hostDomElement {
    assert(
      hostElement == null || hostElement.isA<DomElement>(),
      '`hostElement` in WebEngineConfiguration must be a DOM Element.',
    );
    return hostElement as DomElement?;
  }

  static final Expando<JsFlutterConfiguration> _jsConfigExpando = Expando<JsFlutterConfiguration>(
    '_jsConfig',
  );

  /// The original [JsFlutterConfiguration] from which this configuration was
  /// created via [JsFlutterConfiguration.toDart], if any.
  @visibleForTesting
  JsFlutterConfiguration? get jsConfiguration => _jsConfigExpando[this];

  ui_web.WebEngineConfiguration _withJsOverrides(JsFlutterConfiguration overrides) {
    final result = ui_web.WebEngineConfiguration(
      assetBase: overrides.assetBase ?? assetBase,
      canvasKitBaseUrl: overrides.canvasKitBaseUrl ?? canvasKitBaseUrl,
      canvasKitVariant: switch (overrides.canvasKitVariant) {
        String variant => ui_web.CanvasKitVariant.values.byName(variant),
        null => canvasKitVariant,
      },
      canvasKitForceCpuOnly: overrides.canvasKitForceCpuOnly ?? canvasKitForceCpuOnly,
      canvasKitForceMultiSurfaceRasterizer:
          overrides.canvasKitForceMultiSurfaceRasterizer ?? canvasKitForceMultiSurfaceRasterizer,
      canvasKitMaximumSurfaces: switch (overrides.canvasKitMaximumSurfaces?.toInt()) {
        int maximumSurfaces when maximumSurfaces < 1 => 1,
        int maximumSurfaces => maximumSurfaces,
        null => canvasKitMaximumSurfaces,
      },
      preferWebParagraph: overrides.preferWebParagraph ?? preferWebParagraph,
      debugShowSemanticsNodes: overrides.debugShowSemanticsNodes ?? debugShowSemanticsNodes,
      hostElement: overrides.hostElement ?? hostElement,
      multiViewEnabled: overrides.multiViewEnabled ?? multiViewEnabled,
      nonce: overrides.nonce ?? nonce,
      fontFallbackBaseUrl: overrides.fontFallbackBaseUrl ?? fontFallbackBaseUrl,
    );
    if (jsConfiguration case final JsFlutterConfiguration originalJsConfig) {
      _jsConfigExpando[result] = originalJsConfig;
    }
    return result;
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

  /// Converts this JS configuration object to a Dart [ui_web.WebEngineConfiguration].
  ui_web.WebEngineConfiguration toDart() {
    final result = ui_web.WebEngineConfiguration(
      assetBase: assetBase,
      canvasKitBaseUrl: canvasKitBaseUrl,
      canvasKitVariant: switch (canvasKitVariant) {
        String variant => ui_web.CanvasKitVariant.values.byName(variant),
        null => null,
      },
      canvasKitForceCpuOnly: canvasKitForceCpuOnly,
      canvasKitForceMultiSurfaceRasterizer: canvasKitForceMultiSurfaceRasterizer,
      canvasKitMaximumSurfaces: switch (canvasKitMaximumSurfaces?.toInt()) {
        int maximumSurfaces when maximumSurfaces < 1 => 1,
        int maximumSurfaces => maximumSurfaces,
        null => null,
      },
      preferWebParagraph: preferWebParagraph ?? false,
      debugShowSemanticsNodes: debugShowSemanticsNodes,
      hostElement: hostElement,
      multiViewEnabled: multiViewEnabled ?? false,
      nonce: nonce,
      fontFallbackBaseUrl: fontFallbackBaseUrl,
    );
    FlutterConfiguration._jsConfigExpando[result] = this;
    return result;
  }
}

/// A JavaScript entrypoint that allows developer to set rendering backend
/// at runtime before launching the application.
@JS('window.flutterWebRenderer')
external String? get _requestedRendererType;
