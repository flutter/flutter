// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_FLUTTERPLATFORMVIEWCORNERRADII_H_
#define FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_FLUTTERPLATFORMVIEWCORNERRADII_H_

#import <CoreGraphics/CoreGraphics.h>

/// The corner radii of a rounded rect or rounded superellipse.
///
/// This is a C struct, rather than a Swift type, so that the C++ code that converts the engine's
/// mutators can create it.
typedef struct {
  CGSize topLeft;
  CGSize topRight;
  CGSize bottomRight;
  CGSize bottomLeft;
} FlutterPlatformViewCornerRadii;

#endif  // FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_FLUTTERPLATFORMVIEWCORNERRADII_H_
