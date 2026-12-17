// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_FLUTTERPLATFORMVIEWS_INTERNAL_H_
#define FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_FLUTTERPLATFORMVIEWS_INTERNAL_H_

#import "flutter/shell/platform/darwin/ios/framework/Headers/FlutterPlatformViews.h"

#import <UIKit/UIKit.h>

#import "flutter/shell/platform/darwin/common/framework/Headers/FlutterChannels.h"
#import "flutter/shell/platform/darwin/ios/framework/Headers/FlutterPlugin.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterPlatformViewLayer.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterViewResponder.h"

NS_ASSUME_NONNULL_BEGIN

// Returns the result of `-[FlutterPlatformViewFactory createWithFrame:viewIdentifier:arguments:]`.
// It's declared nonnull, but some plugins return nil.
NS_INLINE NSObject<FlutterPlatformView>* _Nullable FlutterPlatformViewFactoryCreate(
    NSObject<FlutterPlatformViewFactory>* factory,
    int64_t viewId,
    id _Nullable arguments) {
  return [factory createWithFrame:CGRectZero viewIdentifier:viewId arguments:arguments];
}

// Returns the result of `-[FlutterPlatformView view]`. It's declared nonnull, but some plugins
// return nil.
NS_INLINE UIView* _Nullable FlutterPlatformViewGetView(
    NSObject<FlutterPlatformView>* platformView) {
  return [platformView view];
}

NS_ASSUME_NONNULL_END

#endif  // FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_FLUTTERPLATFORMVIEWS_INTERNAL_H_
