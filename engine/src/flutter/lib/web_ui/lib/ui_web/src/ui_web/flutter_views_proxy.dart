// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.
import 'dart:js_interop';

import 'package:ui/src/engine.dart';

import 'configuration.dart';

/// Exposes web-only functionality for this app's `FlutterView`s objects.
final FlutterViewManagerProxy views = FlutterViewManagerProxy(
  viewManager: EnginePlatformDispatcher.instance.viewManager,
);

/// This class exposes web-only attributes for the registered views in a multi-view app.
class FlutterViewManagerProxy {
  FlutterViewManagerProxy({required FlutterViewManager viewManager}) : _viewManager = viewManager;
  // The proxied viewManager instance.
  final FlutterViewManager _viewManager;

  /// Returns the host element for [viewId].
  ///
  /// In the full-page mode, the host element is the `<body>` element of the page
  /// and the view is the one and only [PlatformDispatcher.implicitView].
  ///
  /// In the add-to-app mode, the host element is the value of `hostElement`
  /// provided when creating the view.
  ///
  /// This is useful for plugins and apps to have a safe DOM Element where they
  /// can add their own custom HTML elements (for example: file inputs for the
  /// file_selector plugin).
  JSAny? getHostElement(int viewId) {
    return _viewManager.getHostElement(viewId) as JSAny?;
  }

  /// Returns the `initialData` configuration value passed when `viewId` was added.
  ///
  /// Developers can access the initial data from Dart in two ways:
  ///  * Defining their own JS-interop extension type that describes what you're
  ///    passing to your views, to retain type safety on Dart (preferred).
  ///  * Calling [JSAnyUtilityExtension.dartify] and accessing the
  ///    returned object as if it were a [Map] (not recommended).
  JSAny? getInitialData(int viewId) {
    return _viewManager.getOptions(viewId)?.initialData;
  }

  /// Adds a view to the application, embedding it into the host element specified in [options].
  ///
  /// The engine must be fully initialized (for example, after
  /// [bootstrapEngineUi] completes) and [WebEngineConfiguration.multiViewEnabled]
  /// must be `true`; otherwise this throws an [AssertionError] in debug mode.
  ///
  /// This registers an embedded view within the DOM element provided in
  /// [FlutterViewOptions.hostElement]. The newly created view will participate in
  /// frame rendering and receive pointer, text, and semantics events.
  ///
  /// Returns the unique integer identifier `viewId` assigned to the new view. The host
  /// application can then bind widgets to this view using the `View` widget or multi-view
  /// app builders.
  ///
  /// To unmount and destroy the view, call [removeView] with the returned `viewId`.
  int addView(FlutterViewOptions options) {
    assert(
      initializationState == DebugEngineInitializationState.initialized,
      'Cannot addView before the engine is initialized.',
    );
    assert(configuration.multiViewEnabled, 'Cannot addView when multiView is not enabled');
    return _viewManager.createAndRegisterView(options).viewId;
  }

  /// Removes and disposes the view with the given [viewId].
  ///
  /// [WebEngineConfiguration.multiViewEnabled] must be `true`; otherwise this
  /// throws an [AssertionError] in debug mode.
  ///
  /// Unregisters the view from the engine's view manager, removes its DOM nodes,
  /// and disposes of its associated rendering surface.
  ///
  /// Returns the [FlutterViewOptions] that the view was created with, or `null`
  /// if no view exists with [viewId] (in which case this call is a no-op).
  FlutterViewOptions? removeView(int viewId) {
    assert(configuration.multiViewEnabled, 'Cannot removeView when multiView is not enabled');
    return _viewManager.disposeAndUnregisterView(viewId);
  }
}

/// Options for creating and embedding a new Flutter view.
///
/// Describes the configuration of a view embedded into a web page, including its
/// DOM container element, layout constraints, and optional initial data payload.
final class FlutterViewOptions {
  /// Creates options for a new Flutter view.
  ///
  /// The [hostElement] parameter is required and specifies the DOM container element
  /// (such as an `HTMLElement`) where the view's canvas and DOM elements are mounted.
  ///
  /// [viewConstraints] optionally specifies layout constraints for the view in logical pixels.
  ///
  /// [initialData] is an optional custom JS value passed to the view, which can
  /// later be retrieved via [FlutterViewManagerProxy.getInitialData].
  const FlutterViewOptions({required this.hostElement, this.viewConstraints, this.initialData});

  /// The DOM element into which the Flutter view will be embedded.
  final JSObject hostElement;

  /// The constraints for the Flutter view.
  final FlutterViewConstraints? viewConstraints;

  /// Optional initial data to pass to the Flutter view.
  final JSAny? initialData;
}

/// Constraints for the size of an embedded Flutter view.
///
/// All dimension attributes are expressed in *logical* pixels.
final class FlutterViewConstraints {
  /// Creates constraints for a Flutter view in logical pixels.
  const FlutterViewConstraints({this.minWidth, this.maxWidth, this.minHeight, this.maxHeight});

  /// The minimum width of the Flutter view, in logical pixels.
  final double? minWidth;

  /// The maximum width of the Flutter view, in logical pixels.
  final double? maxWidth;

  /// The minimum height of the Flutter view, in logical pixels.
  final double? minHeight;

  /// The maximum height of the Flutter view, in logical pixels.
  final double? maxHeight;
}
