// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:ui/src/engine.dart';
import 'package:ui/ui.dart' as ui;
import 'package:ui/ui_web/src/ui_web.dart' as ui_web;
import 'package:web_test_fonts/web_test_fonts.dart';

/// The mode the app is running in.
/// Keep these in sync with the same constants on the framework-side under foundation/constants.dart.
const bool kReleaseMode = bool.fromEnvironment('dart.vm.product');

/// A constant that is true if the application was compiled in profile mode.
const bool kProfileMode = bool.fromEnvironment('dart.vm.profile');

/// A constant that is true if the application was compiled in debug mode.
const bool kDebugMode = !kReleaseMode && !kProfileMode;

/// Returns mode of the app is running in as a string.
String get buildMode => kReleaseMode
    ? 'release'
    : kProfileMode
    ? 'profile'
    : 'debug';

/// A benchmark metric that includes frame-related computations prior to
/// submitting layer and picture operations to the underlying renderer, such as
/// CanvasKit and Skwasm. During this phase we compute transforms, clips, and
/// other information needed for rendering.
const String kProfilePrerollFrame = 'preroll_frame';

/// A benchmark metric that includes submitting layer and picture information
/// to the renderer.
const String kProfileApplyFrame = 'apply_frame';

/// A benchmark metric that includes preparation and frame submission, including
/// asynchronous rasterization.
const String kProfilePresentationDuration = 'presentation_duration';

final List<ui.VoidCallback> _hotRestartListeners = <ui.VoidCallback>[];

/// Requests that [listener] is called just before hot restarting the app.
void registerHotRestartListener(ui.VoidCallback listener) {
  _hotRestartListeners.add(listener);
}

/// Pretends that hot restart is about to happen.
///
/// Useful in tests to check that the engine performs appropriate clean-ups,
/// such as removing static DOM listeners, prior to allowing the Dart runtime
/// to re-initialize the program.
void debugEmulateHotRestart() {
  // While hot restart listeners are executing, more listeners may be added. To
  // avoid concurrent modification, the listeners are copies and emptied. If new
  // listeners are added in the process, the loop will pick them up.
  while (_hotRestartListeners.isNotEmpty) {
    final List<ui.VoidCallback> copyOfListeners = _hotRestartListeners.toList();
    _hotRestartListeners.clear();
    for (final listener in copyOfListeners) {
      listener();
    }
  }
}

/// How far along the initialization process the engine is currently is.
///
/// The initialization process starts with [none] and proceeds in increasing
/// `index` number until [initialized].
enum DebugEngineInitializationState {
  /// Initialization hasn't started yet.
  uninitialized,

  /// The engine is initializing its non-UI services.
  initializingServices,

  /// The engine has initialized its non-UI services, but hasn't started
  /// initializing the UI.
  initializedServices,

  /// The engine started attaching UI surfaces to the web page.
  initializingUi,

  /// The engine has fully completed initialization.
  ///
  /// At this point the framework can start using the engine for I/O, rendering,
  /// etc.
  ///
  /// This is the final state of the engine.
  initialized,
}

/// The current initialization state of the engine.
///
/// See [DebugEngineInitializationState] for possible states.
DebugEngineInitializationState get initializationState => _initializationState;
DebugEngineInitializationState _initializationState = DebugEngineInitializationState.uninitialized;

/// Resets the state back to [DebugEngineInitializationState.uninitialized].
///
/// This is for testing only.
void debugResetEngineInitializationState() {
  _initializationState = DebugEngineInitializationState.uninitialized;
}

/// Initializes non-UI engine services.
///
/// Does not put any UI onto the page. It is therefore safe to call this
/// function while the page is showing non-Flutter UI, such as a loading
/// indicator, a splash screen, or in an add-to-app scenario where the host page
/// is written using a different web framework.
///
/// See also:
///
///  * [initializeEngineUi], which is typically called after this function, and
///    puts UI elements on the page.
Future<void> initializeEngineServices({
  ui_web.AssetManager? assetManager,
  ui_web.WebEngineConfiguration? engineConfiguration,
}) async {
  if (_initializationState != DebugEngineInitializationState.uninitialized) {
    throw StateError(
      'Invalid engine initialization state. `initializeEngineServices` was '
      'called, but the engine has already started initialization and is '
      'currently in state "$_initializationState".',
    );
  }
  _initializationState = DebugEngineInitializationState.initializingServices;

  // Store `configuration` so user settings are available to the engine.
  FlutterConfiguration.setUserConfiguration(engineConfiguration);

  // Called by the Web runtime just before hot restarting the app.
  //
  // This extension cleans up resources that are registered with browser's
  // global singletons that Dart compiler is unable to clean-up automatically.
  //
  // This extension does not need to clean-up Dart statics. Those are cleaned
  // up by the compiler.
  developer.registerExtension('ext.flutter.disassemble', (_, _) {
    for (final ui.VoidCallback listener in _hotRestartListeners) {
      listener();
    }
    return Future<developer.ServiceExtensionResponse>.value(
      developer.ServiceExtensionResponse.result('OK'),
    );
  });

  if (Profiler.isBenchmarkMode) {
    Profiler.ensureInitialized();
  }

  assert(() {
    if (assetManager == null && _assetManager != null && configuration.assetBase != null) {
      domWindow.console.warn(
        'An AssetManager was already initialized before `initializeEngineServices`, '
        'so `configuration.assetBase` (${configuration.assetBase}) will be ignored.',
      );
    }
    return true;
  }());
  assetManager ??= _assetManager ?? ui_web.AssetManager(assetBase: configuration.assetBase);
  setAssetManager(assetManager);

  Future<void> initializeRendererCallback() async => renderer.initialize();
  await Future.wait<void>(<Future<void>>[
    initializeRendererCallback(),
    _downloadAssetFonts(),
    _loadContentHashedAssetManifest(ui_web.assetManager),
  ]);
  _initializationState = DebugEngineInitializationState.initializedServices;
}

/// Initializes the UI surfaces for the Flutter framework to render to.
///
/// Must be called after [initializeEngineServices].
///
/// This function will start altering the HTML structure of the page. If used
/// in an add-to-app scenario, the host page is expected to prepare for Flutter
/// UI appearing on screen prior to calling this function.
Future<void> initializeEngineUi() async {
  if (_initializationState != DebugEngineInitializationState.initializedServices) {
    throw StateError(
      'Invalid engine initialization state. `initializeEngineUi` was '
      'called while the engine initialization state was '
      '"$_initializationState". `initializeEngineUi` can only be called '
      'when the engine is in state '
      '"${DebugEngineInitializationState.initializedServices}".',
    );
  }
  _initializationState = DebugEngineInitializationState.initializingUi;

  RawKeyboard.initialize(onMacOs: ui_web.browser.operatingSystem == ui_web.OperatingSystem.macOs);
  KeyboardBinding.initInstance();

  // Ensures Flutter renders a global "generator" meta-tag.
  ensureMetaTag('generator', 'Flutter');

  if (!configuration.multiViewEnabled) {
    ensureImplicitViewInitialized(hostElement: configuration.hostDomElement);
  }
  _initializationState = DebugEngineInitializationState.initialized;
}

ui_web.AssetManager get engineAssetManager => _assetManager!;
ui_web.AssetManager? _assetManager;

/// Sets the [ui_web.AssetManager] used by the Flutter Engine.
///
/// If [assetManager] is omitted, a default [ui_web.AssetManager] is used.
void setAssetManager([ui_web.AssetManager? assetManager]) {
  if (_assetManager == null) {
    _assetManager = assetManager ?? ui_web.AssetManager();
    return;
  }
  if (assetManager == null || assetManager == _assetManager) {
    return;
  }
  _assetManager = assetManager;
}

final RegExp _hashedExtensionSuffixPattern = RegExp(
  r'\.[0-9a-f]{8}((?:\.(?:js|wasm|mjs)\.map)|(?:\.[^./]+))?$',
);

String _stripContentHash(String path) {
  return path.replaceFirstMapped(_hashedExtensionSuffixPattern, (Match m) => m.group(1) ?? '');
}

String debugStripContentHash(String path) => _stripContentHash(path);

Map<String, String> _contentHashedAssetMap = const <String, String>{};

/// Resolves [asset] against the content-hashed asset lookup table loaded from
/// `AssetManifest.bin.json` and `_flutter.buildConfig.extraAssets`.
String resolveContentHashedAsset(String asset) {
  return _contentHashedAssetMap[asset] ?? asset;
}

String _toOnDiskEncodedAssetPath(String assetPath) {
  try {
    final String decoded = Uri.decodeFull(assetPath);
    return Uri(path: Uri.encodeFull(decoded)).path;
  } on ArgumentError {
    return assetPath;
  }
}

void _indexAssetKeyVariants(Map<String, String> map, String key, String onDiskValue) {
  map[key] = onDiskValue;
  map[Uri.encodeFull(key)] = onDiskValue;
  map[Uri(path: Uri.encodeFull(key)).path] = onDiskValue;
  try {
    final String decoded = Uri.decodeFull(key);
    map[decoded] = onDiskValue;
    map[Uri.encodeFull(decoded)] = onDiskValue;
    map[Uri(path: Uri.encodeFull(decoded)).path] = onDiskValue;
  } on ArgumentError {
    // Ignore malformed percent-encoding in keys.
  }
}

/// Updates the internal content-hash lookup table used by [ui_web.AssetManager.getAssetUrl].
void setContentHashedAssetMap(Map<String, String> assetMap) {
  if (assetMap.isEmpty) {
    _contentHashedAssetMap = const <String, String>{};
    return;
  }
  final normalized = <String, String>{};
  for (final MapEntry<String, String> entry in assetMap.entries) {
    final String key = entry.key;
    final String rawValue = entry.value;
    final String onDiskValue = _toOnDiskEncodedAssetPath(rawValue);
    _indexAssetKeyVariants(normalized, key, onDiskValue);
    _indexAssetKeyVariants(normalized, rawValue, onDiskValue);
  }
  _contentHashedAssetMap = normalized;
}

Future<void> debugLoadContentHashedAssetManifest(ui_web.AssetManager assetManager) =>
    _loadContentHashedAssetManifest(assetManager);

Future<void> _loadContentHashedAssetManifest(ui_web.AssetManager assetManager) async {
  final assetMap = <String, String>{};
  final String? manifestFile = flutter?.buildConfig?.assetManifest?.toDart;
  if (manifestFile != null && manifestFile.isNotEmpty) {
    assetMap['AssetManifest.bin.json'] = manifestFile;
  }
  final String? fontManifestFile = flutter?.buildConfig?.fontManifest?.toDart;
  if (fontManifestFile != null && fontManifestFile.isNotEmpty) {
    assetMap['FontManifest.json'] = fontManifestFile;
  }
  final JSObject? extraAssetsJs = flutter?.buildConfig?.extraAssets;
  if (extraAssetsJs != null) {
    final Object? dartifiedExtra = extraAssetsJs.dartify();
    if (dartifiedExtra is Map<Object?, Object?>) {
      for (final MapEntry<Object?, Object?> entry in dartifiedExtra.entries) {
        final Object? k = entry.key;
        final Object? v = entry.value;
        if (k is String && v is String && v.isNotEmpty) {
          assetMap[k] = v;
        }
      }
    }
  }
  setContentHashedAssetMap(assetMap);
  if (manifestFile == null || manifestFile.isEmpty) {
    return;
  }
  try {
    final response = await assetManager.loadAsset(manifestFile) as HttpFetchResponse;
    if (!response.hasPayload) {
      printWarning('Asset manifest does not exist at `${response.url}` - ignoring.');
      return;
    }
    final Uint8List rawJsonBytes = await response.asUint8List();
    final Object? base64String = utf8.decoder.fuse(json.decoder).convert(rawJsonBytes);
    if (base64String is! String) {
      return;
    }
    final Uint8List messageBytes = base64.decode(base64String);
    final Object? decoded = const StandardMessageCodec().decodeMessage(
      ByteData.sublistView(messageBytes),
    );
    if (decoded is Map<Object?, Object?>) {
      for (final MapEntry<Object?, Object?> entry in decoded.entries) {
        final Object? key = entry.key;
        final Object? variants = entry.value;
        if (key is String && variants is List<Object?> && variants.isNotEmpty) {
          String? primaryAsset;
          for (final Object? v in variants) {
            if (v is Map<Object?, Object?>) {
              final variantAsset = v['asset'] as String?;
              if (variantAsset != null) {
                final String onDiskVariant = _toOnDiskEncodedAssetPath(variantAsset);
                if (v['dpr'] == null && primaryAsset == null) {
                  primaryAsset = onDiskVariant;
                }
                final String unhashedVariant = _stripContentHash(variantAsset);
                assetMap.putIfAbsent(unhashedVariant, () => onDiskVariant);
                assetMap.putIfAbsent(variantAsset, () => onDiskVariant);
              }
            }
          }
          final Object? firstVariant = variants.first;
          if (primaryAsset == null && firstVariant is Map<Object?, Object?>) {
            final firstAsset = firstVariant['asset'] as String?;
            if (firstAsset != null) {
              primaryAsset = _toOnDiskEncodedAssetPath(firstAsset);
            }
          }
          if (primaryAsset != null) {
            assetMap[key] = primaryAsset;
          }
        }
      }
      setContentHashedAssetMap(assetMap);
    }
  } catch (e) {
    printWarning('Failed to load content-hashed asset manifest ($manifestFile): $e');
  }
}

Future<void> _downloadAssetFonts() async {
  renderer.fontCollection.clear();

  if (ui_web.TestEnvironment.instance.forceTestFonts) {
    // Load the embedded test font before loading fonts from the assets so that
    // the embedded test font is the default (first) font.
    await renderer.fontCollection.loadFontFromBytes(
      EmbeddedTestFont.flutterTest.data,
      fontFamily: EmbeddedTestFont.flutterTest.fontFamily,
    );
  }

  if (_assetManager != null) {
    await renderer.fontCollection.loadAssetFonts(await fetchFontManifest(ui_web.assetManager));
  }
}
