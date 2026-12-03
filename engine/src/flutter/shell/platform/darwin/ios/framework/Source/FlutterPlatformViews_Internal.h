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

@class FlutterPlatformViewsController;

NS_ASSUME_NONNULL_BEGIN

// A UIView that acts as a clipping mask for the |ChildClippingView|.
//
// On the [UIView drawRect:] method, this view performs a series of clipping operations and sets the
// alpha channel to the final resulting area to be 1; it also sets the "clipped out" area's alpha
// channel to be 0.
//
// When a UIView sets a |FlutterClippingMaskView| as its `maskView`, the alpha channel of the UIView
// is replaced with the alpha channel of the |FlutterClippingMaskView|.
@interface FlutterClippingMaskView : UIView

- (instancetype)initWithFrame:(CGRect)frame devicePixelRatio:(CGFloat)devicePixelRatio;

- (void)reset;

// Adds a clip rect operation to the queue.
//
// The `clipRect` is transformed with the `matrix` before adding to the queue.
- (void)clipRect:(CGRect)clipRect matrix:(CATransform3D)matrix;

// Adds a clip rrect operation to the queue.
//
// The rounded rect described by `clipRect` and `radii` is transformed with the `matrix` before
// adding to the queue.
- (void)clipRRect:(CGRect)clipRect
            radii:(FlutterPlatformViewCornerRadii)radii
           matrix:(CATransform3D)matrix;

// Adds a clip path operation to the queue.
//
// The `path` is transformed with the `matrix` before adding to the queue.
- (void)clipPath:(CGPathRef)path matrix:(CATransform3D)matrix;

@end

// A pool that provides |FlutterClippingMaskView|s.
//
// The pool has a capacity that can be set in the initializer.
// When requesting a FlutterClippingMaskView, the pool will first try to reuse an available maskView
// in the pool. If there are none available, a new FlutterClippingMaskView is constructed. If the
// capacity is reached, the newly constructed FlutterClippingMaskView is not added to the pool.
//
// Call |insertViewToPoolIfNeeded:| to return a maskView to the pool.
@interface FlutterClippingMaskViewPool : NSObject

// Initialize the pool with `capacity`. When the `capacity` is reached, a FlutterClippingMaskView is
// constructed when requested, and it is not added to the pool.
- (instancetype)initWithCapacity:(NSInteger)capacity;

// Reuse a maskView from the pool, or allocate a new one.
//
// `devicePixelRatio` is the number of physical pixels per point that the mask view converts its
// clips with.
- (FlutterClippingMaskView*)getMaskViewWithFrame:(CGRect)frame
                                devicePixelRatio:(CGFloat)devicePixelRatio;

// Insert the `maskView` into the pool.
- (void)insertViewToPoolIfNeeded:(FlutterClippingMaskView*)maskView;

@end

// An object represents a blur filter.
//
// This object produces a `backdropFilterView`.
// To blur a View, add `backdropFilterView` as a subView of the View.
@interface PlatformViewFilter : NSObject

// Determines the rect of the blur effect in the coordinate system of `backdropFilterView`'s
// parentView.
@property(nonatomic, readonly) CGRect frame;

// Determines the blur intensity.
//
// It is set as the value of `inputRadius` of the `gaussianFilter` that is internally used.
@property(nonatomic, readonly) CGFloat blurRadius;

// This is the view to use to blur the PlatformView.
//
// It is a modified version of UIKit's `UIVisualEffectView`.
// The inputRadius can be customized and it doesn't add any color saturation to the blurred view.
@property(nonatomic, readonly) UIVisualEffectView* backdropFilterView;

// Determines the corner radius of the backdrop filter view.
@property(nonatomic, readonly) CGFloat cornerRadius;

// Whether the clip shape is a rounded superellipse (continuous corner curve).
@property(nonatomic, readonly) BOOL isRoundedSuperellipse;

// For testing only.
+ (void)resetPreparation;

- (instancetype)init NS_UNAVAILABLE;

// Initialize the filter object.
//
// The `frame` determines the rect of the blur effect in the coordinate system of
// `backdropFilterView`'s parentView. The `blurRadius` determines the blur intensity. It is set as
// the value of `inputRadius` of the `gaussianFilter` that is internally used. The
// `UIVisualEffectView` is the view that is used to add the blur effects. It is modified to become
// `backdropFilterView`, which better supports the need of Flutter.
//
// Note: if the implementation of UIVisualEffectView changes in a way that affects the
// implementation in `PlatformViewFilter`, this method will return nil.
- (nullable instancetype)initWithFrame:(CGRect)frame
                            blurRadius:(CGFloat)blurRadius
                          cornerRadius:(CGFloat)cornerRadius
                 isRoundedSuperellipse:(BOOL)isRoundedSuperellipse
                      visualEffectView:(UIVisualEffectView*)visualEffectView
    NS_DESIGNATED_INITIALIZER;

@end

// The parent view handles clipping to its subViews.
@interface ChildClippingView : UIView

// Applies blur backdrop filters to the ChildClippingView with blur values from
// filters.
- (void)applyBlurBackdropFilters:(NSArray<PlatformViewFilter*>*)filters;

// For testing only.
- (NSMutableArray*)backdropFilterSubviews;
@end

// A UIView that is used as the parent for embedded UIViews.
//
// This view has 2 roles:
// 1. Delay or prevent touch events from arriving the embedded view.
// 2. Dispatching all events that are hittested to the embedded view to the FlutterView.
@interface FlutterTouchInterceptingView : UIView
- (instancetype)initWithEmbeddedView:(UIView*)embeddedView
             platformViewsController:(FlutterPlatformViewsController*)platformViewsController
    gestureRecognizersBlockingPolicy:
        (FlutterPlatformViewGestureRecognizersBlockingPolicy)blockingPolicy;

// Stop delaying any active touch sequence (and let it arrive the embedded view).
- (void)releaseGesture;

// Prevent the touch sequence from ever arriving to the embedded view.
- (void)blockGesture;

// Get embedded view
- (nullable UIView*)embeddedView;

// Sets flutterAccessibilityContainer as this view's accessibilityContainer.
@property(nonatomic, retain, nullable) id flutterAccessibilityContainer;
@property(nonatomic, readonly) FlutterPlatformViewGestureRecognizersBlockingPolicy blockingPolicy;
@end

/// The views that make up an embedded platform view. These consist of the plugin-provided view,
/// the touch interceptor wrapper view, and the clipping view at the root of the hierarchy.
///
/// Instances must only be accessed on the platform thread.
@interface FlutterPlatformViewInfo : NSObject

- (instancetype)init NS_UNAVAILABLE;
- (instancetype)initWithView:(NSObject<FlutterPlatformView>*)view
            touchInterceptor:(FlutterTouchInterceptingView*)touchInterceptor
                    rootView:(UIView*)rootView NS_DESIGNATED_INITIALIZER;

@property(nonatomic, readonly) NSObject<FlutterPlatformView>* view;
@property(nonatomic, readonly) FlutterTouchInterceptingView* touchInterceptor;
@property(nonatomic, readonly) UIView* rootView;

/// The layer that this platform view was last composited with.
///
/// `FlutterPlatformViewsController` composites the platform view in `presentFrame:` only if its
/// layer in the frame differs from this one.
///
/// This value is nil for a new platform view. The controller also sets it to nil in the following
/// cases, so that the platform view is composited in the next frame that includes it:
/// * when the platform view is removed from the Flutter view
/// * when the Flutter view changes
@property(nonatomic, strong, nullable) FlutterPlatformViewLayer* lastCompositedLayer;

@end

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

@interface UIView (FirstResponder)
// Returns YES if a view or any of its descendant view is the first responder. Returns NO otherwise.
@property(nonatomic, readonly) BOOL flt_hasFirstResponderInViewHierarchySubtree;
@end

// This recognizer delays touch events from being dispatched to the responder chain until it failed
// recognizing a gesture.
//
// We only fail this recognizer when asked to do so by the Flutter framework (which does so by
// invoking an acceptGesture method on the platform_views channel). And this is how we allow the
// Flutter framework to delay or prevent the embedded view from getting a touch sequence.
@interface FlutterDelayingGestureRecognizer : UIGestureRecognizer <UIGestureRecognizerDelegate>

// Indicates that if the `FlutterDelayingGestureRecognizer`'s state should be set to
// `UIGestureRecognizerStateEnded` during next `touchesEnded` call.
@property(nonatomic) BOOL shouldEndInNextTouchesEnded;

// Indicates that the `FlutterDelayingGestureRecognizer`'s `touchesEnded` has been invoked without
// setting the state to `UIGestureRecognizerStateEnded`.
@property(nonatomic) BOOL touchedEndedWithoutBlocking;

@property(nonatomic) UIGestureRecognizer* forwardingRecognizer;

- (instancetype)initWithTarget:(id)target
                        action:(nullable SEL)action
          forwardingRecognizer:(UIGestureRecognizer*)forwardingRecognizer;
@end

// While the FlutterDelayingGestureRecognizer is preventing touches from hitting the responder chain
// the touch events are not arriving to the FlutterView (and thus not arriving to the Flutter
// framework). We use this gesture recognizer to dispatch the events directly to the FlutterView
// while during this phase.
//
// If the Flutter framework decides to dispatch events to the embedded view, we fail the
// FlutterDelayingGestureRecognizer which sends the events up the responder chain. But since the
// events are handled by the embedded view they are not delivered to the Flutter framework in this
// phase as well. So during this phase as well the ForwardingGestureRecognizer dispatched the events
// directly to the FlutterView.
@interface ForwardingGestureRecognizer : UIGestureRecognizer <UIGestureRecognizerDelegate>
- (instancetype)initWithTarget:(id)target
       platformViewsController:(nullable FlutterPlatformViewsController*)platformViewsController;
- (ForwardingGestureRecognizer*)recreateRecognizerWithTarget:(id)target;
@end

NS_ASSUME_NONNULL_END

#endif  // FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_FLUTTERPLATFORMVIEWS_INTERNAL_H_
