// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterPlatformViewLayer.h"

#import "flutter/shell/platform/darwin/common/framework/Headers/FlutterMacros.h"

FLUTTER_ASSERT_ARC

static BOOL CornerRadiiEqual(FlutterPlatformViewCornerRadii a, FlutterPlatformViewCornerRadii b) {
  return CGSizeEqualToSize(a.topLeft, b.topLeft) && CGSizeEqualToSize(a.topRight, b.topRight) &&
         CGSizeEqualToSize(a.bottomRight, b.bottomRight) &&
         CGSizeEqualToSize(a.bottomLeft, b.bottomLeft);
}

@implementation FlutterPlatformViewMutationInfo

- (instancetype)initWithType:(FlutterPlatformViewMutationInfoType)type {
  if (self = [super init]) {
    _type = type;
    _transform = CATransform3DIdentity;
  }
  return self;
}

- (void)dealloc {
  CGPathRelease(_path);
}

+ (instancetype)mutationWithOpacity:(double)opacity {
  FlutterPlatformViewMutationInfo* mutation =
      [[self alloc] initWithType:FlutterPlatformViewMutationInfoTypeOpacity];
  mutation->_opacity = opacity;
  return mutation;
}

+ (instancetype)mutationWithClipRect:(CGRect)rect {
  FlutterPlatformViewMutationInfo* mutation =
      [[self alloc] initWithType:FlutterPlatformViewMutationInfoTypeClipRect];
  mutation->_rect = rect;
  return mutation;
}

+ (instancetype)mutationWithClipRoundedRect:(CGRect)rect
                                      radii:(FlutterPlatformViewCornerRadii)radii {
  FlutterPlatformViewMutationInfo* mutation =
      [[self alloc] initWithType:FlutterPlatformViewMutationInfoTypeClipRoundedRect];
  mutation->_rect = rect;
  mutation->_cornerRadii = radii;
  return mutation;
}

+ (instancetype)mutationWithClipRoundedSuperellipse:(CGRect)rect
                                              radii:(FlutterPlatformViewCornerRadii)radii {
  FlutterPlatformViewMutationInfo* mutation =
      [[self alloc] initWithType:FlutterPlatformViewMutationInfoTypeClipRoundedSuperellipse];
  mutation->_rect = rect;
  mutation->_cornerRadii = radii;
  return mutation;
}

+ (instancetype)mutationWithClipPath:(CGPathRef)path {
  FlutterPlatformViewMutationInfo* mutation =
      [[self alloc] initWithType:FlutterPlatformViewMutationInfoTypeClipPath];
  mutation->_path = CGPathRetain(path);
  return mutation;
}

+ (instancetype)mutationWithTransform:(CATransform3D)transform {
  FlutterPlatformViewMutationInfo* mutation =
      [[self alloc] initWithType:FlutterPlatformViewMutationInfoTypeTransform];
  mutation->_transform = transform;
  return mutation;
}

+ (instancetype)mutationWithBackdropFilterRect:(CGRect)rect
                                    blurSigmaX:(double)blurSigmaX
                                    blurSigmaY:(double)blurSigmaY {
  FlutterPlatformViewMutationInfo* mutation =
      [[self alloc] initWithType:FlutterPlatformViewMutationInfoTypeBackdropFilter];
  mutation->_rect = rect;
  mutation->_blurSigmaX = blurSigmaX;
  mutation->_blurSigmaY = blurSigmaY;
  return mutation;
}

+ (instancetype)mutationWithBackdropClipRect:(CGRect)rect {
  FlutterPlatformViewMutationInfo* mutation =
      [[self alloc] initWithType:FlutterPlatformViewMutationInfoTypeBackdropClipRect];
  mutation->_rect = rect;
  return mutation;
}

+ (instancetype)mutationWithBackdropClipRoundedRect:(CGRect)rect
                                              radii:(FlutterPlatformViewCornerRadii)radii {
  FlutterPlatformViewMutationInfo* mutation =
      [[self alloc] initWithType:FlutterPlatformViewMutationInfoTypeBackdropClipRoundedRect];
  mutation->_rect = rect;
  mutation->_cornerRadii = radii;
  return mutation;
}

+ (instancetype)mutationWithBackdropClipRoundedSuperellipse:(CGRect)rect
                                                      radii:(FlutterPlatformViewCornerRadii)radii {
  FlutterPlatformViewMutationInfo* mutation = [[self alloc]
      initWithType:FlutterPlatformViewMutationInfoTypeBackdropClipRoundedSuperellipse];
  mutation->_rect = rect;
  mutation->_cornerRadii = radii;
  return mutation;
}

+ (instancetype)mutationWithBackdropClipPath:(CGPathRef)path {
  FlutterPlatformViewMutationInfo* mutation =
      [[self alloc] initWithType:FlutterPlatformViewMutationInfoTypeBackdropClipPath];
  mutation->_path = CGPathRetain(path);
  return mutation;
}

- (BOOL)isEqual:(id)object {
  if (self == object) {
    return YES;
  }
  if (![object isKindOfClass:[FlutterPlatformViewMutationInfo class]]) {
    return NO;
  }
  FlutterPlatformViewMutationInfo* other = object;
  if (_type != other->_type || _opacity != other->_opacity ||
      !CGRectEqualToRect(_rect, other->_rect) ||
      !CornerRadiiEqual(_cornerRadii, other->_cornerRadii) ||
      !CATransform3DEqualToTransform(_transform, other->_transform) ||
      _blurSigmaX != other->_blurSigmaX || _blurSigmaY != other->_blurSigmaY) {
    return NO;
  }
  if (_path == NULL || other->_path == NULL) {
    return _path == other->_path;
  }
  return CGPathEqualToPath(_path, other->_path);
}

- (NSUInteger)hash {
  return @(_type).hash ^ @(_opacity).hash ^ @(_transform.m41).hash ^ @(_blurSigmaX).hash;
}

@end

@implementation FlutterPlatformViewLayer

- (instancetype)initWithViewId:(int64_t)viewId
                  boundingRect:(CGRect)boundingRect
                          size:(CGSize)size
                     mutations:(NSArray<FlutterPlatformViewMutationInfo*>*)mutations {
  if (self = [super init]) {
    _viewId = viewId;
    _boundingRect = boundingRect;
    _size = size;
    _mutations = [mutations copy];
  }
  return self;
}

- (BOOL)isEqual:(id)object {
  if (self == object) {
    return YES;
  }
  if (![object isKindOfClass:[FlutterPlatformViewLayer class]]) {
    return NO;
  }
  FlutterPlatformViewLayer* other = object;
  return _viewId == other->_viewId && CGRectEqualToRect(_boundingRect, other->_boundingRect) &&
         CGSizeEqualToSize(_size, other->_size) && [_mutations isEqualToArray:other->_mutations];
}

- (NSUInteger)hash {
  return @(_viewId).hash ^ @(_size.width).hash ^ @(_size.height).hash ^ _mutations.count;
}

@end
