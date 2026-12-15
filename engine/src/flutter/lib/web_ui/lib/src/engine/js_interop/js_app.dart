// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:js_interop';

import 'package:ui/src/engine.dart';
import 'package:ui/ui_web/src/ui_web.dart' as ui_web;

/// The JS bindings for the configuration object passed to [FlutterApp.addView].
extension type JsFlutterViewOptions._(JSObject _) implements JSObject {
  external factory JsFlutterViewOptions({
    required DomElement hostElement,
    JsViewConstraints? viewConstraints,
    JSAny? initialData,
  });

  external DomElement? get hostElement;
  external JsViewConstraints? get viewConstraints;
  external JSAny? get initialData;

  static final Expando<JsFlutterViewOptions> _jsOptionsExpando = Expando<JsFlutterViewOptions>(
    '_jsViewOptions',
  );

  /// Converts this JS options object to a Dart [ui_web.FlutterViewOptions].
  ui_web.FlutterViewOptions toDart() {
    assert(hostElement != null, '`hostElement` passed to addView cannot be null.');
    final result = ui_web.FlutterViewOptions(
      hostElement: hostElement!,
      viewConstraints: viewConstraints?.toDart(),
      initialData: initialData,
    );
    _jsOptionsExpando[result] = this;
    return result;
  }

  /// Converts a Dart [ui_web.FlutterViewOptions] to a [JsFlutterViewOptions].
  static JsFlutterViewOptions? fromDart(ui_web.FlutterViewOptions? options) {
    if (options == null) {
      return null;
    }
    return _jsOptionsExpando[options] ??
        JsFlutterViewOptions(
          hostElement: options.hostDomElement,
          viewConstraints: options.viewConstraints != null
              ? JsViewConstraints.fromDart(options.viewConstraints!)
              : null,
          initialData: options.initialData,
        );
  }
}

/// Engine-only accessors for [ui_web.FlutterViewOptions].
extension FlutterViewOptionsExtension on ui_web.FlutterViewOptions {
  /// The host element, as the engine-internal [DomElement] type, which can't
  /// appear in `dart:ui_web`.
  DomElement get hostDomElement {
    assert(
      hostElement.isA<DomElement>(),
      '`hostElement` in FlutterViewOptions must be a DOM Element.',
    );
    return hostElement as DomElement;
  }
}

/// The JS bindings for a [ViewConstraints] object.
///
/// Attributes are expressed in *logical* pixels.
extension type JsViewConstraints._(JSObject _) implements JSObject {
  external factory JsViewConstraints({
    double? minWidth,
    double? maxWidth,
    double? minHeight,
    double? maxHeight,
  });

  external double? get minWidth;
  external double? get maxWidth;
  external double? get minHeight;
  external double? get maxHeight;

  /// Converts this JS constraints object to a Dart [ui_web.FlutterViewConstraints].
  ui_web.FlutterViewConstraints toDart() {
    return ui_web.FlutterViewConstraints(
      minWidth: minWidth,
      maxWidth: maxWidth,
      minHeight: minHeight,
      maxHeight: maxHeight,
    );
  }

  /// Converts a Dart [ui_web.FlutterViewConstraints] to a [JsViewConstraints].
  static JsViewConstraints fromDart(ui_web.FlutterViewConstraints constraints) {
    return JsViewConstraints(
      minWidth: constraints.minWidth,
      maxWidth: constraints.maxWidth,
      minHeight: constraints.minHeight,
      maxHeight: constraints.maxHeight,
    );
  }
}

/// The public JS API of a running Flutter Web App.
extension type FlutterApp._primary(JSObject _) implements JSObject {
  factory FlutterApp({
    required AddFlutterViewFn addView,
    required RemoveFlutterViewFn removeView,
  }) => FlutterApp._(
    addView: ((JsFlutterViewOptions options) => addView(options.toDart())).toJS,
    removeView: ((int id) => JsFlutterViewOptions.fromDart(removeView(id))).toJS,
  );
  external factory FlutterApp._({required JSFunction addView, required JSFunction removeView});

  @JS('addView')
  external int addView(JsFlutterViewOptions options);

  @JS('removeView')
  external JsFlutterViewOptions? removeView(int id);
}

/// Typedef for the function that adds a new view to the app.
///
/// Returns the ID of the newly created view.
typedef AddFlutterViewFn = int Function(ui_web.FlutterViewOptions);

/// Typedef for the function that removes a view from the app.
///
/// Returns the configuration used to create the view.
typedef RemoveFlutterViewFn = ui_web.FlutterViewOptions? Function(int);
