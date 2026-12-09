// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_FLUTTERIOSPOINTEREVENT_H_
#define FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_FLUTTERIOSPOINTEREVENT_H_

#include <stdint.h>

#include "flutter/shell/platform/embedder/embedder.h"

/// A pointer event for the iOS embedder.
///
/// Mirrors `FlutterPointerEvent` from `embedder.h`, extended with the fields
/// iOS reports that `FlutterPointerEvent` does not yet carry. Once those fields
/// are added to `embedder.h`, this wrapper can be replaced with
/// `FlutterPointerEvent` directly.
typedef struct {
  /// Embedder API pointer event fields.
  FlutterPointerEvent base;

  /// 64-bit device identifier used while iOS still identifies touches and
  /// gesture recognizers by pointer address. Replaced by `base.device`
  /// (`int32_t`) once iOS maps them to 32-bit IDs.
  int64_t device_id;

  /// The major radius of the contact area in physical pixels.
  double radius_major;
  /// The minimum estimated radius of the contact area in physical pixels.
  double radius_min;
  /// The maximum estimated radius of the contact area in physical pixels.
  double radius_max;

  /// The stylus tilt angle in radians (0 = perpendicular, pi/2 = flat).
  double tilt;
  /// The stylus azimuth orientation in radians (-pi < orientation <= pi).
  double orientation;
} FlutterIOSPointerEvent;

#endif  // FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_FLUTTERIOSPOINTEREVENT_H_
