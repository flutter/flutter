// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterPlatformViewMutator.h"

#include "flutter/fml/logging.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterPlatformViewLayer.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterPlatformViews_Internal.h"

static constexpr NSUInteger kFlutterClippingMaskViewPoolCapacity = 5;

// Reset the anchor of `layer` to match the transform operation from flow.
//
// The position of the `layer` should be unchanged after resetting the anchor.
static void ResetAnchor(CALayer* layer) {
  // Flow uses (0, 0) to apply transform matrix so we need to match that in Quartz.
  layer.anchorPoint = CGPointZero;
  layer.position = CGPointZero;
}

@interface FlutterPlatformViewMutator ()

@property(nonatomic, readonly) FlutterClippingMaskViewPool* maskViewPool;

/// Whether blurred backdrop filters can be applied.
///
/// Defaults to YES, but becomes NO if blurred backdrop filters cannot be applied.
@property(nonatomic, assign) BOOL canApplyBlurBackdrop;

- (void)clipViewSetMaskView:(UIView*)clipView
                flutterView:(UIView*)flutterView
           devicePixelRatio:(CGFloat)devicePixelRatio;

// Applies the mutations to the UIView chain that was constructed by
// `ReconstructClipViewsChain`
//
// Clips are applied to the `embeddedView`'s super view(|ChildClippingView|) using a
// |FlutterClippingMaskView|. Transforms are applied to `embeddedView`
//
// This method is only called when the `embeddedView` needs to be re-composited at the current
// frame. See: `-[FlutterPlatformViewsController presentFrame:]` for details.
//
// This method divides by `devicePixelRatio` to convert the transforms and the backdrop filter rect
// from physical pixels to points.
- (void)applyMutations:(NSArray<FlutterPlatformViewMutationInfo*>*)mutations
          embeddedView:(UIView*)embeddedView
           flutterView:(UIView*)flutterView
      devicePixelRatio:(CGFloat)devicePixelRatio;

@end

@implementation FlutterPlatformViewMutator

- (instancetype)init {
  if (self = [super init]) {
    _maskViewPool =
        [[FlutterClippingMaskViewPool alloc] initWithCapacity:kFlutterClippingMaskViewPoolCapacity];
    _canApplyBlurBackdrop = YES;
  }
  return self;
}

- (void)clipViewSetMaskView:(UIView*)clipView
                flutterView:(UIView*)flutterView
           devicePixelRatio:(CGFloat)devicePixelRatio {
  FML_DCHECK([[NSThread currentThread] isMainThread]);
  if (clipView.maskView) {
    return;
  }
  CGRect frame =
      CGRectMake(-clipView.frame.origin.x, -clipView.frame.origin.y,
                 CGRectGetWidth(flutterView.bounds), CGRectGetHeight(flutterView.bounds));
  clipView.maskView = [self.maskViewPool getMaskViewWithFrame:frame
                                             devicePixelRatio:devicePixelRatio];
}

- (void)applyMutations:(NSArray<FlutterPlatformViewMutationInfo*>*)mutations
          embeddedView:(UIView*)embeddedView
           flutterView:(UIView*)flutterView
      devicePixelRatio:(CGFloat)devicePixelRatio {
  if (flutterView == nil) {
    return;
  }

  ResetAnchor(embeddedView.layer);
  ChildClippingView* clipView = (ChildClippingView*)embeddedView.superview;

  CATransform3D transformMatrix = CATransform3DIdentity;
  NSMutableArray* blurFilters = [[NSMutableArray alloc] init];
  NSMutableArray<PendingRRectClip*>* pendingClipRRects = [[NSMutableArray alloc] init];

  FML_DCHECK(!clipView.maskView ||
             [clipView.maskView isKindOfClass:[FlutterClippingMaskView class]]);
  if (clipView.maskView) {
    [self.maskViewPool insertViewToPoolIfNeeded:(FlutterClippingMaskView*)(clipView.maskView)];
    clipView.maskView = nil;
  }
  for (FlutterPlatformViewMutationInfo* mutation in mutations) {
    switch (mutation.type) {
      case FlutterPlatformViewMutationInfoTypeTransform: {
        transformMatrix = CATransform3DConcat(mutation.transform, transformMatrix);
        break;
      }
      case FlutterPlatformViewMutationInfoTypeClipRect: {
        [self clipViewSetMaskView:clipView
                      flutterView:flutterView
                 devicePixelRatio:devicePixelRatio];
        [(FlutterClippingMaskView*)clipView.maskView clipRect:mutation.rect matrix:transformMatrix];
        break;
      }
      case FlutterPlatformViewMutationInfoTypeClipRoundedRect:
      case FlutterPlatformViewMutationInfoTypeClipRoundedSuperellipse: {
        [self clipViewSetMaskView:clipView
                      flutterView:flutterView
                 devicePixelRatio:devicePixelRatio];
        [(FlutterClippingMaskView*)clipView.maskView clipRRect:mutation.rect
                                                         radii:mutation.cornerRadii
                                                        matrix:transformMatrix];
        break;
      }
      case FlutterPlatformViewMutationInfoTypeClipPath: {
        [self clipViewSetMaskView:clipView
                      flutterView:flutterView
                 devicePixelRatio:devicePixelRatio];
        [(FlutterClippingMaskView*)clipView.maskView clipPath:mutation.path matrix:transformMatrix];
        break;
      }
      case FlutterPlatformViewMutationInfoTypeOpacity:
        embeddedView.alpha = mutation.opacity * embeddedView.alpha;
        break;
      case FlutterPlatformViewMutationInfoTypeBackdropFilter: {
        if (!self.canApplyBlurBackdrop) {
          break;
        }
        CGRect filterRect = mutation.rect;
        // `filterRect` is in global coordinates. We need to convert to local space.
        filterRect = CGRectApplyAffineTransform(
            filterRect, CGAffineTransformMakeScale(1 / devicePixelRatio, 1 / devicePixelRatio));
        // `filterRect` reprents the rect that should be filtered inside the `flutterView`.
        // The `PlatformViewFilter` needs the frame inside the `clipView` that needs to be
        // filtered.
        if (CGRectIsNull(CGRectIntersection(filterRect, clipView.frame))) {
          break;
        }
        CGRect intersection = CGRectIntersection(filterRect, clipView.frame);
        CGRect frameInClipView = [flutterView convertRect:intersection toView:clipView];
        // sigma_x is arbitrarily chosen as the radius value because Quartz sets
        // sigma_x and sigma_y equal to each other. DlBlurImageFilter's Tile Mode
        // is not supported in Quartz's gaussianBlur CAFilter, so it is not used
        // to blur the PlatformView.
        CGFloat blurRadius = mutation.blurSigmaX;
        UIVisualEffectView* visualEffectView = [[UIVisualEffectView alloc]
            initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleLight]];
        // The visual effect shouldn't swallow touches.
        // See: https://github.com/flutter/flutter/issues/191203
        visualEffectView.userInteractionEnabled = NO;

        // TODO(https://github.com/flutter/flutter/issues/179126)
        CGFloat cornerRadius = 0.0;
        BOOL isRoundedSuperellipse = NO;
        // If there's multiple clips, this uses the innermost to decide if its
        // rse or not. The assumption being the innermost will be the tightest
        if ([pendingClipRRects count] > 0) {
          cornerRadius = pendingClipRRects.lastObject.topLeftRadius;
          isRoundedSuperellipse = pendingClipRRects.lastObject.isRoundedSuperellipse;
          [pendingClipRRects removeAllObjects];
        }
        visualEffectView.layer.cornerRadius = cornerRadius;
        visualEffectView.layer.cornerCurve =
            isRoundedSuperellipse ? kCACornerCurveContinuous : kCACornerCurveCircular;
        visualEffectView.clipsToBounds = YES;

        PlatformViewFilter* filter = [[PlatformViewFilter alloc] initWithFrame:frameInClipView
                                                                    blurRadius:blurRadius
                                                                  cornerRadius:cornerRadius
                                                         isRoundedSuperellipse:isRoundedSuperellipse
                                                              visualEffectView:visualEffectView];
        if (!filter) {
          self.canApplyBlurBackdrop = NO;
        } else {
          [blurFilters addObject:filter];
        }
        break;
      }
      case FlutterPlatformViewMutationInfoTypeBackdropClipRect: {
        // The frame already handles cropping into the rect so this can
        // no-op
        break;
      }
      case FlutterPlatformViewMutationInfoTypeBackdropClipRoundedRect:
      case FlutterPlatformViewMutationInfoTypeBackdropClipRoundedSuperellipse: {
        PendingRRectClip* clip = [[PendingRRectClip alloc] init];
        FlutterPlatformViewCornerRadii radii = mutation.cornerRadii;
        clip.topLeftRadius = radii.topLeft.width;
        clip.topRightRadius = radii.topRight.width;
        clip.bottomLeftRadius = radii.bottomLeft.width;
        clip.bottomRightRadius = radii.bottomRight.width;
        clip.isRoundedSuperellipse =
            mutation.type == FlutterPlatformViewMutationInfoTypeBackdropClipRoundedSuperellipse;
        [pendingClipRRects addObject:clip];
        break;
      }
      case FlutterPlatformViewMutationInfoTypeBackdropClipPath: {
        // TODO(https://github.com/flutter/flutter/issues/179127)
        break;
      }
    }
  }

  if (self.canApplyBlurBackdrop) {
    [clipView applyBlurBackdropFilters:blurFilters];
  }

  // The UIKit frame is set based on the logical resolution (points) instead of physical.
  // (https://developer.apple.com/library/archive/documentation/DeviceInformation/Reference/iOSDeviceCompatibility/Displays/Displays.html).
  // However, flow is based on the physical resolution. For example, 1000 pixels in flow equals
  // 500 points in UIKit for devices that has screenScale of 2. We need to scale the transformMatrix
  // down to the logical resoltion before applying it to the layer of PlatformView.
  CGFloat pointScale = 1.0 / devicePixelRatio;
  transformMatrix =
      CATransform3DConcat(transformMatrix, CATransform3DMakeScale(pointScale, pointScale, 1));

  // Reverse the offset of the clipView.
  // The clipView's frame includes the final translate of the final transform matrix.
  // Thus, this translate needs to be reversed so the platform view can layout at the correct
  // offset.
  //
  // Note that the transforms are not applied to the clipping paths because clipping paths happen on
  // the mask view, whose origin is always (0,0) to the `flutterView`.
  CGPoint origin = clipView.frame.origin;
  transformMatrix =
      CATransform3DConcat(transformMatrix, CATransform3DMakeTranslation(-origin.x, -origin.y, 0));

  embeddedView.layer.transform = transformMatrix;
}

- (void)applyLayer:(FlutterPlatformViewLayer*)layer
      toPlatformView:(FlutterPlatformViewInfo*)platformView
         flutterView:(UIView*)flutterView
    devicePixelRatio:(CGFloat)devicePixelRatio {
  // TODO(https://github.com/flutter/flutter/issues/109700)
  CGRect frame =
      CGRectMake(0, 0, layer.size.width / devicePixelRatio, layer.size.height / devicePixelRatio);
  FlutterTouchInterceptingView* touchInterceptor = platformView.touchInterceptor;
  touchInterceptor.layer.transform = CATransform3DIdentity;
  touchInterceptor.frame = frame;
  touchInterceptor.alpha = 1;

  UIView* clippingView = platformView.rootView;
  // The frame of the clipping view should be the final bounding rect.
  // Because the translate matrix in the Mutator Stack also includes the offset,
  // when we apply the transforms matrix in
  // |applyMutations:embeddedView:flutterView:devicePixelRatio:|, we need to remember to do a
  // reverse translate.
  CGRect rect = layer.boundingRect;
  clippingView.frame =
      CGRectMake(rect.origin.x / devicePixelRatio, rect.origin.y / devicePixelRatio,
                 rect.size.width / devicePixelRatio, rect.size.height / devicePixelRatio);
  [self applyMutations:layer.mutations
          embeddedView:touchInterceptor
           flutterView:flutterView
      devicePixelRatio:devicePixelRatio];
}

@end
