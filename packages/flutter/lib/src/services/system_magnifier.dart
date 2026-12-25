// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// @docImport 'package:flutter/widgets.dart';
library;

import 'dart:ui' show Offset, Rect;

import 'package:flutter/foundation.dart';

import 'system_channels.dart';

/// Shows and hides the text magnifier drawn by the platform.
///
/// The platform shows at most one system magnifier at a time, so this class
/// has a single instance, given by [instance].
///
/// Currently, only supported on iOS 17.0 and later, where this is the system
/// loupe.
///
/// See also:
///
///  * [SystemTextMagnifier], which wraps this functionality in a widget.
final class SystemMagnifier {
  SystemMagnifier._();

  static final SystemMagnifier _instance = SystemMagnifier._();

  /// The system magnifier, or null if the platform has no system magnifier.
  ///
  /// For example, this completes with null on platforms other than iOS, and on
  /// iOS versions before 17.0, which have no system loupe.
  ///
  /// This asks the platform whether it has a system magnifier, so it is
  /// asynchronous.
  static Future<SystemMagnifier?> get instance async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) {
      return null;
    }
    final bool? supported = await SystemChannels.platform.invokeMethod<bool>(
      'Magnifier.isSystemMagnifierSupported',
    );
    return (supported ?? false) ? _instance : null;
  }

  /// Shows the system magnifier at `gesturePosition`, magnifying the caret
  /// at `caretRect`, or moves it there if it is already shown.
  ///
  /// Both are in the logical coordinates of the Flutter view.
  ///
  /// The returned [Future] completes with true if the magnifier is shown, and
  /// with false if it could not be shown this time. For example, on iOS it is
  /// not shown when the Flutter view is not loaded. A later call may succeed.
  ///
  /// See also:
  ///
  ///  * [hide], which hides the magnifier shown by this method.
  Future<bool> show({required Offset gesturePosition, required Rect caretRect}) async {
    final bool? shown = await SystemChannels.platform.invokeMethod<bool>(
      'Magnifier.showSystemMagnifier',
      <String, Object>{
        'position': <String, double>{'x': gesturePosition.dx, 'y': gesturePosition.dy},
        'caretRect': <String, double>{
          'x': caretRect.left,
          'y': caretRect.top,
          'width': caretRect.width,
          'height': caretRect.height,
        },
      },
    );
    return shown ?? false;
  }

  /// Hides the system magnifier shown by [show], if any.
  Future<void> hide() {
    return SystemChannels.platform.invokeMethod<void>('Magnifier.hideSystemMagnifier');
  }
}
