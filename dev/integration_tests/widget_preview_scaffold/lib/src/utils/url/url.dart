// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// NOTE: originally from package:devtools_app_shared

import 'dart:async';
import 'dart:convert' show jsonDecode;
import 'dart:ui' show Brightness, VoidCallback;

import 'package:flutter/foundation.dart' show immutable, visibleForTesting;

import '_url_stub.dart'
    if (dart.library.js_interop) '_url_web.dart'
    as platform_url;

export '_url_stub.dart'
    if (dart.library.js_interop) '_url_web.dart'
    show getWebUrl, loadQueryParams, updateQueryParameter, webRedirect;

/// Outcome of a `POST __api/sync` request from the live preview toolbar.
typedef LiveSyncResult = ({bool compileSuccess, String? errorMessage});

/// Callback for updating [EmbedPreviewParams], optionally deferring URL
/// persistence (`updateUrl: false`) during high-frequency gestures like resize
/// drags so `history.replaceState` is only called on commit.
typedef EmbedParamsChangedCallback =
    void Function(EmbedPreviewParams params, {bool updateUrl});

const _kCompileErrorKey = 'compileError';
const _kCompileSuccessKey = 'compileSuccess';
const _kErrorKey = 'error';
const _kZoomPrecisionScale = 10000.0;

/// Parses the HTTP response from `POST __api/sync` into a [LiveSyncResult].
LiveSyncResult parseLiveSyncResponse({
  required String body,
  required bool ok,
  required int status,
}) {
  Object? decoded;
  try {
    decoded = jsonDecode(body);
  } on FormatException {
    decoded = null;
  }
  final Map<Object?, Object?>? payload = decoded is Map<Object?, Object?>
      ? decoded
      : null;
  String? readError(String key) => switch (payload?[key]) {
    final String message => _nonEmpty(message),
    _ => null,
  };
  if (!ok) {
    return (
      compileSuccess: false,
      errorMessage: readError(_kErrorKey) ?? 'Sync failed with status $status.',
    );
  }
  if (payload case {_kCompileSuccessKey: final bool compileSuccess}) {
    return (
      compileSuccess: compileSuccess,
      errorMessage: readError(_kCompileErrorKey),
    );
  }
  return (
    compileSuccess: false,
    errorMessage: 'Unexpected sync response from preview server.',
  );
}

String? _nonEmpty(String? value) =>
    value != null && value.isNotEmpty ? value : null;

String? _debugUrlFragmentOverride;
Uri? _debugBaseUriOverride;
StreamSubscription<String>? _platformFragmentSubscription;
final StreamController<String> _urlFragmentChangeController =
    StreamController<String>.broadcast(
      sync: true,
      onListen: () {
        if (platform_url.platformUrlFragmentChanges
            case final Stream<String> platformChanges) {
          _platformFragmentSubscription ??= platformChanges.listen(
            (_) => _urlFragmentChangeController.add(getUrlFragment()),
          );
        }
      },
      onCancel: () async {
        final StreamSubscription<String>? platformSub =
            _platformFragmentSubscription;
        _platformFragmentSubscription = null;
        await platformSub?.cancel();
      },
    );
var _debugReloadCount = 0;
var _debugHotReloadCount = 0;
int? _debugInitialLiveRevision;
VoidCallback? _debugOnReloadCallback;
Future<int?> Function(int sinceRevision)? _debugHotReloadHandler;
Future<LiveSyncResult> Function()? _debugTriggerSyncHandler;

/// Returns the current URL fragment without any leading `'#'`, or a test
/// override set via [debugSetUrlFragment].
String getUrlFragment() =>
    _debugUrlFragmentOverride ?? platform_url.readPlatformUrlFragment();

/// Returns the current base [Uri] for resolving relative proxy paths.
Uri getBaseUri() => _debugBaseUriOverride ?? platform_url.readPlatformBaseUri();

/// Broadcasts updated URL fragments whenever the browser hash changes.
Stream<String> get onUrlFragmentChange => _urlFragmentChangeController.stream;

/// Reloads the current browser window, preserving the URL fragment.
void reloadWindow() {
  _debugReloadCount++;
  if (_debugOnReloadCallback case final VoidCallback callback) {
    callback();
    return;
  }
  platform_url.reloadPlatformWindow();
}

/// Replaces the current embed URL fragment via `history.replaceState` without
/// adding a browser history entry.
void replaceEmbedUrl(String fragment) {
  final Uri updatedUri = buildSanitizedEmbedUri(getBaseUri(), fragment);
  final bool replacedInBrowser = platform_url.replacePlatformUrl(updatedUri);
  if (!replacedInBrowser || _debugUrlFragmentOverride != null) {
    _debugUrlFragmentOverride = updatedUri.fragment;
  }
  if (_debugBaseUriOverride != null) {
    _debugBaseUriOverride = updatedUri;
  }
}

/// Returns the initial live-server revision stamped in
/// `__embed_main_module.bootstrap.js`, or `null` if unavailable.
int? get initialLiveRevision =>
    _debugInitialLiveRevision ?? platform_url.readPlatformInitialLiveRevision();

/// Fetches changed DDC modules since [sinceRevision] via
/// `GET __api/hot-reload?since=<rev>` and hot-reloads them in-place using
/// `window.dartDevEmbedder.hotReload`, returning the updated server revision or
/// `null` if in-place hot reload is unavailable or fails.
Future<int?> hotReloadLiveModules({
  required String expectedScaffoldStream,
  required int sinceRevision,
}) async {
  _debugHotReloadCount++;
  if (_debugHotReloadHandler case final handler?) {
    return handler(sinceRevision);
  }
  return platform_url.hotReloadPlatformLiveModules(
    expectedScaffoldStream: expectedScaffoldStream,
    sinceRevision: sinceRevision,
  );
}

/// Triggers a preview sync/reload via `POST __api/sync` on the live server.
Future<LiveSyncResult> triggerLiveSync() async {
  if (_debugTriggerSyncHandler case final handler?) {
    return handler();
  }
  return platform_url.triggerPlatformLiveSync();
}

/// Number of times [reloadWindow] has been invoked in tests.
@visibleForTesting
int get debugReloadCount => _debugReloadCount;

/// Number of times [hotReloadLiveModules] has been invoked in tests.
@visibleForTesting
int get debugHotReloadCount => _debugHotReloadCount;

/// Updates the simulated URL fragment (and optional [baseUri]) for tests and
/// notifies [onUrlFragmentChange] listeners.
@visibleForTesting
void debugSetUrlFragment(String fragment, {Uri? baseUri}) {
  _debugUrlFragmentOverride = fragment;
  if (baseUri != null) {
    _debugBaseUriOverride = baseUri;
  }
  _urlFragmentChangeController.add(getUrlFragment());
}

/// Registers an optional callback invoked by [reloadWindow] during tests.
@visibleForTesting
void debugSetReloadHandler(VoidCallback? onReload) {
  _debugOnReloadCallback = onReload;
}

/// Overrides [initialLiveRevision] during tests.
@visibleForTesting
void debugSetInitialLiveRevision(int? revision) {
  _debugInitialLiveRevision = revision;
}

/// Registers an optional test handler for [hotReloadLiveModules].
@visibleForTesting
void debugSetHotReloadHandler(
  Future<int?> Function(int sinceRevision)? handler,
) {
  _debugHotReloadHandler = handler;
}

/// Registers an optional test handler for [triggerLiveSync].
@visibleForTesting
void debugSetTriggerSyncHandler(Future<LiveSyncResult> Function()? handler) {
  _debugTriggerSyncHandler = handler;
}

/// Resets all URL test overrides and counters.
@visibleForTesting
void debugResetUrlTestState() {
  _debugUrlFragmentOverride = null;
  _debugBaseUriOverride = null;
  _debugReloadCount = 0;
  _debugHotReloadCount = 0;
  _debugInitialLiveRevision = null;
  _debugOnReloadCallback = null;
  _debugHotReloadHandler = null;
  _debugTriggerSyncHandler = null;
}

final _kLeadingFragmentCharsPattern = RegExp(r'^[#/?]+');

/// Parses URL fragment key/value pairs using query-string decoding after
/// stripping any leading `'#'`, `'/'`, or `'?'` characters.
Map<String, String> parseFragmentParameters(String fragment) {
  final String normalized = fragment.trim().replaceFirst(
    _kLeadingFragmentCharsPattern,
    '',
  );
  if (normalized.isEmpty) {
    return const <String, String>{};
  }
  try {
    return Uri.splitQueryString(normalized);
  } on ArgumentError {
    return const <String, String>{};
  } on FormatException {
    return const <String, String>{};
  }
}

/// Returns `true` when [fragment] contains at least one managed embed key.
bool hasEmbedFragmentParameters(String fragment) => parseFragmentParameters(
  fragment,
).keys.any(_kManagedEmbedQueryKeys.contains);

/// Formats a numeric embed parameter (such as zoom, width, height, or
/// textScale) as a canonical decimal string without trailing `.0` noise.
String formatEmbedNumericParam(double value) {
  final double rounded =
      (value * _kZoomPrecisionScale).roundToDouble() / _kZoomPrecisionScale;
  return rounded == rounded.truncateToDouble()
      ? rounded.toInt().toString()
      : rounded.toString();
}

const _kManagedEmbedQueryKeys = <String>{
  EmbedPreviewParams.kBrightnessParam,
  EmbedPreviewParams.kDtdProxyParam,
  EmbedPreviewParams.kEmbedParam,
  EmbedPreviewParams.kHeightParam,
  EmbedPreviewParams.kPreviewIdParam,
  EmbedPreviewParams.kTextScaleParam,
  EmbedPreviewParams.kWidthParam,
  EmbedPreviewParams.kZoomParam,
};

/// Returns [currentUri] with [fragment] applied and managed embed query
/// parameters stripped from `queryParameters`, while preserving unrelated
/// query parameters and keeping `embed` outside `/live` routes so browser
/// reloads continue routing through the embed server handler.
Uri buildSanitizedEmbedUri(Uri currentUri, String fragment) {
  final bool keepEmbedQuery = !EmbedPreviewParams.isLiveUriPath(currentUri);
  final preservedQuery = <String, List<String>>{
    for (final MapEntry(:String key, :List<String> value)
        in currentUri.queryParametersAll.entries)
      if (!_kManagedEmbedQueryKeys.contains(key) ||
          (keepEmbedQuery && key == EmbedPreviewParams.kEmbedParam))
        key: value,
  };
  return Uri(
    scheme: currentUri.scheme,
    userInfo: currentUri.userInfo,
    host: currentUri.host,
    port: currentUri.hasPort ? currentUri.port : null,
    path: currentUri.path,
    queryParameters: preservedQuery.isEmpty ? null : preservedQuery,
    fragment: fragment.startsWith('#') ? fragment.substring(1) : fragment,
  );
}

const _kLivePathSegment = '/live';
const _kLivePathTrailingSlash = '/live/';

/// Resolves the live server root [Uri] from [baseUri] by stripping any trailing
/// `/live`, `/live/`, or non-slash last path segment and clearing query/fragment.
Uri resolveLiveRootUri(Uri baseUri) {
  var path = baseUri.path;
  if (path.endsWith(_kLivePathTrailingSlash)) {
    path = path.substring(
      0,
      path.length - (_kLivePathTrailingSlash.length - 1),
    );
  } else if (path.endsWith(_kLivePathSegment)) {
    path = path.substring(0, path.length - (_kLivePathSegment.length - 1));
  } else if (!path.endsWith('/')) {
    final int lastSlash = path.lastIndexOf('/');
    path = lastSlash >= 0 ? path.substring(0, lastSlash + 1) : '/';
  }
  return Uri(
    scheme: baseUri.scheme,
    userInfo: baseUri.userInfo,
    host: baseUri.host,
    port: baseUri.hasPort ? baseUri.port : null,
    path: path.isEmpty ? '/' : path,
  );
}

/// Parsed URL fragment configuration for chromeless single-preview or
/// all-previews embed mode.
@immutable
class EmbedPreviewParams {
  const EmbedPreviewParams({
    this.brightness,
    this.dtdProxy,
    this.height,
    this.isEmbed = false,
    this.previewId,
    this.showControls = false,
    this.textScale,
    this.width,
    this.zoom,
  });

  /// Parses embed parameters from the current browser URL and fragment.
  factory EmbedPreviewParams.fromCurrentUrl() =>
      EmbedPreviewParams.fromFragment(getUrlFragment(), baseUri: getBaseUri());

  /// Parses embed parameters from [fragment], inheriting query defaults and
  /// `/live` route detection from [baseUri] when provided.
  factory EmbedPreviewParams.fromFragment(String fragment, {Uri? baseUri}) {
    final params = <String, String>{
      ...?baseUri?.queryParameters,
      ...parseFragmentParameters(fragment),
    };
    final bool showControls = baseUri != null && isLiveUriPath(baseUri);
    return EmbedPreviewParams(
      brightness: switch (params[kBrightnessParam]) {
        kLightBrightness => .light,
        kDarkBrightness => .dark,
        _ => null,
      },
      dtdProxy: _nonEmpty(params[kDtdProxyParam]),
      height: _parsePositiveFiniteDouble(params[kHeightParam]),
      isEmbed: params[kEmbedParam] == kEmbedEnabledValue || showControls,
      previewId: _nonEmpty(params[kPreviewIdParam]),
      showControls: showControls,
      textScale: _parsePositiveFiniteDouble(params[kTextScaleParam]),
      width: _parsePositiveFiniteDouble(params[kWidthParam]),
      zoom: switch (_parsePositiveFiniteDouble(params[kZoomParam])) {
        final double parsed => clampZoom(parsed),
        null => null,
      },
    );
  }

  static const kAllPreviewsValue = '*';
  static const kBrightnessParam = 'brightness';
  static const kDarkBrightness = 'dark';
  static const kDefaultDtdProxyPath = 'dtd_ws';
  static const kDefaultZoom = 1.0;
  static const kDtdProxyParam = 'dtdProxy';
  static const kEmbedEnabledValue = '1';
  static const kEmbedParam = 'embed';
  static const kHeightParam = 'height';
  static const kHttpScheme = 'http';
  static const kHttpsScheme = 'https';
  static const kLightBrightness = 'light';
  static const kMaxZoom = 4.0;
  static const kMinZoom = 0.25;
  static const kPreviewIdParam = 'previewId';
  static const kTextScaleParam = 'textScale';
  static const kWidthParam = 'width';
  static const kWsScheme = 'ws';
  static const kWssScheme = 'wss';
  static const kZoomEpsilon = 1e-6;
  static const kZoomParam = 'zoom';
  static const kZoomStep = 0.25;

  /// Clamps [zoom] to `[kMinZoom, kMaxZoom]`.
  static double clampZoom(double zoom) => zoom.clamp(kMinZoom, kMaxZoom);

  /// Returns `true` when [uri] points to the `/live` interactive viewer route.
  static bool isLiveUriPath(Uri uri) =>
      uri.path.endsWith(_kLivePathSegment) ||
      uri.path.endsWith(_kLivePathTrailingSlash);

  /// Explicit brightness override (`light` or `dark`), or `null` to inherit.
  final Brightness? brightness;

  /// Relative path to the scoped DTD WebSocket proxy endpoint, if overridden.
  final String? dtdProxy;

  /// Explicit preview viewport height in logical pixels, or `null` for auto.
  final double? height;

  /// Whether embed mode (`#embed=1` or `/live`) is active.
  final bool isEmbed;

  /// Target preview identifier or shorthand name, or `null`/`*` for gallery.
  final String? previewId;

  /// Whether the `/live` top toolbar and resize controls are displayed.
  final bool showControls;

  /// Explicit text scale factor override, or `null` to inherit.
  final double? textScale;

  /// Explicit preview viewport width in logical pixels, or `null` for auto.
  final double? width;

  /// Explicit canvas zoom multiplier clamped to `[kMinZoom, kMaxZoom]`.
  final double? zoom;

  /// Whether this embed configuration targets the grouped all-previews gallery
  /// (when [previewId] is omitted, empty, or [kAllPreviewsValue]).
  bool get isAllPreviews => previewId == null || previewId == kAllPreviewsValue;

  /// Returns a copy of this configuration with the specified fields updated.
  EmbedPreviewParams copyWith({
    Brightness? brightness,
    bool clearBrightness = false,
    bool clearHeight = false,
    bool clearPreviewId = false,
    bool clearWidth = false,
    bool clearZoom = false,
    double? height,
    String? previewId,
    double? width,
    double? zoom,
  }) => EmbedPreviewParams(
    brightness: clearBrightness ? null : (brightness ?? this.brightness),
    dtdProxy: dtdProxy,
    height: clearHeight ? null : (height ?? this.height),
    isEmbed: isEmbed,
    previewId: clearPreviewId ? null : (previewId ?? this.previewId),
    showControls: showControls,
    textScale: textScale,
    width: clearWidth ? null : (width ?? this.width),
    zoom: clearZoom ? null : (zoom ?? this.zoom),
  );

  /// Serializes this configuration into a canonical URL fragment query string
  /// without a leading `'#'`.
  String toFragment() {
    final queryParams = <String, String>{
      if (isEmbed) kEmbedParam: kEmbedEnabledValue,
      if (_nonEmpty(previewId) case final String id) kPreviewIdParam: id,
      if (brightness case final Brightness b)
        kBrightnessParam: b == .dark ? kDarkBrightness : kLightBrightness,
      if (width case final double w) kWidthParam: formatEmbedNumericParam(w),
      if (height case final double h) kHeightParam: formatEmbedNumericParam(h),
      if (textScale case final double s)
        kTextScaleParam: formatEmbedNumericParam(s),
      if (zoom case final double z when (z - kDefaultZoom).abs() > kZoomEpsilon)
        kZoomParam: formatEmbedNumericParam(z),
      if (_nonEmpty(dtdProxy) case final String proxy) kDtdProxyParam: proxy,
    };
    return queryParams.isEmpty ? '' : Uri(queryParameters: queryParams).query;
  }

  /// Returns a copy of this configuration with [zoom] clamped to
  /// `[kMinZoom, kMaxZoom]`, or cleared to `null` when at [kDefaultZoom].
  EmbedPreviewParams withZoom(double nextZoom) {
    final double clamped = clampZoom(nextZoom);
    final bool isDefault = (clamped - kDefaultZoom).abs() <= kZoomEpsilon;
    return copyWith(zoom: clamped, clearZoom: isDefault);
  }

  /// Resolves [dtdProxy] (or [kDefaultDtdProxyPath] when [isEmbed] is `true`)
  /// against [baseUri] using `ws` or `wss`, or returns `null` if [baseUri] has
  /// no authority, is not HTTP/HTTPS, or [dtdProxy] is unset outside embed
  /// mode.
  Uri? resolveDtdProxyUri(Uri baseUri) {
    if (baseUri.authority.isEmpty ||
        (baseUri.scheme != kHttpScheme && baseUri.scheme != kHttpsScheme)) {
      return null;
    }
    final String wsScheme = baseUri.scheme == kHttpsScheme
        ? kWssScheme
        : kWsScheme;
    final String? proxy =
        _nonEmpty(dtdProxy) ?? (isEmbed ? kDefaultDtdProxyPath : null);
    if (proxy == null) {
      return null;
    }
    final String resolvedPath = proxy.startsWith('/')
        ? proxy
        : '${resolveLiveRootUri(baseUri).path}$proxy';
    return Uri(
      scheme: wsScheme,
      host: baseUri.host,
      port: baseUri.hasPort ? baseUri.port : null,
      path: resolvedPath,
    );
  }

  static double? _parsePositiveFiniteDouble(String? value) {
    if (value == null || value.isEmpty) {
      return null;
    }
    final double? parsed = double.tryParse(value);
    return parsed != null && parsed.isFinite && parsed > 0 ? parsed : null;
  }

  Object get _equalityKey => (
    brightness,
    dtdProxy,
    height,
    isEmbed,
    previewId,
    showControls,
    textScale,
    width,
    zoom,
  );

  @override
  int get hashCode => _equalityKey.hashCode;

  @override
  bool operator ==(Object other) =>
      other is EmbedPreviewParams && _equalityKey == other._equalityKey;
}
