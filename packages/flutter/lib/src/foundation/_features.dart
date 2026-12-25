// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:meta/meta.dart';

/// Whether the windowing feature is enabled for the current
/// application.
///
/// Do not use this API. Flutter will make breaking changes
/// to this API, even in patch versions.
///
/// If this returns `false`, `@internal` APIs in the following
/// files will throw an `UnsupportedError`:
///
/// 1. packages/flutter/lib/src/widgets/_window.dart
/// 2. packages/flutter/lib/src/widgets/_window_io.dart
/// 3. packages/flutter/lib/src/widgets/_window_web.dart
/// 4. packages/flutter/lib/src/widgets/_window_win32.dart
///
/// See: https://github.com/flutter/flutter/issues/30701.
@internal
bool isWindowingEnabled = debugEnabledFeatureFlags.contains('windowing');

/// Whether the framework computes the regions where Flutter content that
/// accepts pointer events paints on top of platform views, so that pointer
/// events over those regions can be routed to Flutter instead of the platform
/// view.
///
/// Do not use this API. Flutter will make breaking changes
/// to this API, even in patch versions.
///
/// This currently only has an effect on the web. Changing the value takes
/// effect on the next frame that is composited.
///
/// See: packages/flutter/lib/src/rendering/_hit_test_regions.dart.
@internal
bool isAutomaticPointerInterceptorsEnabled = debugEnabledFeatureFlags.contains(
  'automatic-pointer-interceptors',
);

/// The feature flags this app was built with.
///
/// Do not use this API. Flutter can and will make breaking changes to this API.
@internal
final Set<String> debugEnabledFeatureFlags = <String>{
  ...const String.fromEnvironment('FLUTTER_ENABLED_FEATURE_FLAGS').split(','),
};
