// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_FLUTTERPLATFORMVIEWCOMPOSITOR_H_
#define FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_FLUTTERPLATFORMVIEWCOMPOSITOR_H_

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@class FlutterPlatformViewInfo;
@class FlutterPlatformViewLayer;

/// Applies the frames, transforms, clips, opacity, and backdrop filters described by
/// `FlutterPlatformViewLayer`s to the views of platform views.
///
/// `FlutterPlatformViewsController` uses this class to composite platform views in `presentFrame:`.
///
/// Must only be used on the platform thread.
@interface FlutterPlatformViewCompositor : NSObject

- (instancetype)init NS_DESIGNATED_INITIALIZER;

/// Composites the platform view described by `layer`.
///
/// This method sets the frames of `platformView`'s root view (a `ChildClippingView`) and touch
/// intercepting view, then applies the layer's mutators. It doesn't apply the mutators if
/// `flutterView` is nil.
///
/// It divides by `devicePixelRatio` to convert the layer from physical pixels to points.
- (void)compositeLayer:(FlutterPlatformViewLayer*)layer
       forPlatformView:(FlutterPlatformViewInfo*)platformView
           flutterView:(nullable UIView*)flutterView
      devicePixelRatio:(CGFloat)devicePixelRatio;

@end

NS_ASSUME_NONNULL_END

#endif  // FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_FLUTTERPLATFORMVIEWCOMPOSITOR_H_
