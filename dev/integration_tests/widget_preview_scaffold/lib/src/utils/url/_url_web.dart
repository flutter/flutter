// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// NOTE: originally from package:devtools_app_shared

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart';

import 'url.dart';

const _kApiHotReloadPath = '__api/hot-reload';
const _kApiSyncPath = '__api/sync';
const _kCacheNoStore = 'no-store';
const _kDartDevEmbedderKey = 'dartDevEmbedder';
const _kFullRestartRequiredKey = 'fullRestartRequired';
const _kHotReloadMethod = 'hotReload';
const _kHotReloadTimeout = Duration(seconds: 5);
const _kLibrariesKey = 'libraries';
const _kLiveRevisionKey = '__wpLiveRevision';
const _kMethodPost = 'POST';
const _kModulesKey = 'modules';
const _kRevisionKey = 'revision';
const _kScaffoldStreamKey = 'scaffoldStream';
const _kSinceParam = 'since';
const _kSrcKey = 'src';

/// Typed JS interop view over `window.dartDevEmbedder` for in-place DDC module
/// hot reload.
extension type _DartDevEmbedder._(JSObject _) implements JSObject {
  external JSPromise<JSAny?> hotReload(
    JSArray<JSString> filesToLoad,
    JSArray<JSString> librariesToReload,
  );
}

Map<String, String> loadQueryParams({String Function(String)? urlModifier}) {
  var url = getWebUrl()!;
  url = urlModifier?.call(url) ?? url;
  return Uri.parse(url).queryParameters;
}

String? getWebUrl() => window.location.toString();

void webRedirect(String url) {
  window.location.replace(url);
}

void updateQueryParameter(String key, String? value, {bool reload = false}) {
  final newQueryParams = Map.of(loadQueryParams());
  if (value == null) {
    newQueryParams.remove(key);
  } else {
    newQueryParams[key] = value;
  }
  final newUri = Uri.parse(
    window.location.toString(),
  ).replace(queryParameters: newQueryParams);
  window.history.replaceState(window.history.state, '', newUri.toString());

  if (reload) {
    window.location.reload();
  }
}

String readPlatformUrlFragment() {
  final String hash = window.location.hash;
  if (hash.isNotEmpty) {
    return hash.startsWith('#') ? hash.substring(1) : hash;
  }
  return Uri.base.fragment;
}

Uri readPlatformBaseUri() =>
    Uri.tryParse(window.location.toString()) ?? Uri.base;

Stream<String>? get platformUrlFragmentChanges => EventStreamProviders
    .hashChangeEvent
    .forTarget(window)
    .map((_) => readPlatformUrlFragment());

void reloadPlatformWindow() {
  window.location.reload();
}

bool replacePlatformUrl(Uri updatedUri) {
  window.history.replaceState(window.history.state, '', updatedUri.toString());
  return true;
}

_DartDevEmbedder? _resolveDartDevEmbedder() {
  final JSObject globalWindow = window as JSObject;
  final JSAny? embedder = globalWindow.getProperty<JSAny?>(
    _kDartDevEmbedderKey.toJS,
  );
  if (embedder == null || !embedder.isA<JSObject>()) {
    return null;
  }
  final embedderObj = embedder as JSObject;
  final JSAny? hotReloadFn = embedderObj.getProperty<JSAny?>(
    _kHotReloadMethod.toJS,
  );
  if (hotReloadFn == null || !hotReloadFn.isA<JSFunction>()) {
    return null;
  }
  return _DartDevEmbedder._(embedderObj);
}

int? readPlatformInitialLiveRevision() {
  final JSAny? raw = (window as JSObject).getProperty<JSAny?>(
    _kLiveRevisionKey.toJS,
  );
  return raw != null && raw.isA<JSNumber>()
      ? (raw as JSNumber).toDartInt
      : null;
}

Future<int?> hotReloadPlatformLiveModules({
  required String expectedScaffoldStream,
  required int sinceRevision,
}) async {
  try {
    final _DartDevEmbedder? embedder = _resolveDartDevEmbedder();
    if (embedder == null) {
      return null;
    }
    final Uri rootUri = resolveLiveRootUri(getBaseUri());
    final Uri hotReloadUri = rootUri.resolve(
      '$_kApiHotReloadPath?$_kSinceParam=$sinceRevision',
    );
    final Response response = await window
        .fetch(hotReloadUri.toString().toJS, RequestInit(cache: _kCacheNoStore))
        .toDart
        .timeout(_kHotReloadTimeout);
    if (!response.ok) {
      return null;
    }
    final String body = (await response.text().toDart.timeout(
      _kHotReloadTimeout,
    )).toDart;
    final Object? decoded = jsonDecode(body);
    if (decoded case {
      _kFullRestartRequiredKey: false,
      _kScaffoldStreamKey: final String stream,
      _kRevisionKey: final int nextRevision,
      _kModulesKey: final List<Object?> rawModules,
    } when stream == expectedScaffoldStream && nextRevision >= sinceRevision) {
      final filesToLoad = <JSString>[];
      final librariesToReload = <JSString>[];
      final seenLibraries = <String>{};
      for (final Object? entry in rawModules) {
        if (entry case {
          _kSrcKey: final String rawSrc,
          _kLibrariesKey: final List<Object?> rawLibraries,
        } when rawSrc.isNotEmpty && rawLibraries.isNotEmpty) {
          filesToLoad.add(rootUri.resolve(rawSrc).toString().toJS);
          for (final Object? lib in rawLibraries) {
            if (lib is! String || lib.isEmpty) {
              return null;
            }
            if (seenLibraries.add(lib)) {
              librariesToReload.add(lib.toJS);
            }
          }
        } else {
          return null;
        }
      }
      if (filesToLoad.isNotEmpty) {
        await embedder
            .hotReload(filesToLoad.toJS, librariesToReload.toJS)
            .toDart
            .timeout(_kHotReloadTimeout);
      }
      return nextRevision;
    }
    return null;
  } on Object {
    return null;
  }
}

Future<LiveSyncResult> triggerPlatformLiveSync() async {
  try {
    final Uri uri = resolveLiveRootUri(getBaseUri()).resolve(_kApiSyncPath);
    final Response response = await window
        .fetch(
          uri.toString().toJS,
          RequestInit(method: _kMethodPost, cache: _kCacheNoStore),
        )
        .toDart;
    final String body = (await response.text().toDart).toDart;
    return parseLiveSyncResponse(
      body: body,
      ok: response.ok,
      status: response.status,
    );
  } on Object catch (error) {
    return (compileSuccess: false, errorMessage: error.toString());
  }
}
