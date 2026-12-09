import 'dart:js_interop';

enum CanvasKitVariant {
  /// The appropriate variant is chosen based on the browser.
  ///
  /// This is the default variant.
  auto,

  /// The full variant that can be used in any browser.
  full,

  /// The variant that is optimized for Chromium browsers.
  ///
  /// WARNING: In most cases, you should use [auto] instead of this variant. Using
  /// this variant in a non-Chromium browser will result in a broken app.
  chromium,
}

/// Supplies Web Engine configuration properties.
class WebEngineConfiguration {
  /// Constructs an uninitialized configuration object.
  const WebEngineConfiguration({
    this.assetBase,
    this._canvasKitBaseUrl,
    this._canvasKitVariant,
    this._canvasKitForceCpuOnly,
    this._canvasKitForceMultiSurfaceRasterizer,
    this._canvasKitMaximumSurfaces,
    this.preferWebParagraph = false,
    this._debugShowSemanticsNodes,
    this.hostElement,
    this.multiViewEnabled = false,
    this.nonce,
    this.requestedRendererType,
    this._fontFallbackBaseUrl,
    this.debugSkipFontRetryDelay = false,
    this.forceSingleThreadedSkwasm = false,
    this.wasmAllowList,
  }) : assert(_canvasKitMaximumSurfaces == null || _canvasKitMaximumSurfaces >= 1);

  /// The absolute base URL of the location of the `assets` directory of the app.
  ///
  /// This value is useful when Flutter web assets are deployed to a separate
  /// domain (or subdirectory) from which the index.html is served, for example:
  ///
  /// * Application: https://www.my-app.com/
  /// * Flutter Assets: https://cdn.example.com/my-app/build-hash/assets/
  ///
  /// The `assetBase` value would be set to:
  ///
  /// * `'https://cdn.example.com/my-app/build-hash/'`
  ///
  /// It is also useful in the case that a Flutter web application is embedded
  /// into another web app, in a way that the `<base>` tag of the index.html
  /// cannot be set (because it'd break the host app), for example:
  ///
  /// * Application: https://www.my-app.com/
  /// * Flutter Assets: https://www.my-app.com/static/companion/flutter/assets/
  ///
  /// The `assetBase` would be set to:
  ///
  /// * `'/static/companion/flutter/'`
  ///
  /// Do not confuse this configuration value with [canvasKitBaseUrl].
  final String? assetBase;

  /// The base URL to use when downloading the CanvasKit script and associated
  /// wasm.
  ///
  /// The expected directory structure nested under this URL is as follows:
  ///
  ///     /canvaskit.js              - the build of CanvasKit JS API bindings
  ///     /canvaskit.wasm            - the build of CanvasKit WASM module
  ///
  /// The base URL can be overridden using the `FLUTTER_WEB_CANVASKIT_URL`
  /// environment variable or using the configuration API for JavaScript.
  ///
  /// When specifying using the environment variable set it in the Flutter tool
  /// using the `--dart-define` option. The value must end with a `/`.
  ///
  /// Example:
  ///
  /// ```bash
  /// flutter run \
  ///   -d chrome \
  ///   --web-renderer=canvaskit \
  ///   --dart-define=FLUTTER_WEB_CANVASKIT_URL=https://example.com/custom-canvaskit-build/
  /// ```
  String get canvasKitBaseUrl => _canvasKitBaseUrl ?? _defaultCanvasKitBaseUrl;
  final String? _canvasKitBaseUrl;
  static const String _defaultCanvasKitBaseUrl = String.fromEnvironment(
    'FLUTTER_WEB_CANVASKIT_URL',
    defaultValue: 'canvaskit/',
  );

  /// The variant of CanvasKit to download.
  ///
  /// Available values are:
  ///
  /// * `auto` - the default value. The engine will automatically detect the
  /// best variant to use based on the browser.
  ///
  /// * `full` - the full variant of CanvasKit that can be used in any browser.
  ///
  /// * `chromium` - the lite variant of CanvasKit that can be used in
  /// Chromium-based browsers.
  CanvasKitVariant get canvasKitVariant => _canvasKitVariant ?? .auto;
  final CanvasKitVariant? _canvasKitVariant;

  /// If set to true, forces CPU-only rendering in CanvasKit (i.e. the engine
  /// won't use WebGL).
  ///
  /// This is mainly used for testing or for apps that want to ensure they
  /// run on devices which don't support WebGL.
  bool get canvasKitForceCpuOnly => _canvasKitForceCpuOnly ?? _defaultCanvasKitForceCpuOnly;
  final bool? _canvasKitForceCpuOnly;
  static const bool _defaultCanvasKitForceCpuOnly = bool.fromEnvironment(
    'FLUTTER_WEB_CANVASKIT_FORCE_CPU_ONLY',
  );

  bool get canvasKitForceMultiSurfaceRasterizer =>
      _canvasKitForceMultiSurfaceRasterizer ?? _defaultCanvasKitForceMultiSurfaceRasterizer;
  final bool? _canvasKitForceMultiSurfaceRasterizer;
  static const bool _defaultCanvasKitForceMultiSurfaceRasterizer = bool.fromEnvironment(
    'FLUTTER_WEB_CANVASKIT_FORCE_MULTI_SURFACE_RASTERIZER',
  );

  /// The maximum number of canvases to use when rendering in CanvasKit.
  ///
  /// Limits the amount of overlays that can be created.
  int get canvasKitMaximumSurfaces => _canvasKitMaximumSurfaces ?? 8;
  final int? _canvasKitMaximumSurfaces;

  /// Enables the new WebParagraph implementation built on top of Chrome's Text Clusters
  /// API: https://github.com/fserb/canvas2D/blob/master/spec/enhanced-textmetrics.md
  ///
  /// If the browser doesn't support WebParagraph, this flag will have no effect.
  ///
  /// WARNING: This is an experimental feature.
  final bool preferWebParagraph;

  /// Set this flag to `true` to cause the engine to visualize the semantics tree
  /// on the screen for debugging.
  ///
  /// This only works in profile and release modes. Debug mode does not support
  /// passing compile-time constants.
  ///
  /// Example:
  ///
  /// ```bash
  /// flutter run -d chrome --profile --dart-define=FLUTTER_WEB_DEBUG_SHOW_SEMANTICS=true
  /// ```
  bool get debugShowSemanticsNodes => _debugShowSemanticsNodes ?? _defaultDebugShowSemanticsNodes;
  final bool? _debugShowSemanticsNodes;
  static const bool _defaultDebugShowSemanticsNodes = bool.fromEnvironment(
    'FLUTTER_WEB_DEBUG_SHOW_SEMANTICS',
  );

  /// Returns the [hostElement] in which the Flutter Application is supposed
  /// to render, or `null` if the user hasn't specified anything.
  final JSObject? hostElement;

  /// Sets Flutter Web in "multi-view" mode.
  ///
  /// Multi-view mode allows apps to:
  ///
  ///  * Start without a `hostElement`.
  ///  * Add/remove views (`hostElements`) from JS while the application is running.
  ///  * ...
  ///  * PROFIT?
  final bool multiViewEnabled;

  /// Returns a `nonce` to allowlist the inline styles that Flutter web needs.
  ///
  /// See: https://developer.mozilla.org/en-US/docs/Web/HTML/Global_attributes/nonce
  final String? nonce;

  /// Returns the [requestedRendererType] to be used with the current Flutter
  /// application, normally 'canvaskit' or 'auto'.
  ///
  /// This value may come from the JS configuration, but also a specific JS value:
  /// `window.flutterWebRenderer`.
  ///
  /// This is used by the Renderer class to decide how to initialize the engine.
  final String? requestedRendererType;

  /// Returns the base URL to load fallback fonts from. Fallback fonts are
  /// downloaded automatically when there is no font bundled with the app that
  /// can show a glyph that is being rendered.
  ///
  /// Defaults to 'https://fonts.gstatic.com/s/'.
  String get fontFallbackBaseUrl => _fontFallbackBaseUrl ?? 'https://fonts.gstatic.com/s/';
  final String? _fontFallbackBaseUrl;

  /// If set to true, the engine will skip the 1 second delay between font
  /// download retries.
  ///
  /// This is used for testing.
  final bool debugSkipFontRetryDelay;

  final bool forceSingleThreadedSkwasm;

  /// Overrides which browser engines are allowed to run WebAssembly builds.
  final Map<String, bool>? wasmAllowList;
}
