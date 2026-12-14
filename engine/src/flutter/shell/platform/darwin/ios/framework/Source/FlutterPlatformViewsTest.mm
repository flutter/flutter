// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "display_list/geometry/dl_geometry_types.h"
#import "flutter/shell/platform/darwin/ios/framework/Headers/FlutterPlatformViews.h"

#import <OCMock/OCMock.h>
#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#import <XCTest/XCTest.h>

#include <memory>

#include "flutter/common/constants.h"
#include "flutter/display_list/effects/dl_image_filters.h"
#include "flutter/fml/thread.h"
#import "flutter/shell/platform/darwin/common/framework/Headers/FlutterMacros.h"
#import "flutter/shell/platform/darwin/ios/InternalFlutterSwift/InternalFlutterSwift.h"
#import "flutter/shell/platform/darwin/ios/framework/Headers/FlutterViewController.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterEngine+Test.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterPlatformViewsTestHelper.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterPlatformViews_Internal.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterView.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterViewController_Internal.h"
#import "flutter/shell/platform/darwin/ios/ios_external_view_embedder.h"
#import "flutter/shell/platform/darwin/ios/ios_surface.h"
#import "flutter/shell/platform/darwin/ios/platform_view_layer_conversion.h"

FLUTTER_ASSERT_ARC

@class FlutterPlatformViewsTestMockPlatformView;
__weak static UIView* gMockPlatformView = nil;
const float kFloatCompareEpsilon = 0.001;

@interface FlutterPlatformViewsTestMockPlatformView : UIView
@end
@implementation FlutterPlatformViewsTestMockPlatformView

- (instancetype)init {
  self = [super init];
  if (self) {
    gMockPlatformView = self;
  }
  return self;
}

- (void)dealloc {
  gMockPlatformView = nil;
}

@end

// A mock recognizer without "TouchEventsGestureRecognizer" suffix in class name.
// This is to verify a fix to a bug on iOS 26 where web view link is not tappable.
// We reset the web view's WKTouchEventsGestureRecognizer in a bad state
// by disabling and re-enabling it.
// See: https://github.com/flutter/flutter/issues/175099.
@interface MockGestureRecognizer : UIGestureRecognizer
@property(nonatomic, strong) NSMutableArray<NSNumber*>* toggleHistory;
@end

@implementation MockGestureRecognizer
- (instancetype)init {
  self = [super init];
  if (self) {
    _toggleHistory = [NSMutableArray array];
  }
  return self;
}
- (void)setEnabled:(BOOL)enabled {
  [super setEnabled:enabled];
  [self.toggleHistory addObject:@(enabled)];
}
@end

// A mock recognizer with "TouchEventsGestureRecognizer" suffix in class name.
@interface MockTouchEventsGestureRecognizer : MockGestureRecognizer
@end

@implementation MockTouchEventsGestureRecognizer
@end

@interface FlutterPlatformViewsTestMockFlutterPlatformView : NSObject <FlutterPlatformView>
@property(nonatomic, strong) UIView* view;
@property(nonatomic, assign) BOOL viewCreated;
@end

@implementation FlutterPlatformViewsTestMockFlutterPlatformView

- (instancetype)init {
  if (self = [super init]) {
    _view = [[FlutterPlatformViewsTestMockPlatformView alloc] init];
    _viewCreated = NO;
  }
  return self;
}

- (UIView*)view {
  [self checkViewCreatedOnce];
  return _view;
}

- (void)checkViewCreatedOnce {
  if (self.viewCreated) {
    abort();
  }
  self.viewCreated = YES;
}

- (void)dealloc {
  gMockPlatformView = nil;
}
@end

@interface FlutterPlatformViewsTestMockFlutterPlatformFactory
    : NSObject <FlutterPlatformViewFactory>
@end

@implementation FlutterPlatformViewsTestMockFlutterPlatformFactory
- (NSObject<FlutterPlatformView>*)createWithFrame:(CGRect)frame
                                   viewIdentifier:(int64_t)viewId
                                        arguments:(id _Nullable)args {
  return [[FlutterPlatformViewsTestMockFlutterPlatformView alloc] init];
}

@end

@interface FlutterPlatformViewsTestMockWebView : NSObject <FlutterPlatformView>
@property(nonatomic, strong) UIView* view;
@property(nonatomic, assign) BOOL viewCreated;
@end

@implementation FlutterPlatformViewsTestMockWebView
- (instancetype)init {
  if (self = [super init]) {
    _view = [[WKWebView alloc] init];
    gMockPlatformView = _view;
    _viewCreated = NO;
  }
  return self;
}

- (UIView*)view {
  [self checkViewCreatedOnce];
  return _view;
}

- (void)checkViewCreatedOnce {
  if (self.viewCreated) {
    abort();
  }
  self.viewCreated = YES;
}

- (void)dealloc {
  gMockPlatformView = nil;
}
@end

@interface FlutterPlatformViewsTestMockWebViewFactory : NSObject <FlutterPlatformViewFactory>
@end

@implementation FlutterPlatformViewsTestMockWebViewFactory
- (NSObject<FlutterPlatformView>*)createWithFrame:(CGRect)frame
                                   viewIdentifier:(int64_t)viewId
                                        arguments:(id _Nullable)args {
  return [[FlutterPlatformViewsTestMockWebView alloc] init];
}
@end

@interface FlutterPlatformViewsTestNilFlutterPlatformFactory : NSObject <FlutterPlatformViewFactory>
@end

@implementation FlutterPlatformViewsTestNilFlutterPlatformFactory
- (NSObject<FlutterPlatformView>*)createWithFrame:(CGRect)frame
                                   viewIdentifier:(int64_t)viewId
                                        arguments:(id _Nullable)args {
  return nil;
}

@end

// A factory that decodes creation params with the standard message codec, and records them.
@interface FlutterPlatformViewsTestCodecFlutterPlatformFactory
    : NSObject <FlutterPlatformViewFactory>
@property(nonatomic, strong) id lastCreationParams;
@end

@implementation FlutterPlatformViewsTestCodecFlutterPlatformFactory
- (NSObject<FlutterPlatformView>*)createWithFrame:(CGRect)frame
                                   viewIdentifier:(int64_t)viewId
                                        arguments:(id _Nullable)args {
  self.lastCreationParams = args;
  return [[FlutterPlatformViewsTestMockFlutterPlatformView alloc] init];
}

- (NSObject<FlutterMessageCodec>*)createArgsCodec {
  return [FlutterStandardMessageCodec sharedInstance];
}
@end

// A platform view whose `view` is nil, which plugins aren't supposed to return.
@interface FlutterPlatformViewsTestNilViewFlutterPlatformView : NSObject <FlutterPlatformView>
@end

@implementation FlutterPlatformViewsTestNilViewFlutterPlatformView
- (UIView*)view {
  return nil;
}
@end

@interface FlutterPlatformViewsTestNilViewFlutterPlatformFactory
    : NSObject <FlutterPlatformViewFactory>
@end

@implementation FlutterPlatformViewsTestNilViewFlutterPlatformFactory
- (NSObject<FlutterPlatformView>*)createWithFrame:(CGRect)frame
                                   viewIdentifier:(int64_t)viewId
                                        arguments:(id _Nullable)args {
  return [[FlutterPlatformViewsTestNilViewFlutterPlatformView alloc] init];
}
@end

@interface FlutterPlatformViewsTestMockWrapperWebView : NSObject <FlutterPlatformView>
@property(nonatomic, strong) UIView* view;
@property(nonatomic, assign) BOOL viewCreated;
@end

@implementation FlutterPlatformViewsTestMockWrapperWebView
- (instancetype)init {
  if (self = [super init]) {
    _view = [[UIView alloc] init];
    [_view addSubview:[[WKWebView alloc] init]];
    gMockPlatformView = _view;
    _viewCreated = NO;
  }
  return self;
}

- (UIView*)view {
  [self checkViewCreatedOnce];
  return _view;
}

- (void)checkViewCreatedOnce {
  if (self.viewCreated) {
    abort();
  }
  self.viewCreated = YES;
}

- (void)dealloc {
  gMockPlatformView = nil;
}
@end

@interface FlutterPlatformViewsTestMockWrapperWebViewFactory : NSObject <FlutterPlatformViewFactory>
@end

@implementation FlutterPlatformViewsTestMockWrapperWebViewFactory
- (NSObject<FlutterPlatformView>*)createWithFrame:(CGRect)frame
                                   viewIdentifier:(int64_t)viewId
                                        arguments:(id _Nullable)args {
  return [[FlutterPlatformViewsTestMockWrapperWebView alloc] init];
}
@end

@interface FlutterPlatformViewsTestMockNestedWrapperWebView : NSObject <FlutterPlatformView>
@property(nonatomic, strong) UIView* view;
@property(nonatomic, assign) BOOL viewCreated;
@end

@implementation FlutterPlatformViewsTestMockNestedWrapperWebView
- (instancetype)init {
  if (self = [super init]) {
    _view = [[UIView alloc] init];
    UIView* childView = [[UIView alloc] init];
    [_view addSubview:childView];
    [childView addSubview:[[WKWebView alloc] init]];
    gMockPlatformView = _view;
    _viewCreated = NO;
  }
  return self;
}

- (UIView*)view {
  [self checkViewCreatedOnce];
  return _view;
}

- (void)checkViewCreatedOnce {
  if (self.viewCreated) {
    abort();
  }
  self.viewCreated = YES;
}
@end

@interface FlutterPlatformViewsTestMockNestedWrapperWebViewFactory
    : NSObject <FlutterPlatformViewFactory>
@end

@implementation FlutterPlatformViewsTestMockNestedWrapperWebViewFactory
- (NSObject<FlutterPlatformView>*)createWithFrame:(CGRect)frame
                                   viewIdentifier:(int64_t)viewId
                                        arguments:(id _Nullable)args {
  return [[FlutterPlatformViewsTestMockNestedWrapperWebView alloc] init];
}
@end

namespace flutter {
namespace {
BOOL BlurRadiusEqualToBlurRadius(CGFloat radius1, CGFloat radius2) {
  const CGFloat epsilon = 0.01;
  return std::abs(radius1 - radius2) < epsilon;
}

}  // namespace
}  // namespace flutter

@interface FlutterPlatformViewsTest : XCTestCase
@end

@implementation FlutterPlatformViewsTest

namespace {
using namespace flutter::testing;
}  // namespace

// Composites the platform view with `viewId` from the layer that `params` converts to.
static void CompositeView(FlutterPlatformViewsController* controller,
                          int64_t viewId,
                          const flutter::EmbeddedViewParams& params) {
  CGFloat screenScale = [UIScreen mainScreen].scale;
  FlutterPlatformViewLayer* layer =
      flutter::GetPlatformViewLayerFromEmbeddedViewParams(viewId, params, screenScale);
  [controller compositeLayer:layer devicePixelRatio:screenScale];
}

// Walks up the superview chain from the given view and returns the first
// FlutterTouchInterceptingView found, or nil if none exists.
static FlutterTouchInterceptingView* FindTouchInterceptingView(UIView* view) {
  while (view != nil && ![view isKindOfClass:[FlutterTouchInterceptingView class]]) {
    view = view.superview;
  }
  return (FlutterTouchInterceptingView*)view;
}

// Returns the first ForwardingGestureRecognizer attached to the given view,
// or nil if none exists.
static UIGestureRecognizer* FindForwardingGestureRecognizer(UIView* view) {
  for (UIGestureRecognizer* gestureRecognizer in view.gestureRecognizers) {
    if ([gestureRecognizer isKindOfClass:[ForwardingGestureRecognizer class]]) {
      return gestureRecognizer;
    }
  }
  return nil;
}

// Verifies that a create call whose viewType is not a string returns an error rather than raising.
// An omitted argument arrives as nil and an explicit Dart null as NSNull, and neither can be
// converted to the view type the factory lookup needs.
- (void)testCreateWithInvalidViewTypeReturnsError {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);

  NSArray<NSDictionary*>* invalidArguments = @[
    @{@"id" : @2},                               // 'viewType' omitted.
    @{@"id" : @2, @"viewType" : [NSNull null]},  // 'viewType' explicitly null in Dart.
    @{@"id" : @2, @"viewType" : @7},             // 'viewType' not a string.
  ];

  for (NSDictionary* arguments in invalidArguments) {
    __block BOOL errored = NO;
    FlutterResult result = ^(id result) {
      if ([result isKindOfClass:[FlutterError class]]) {
        errored = YES;
      }
    };
    [flutterPlatformViewsController
        onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create" arguments:arguments]
              result:result];
    XCTAssertTrue(errored, @"arguments: %@", arguments);
  }
}

- (void)testFlutterViewOnlyCreateOnceInOneFrame {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  std::unique_ptr<flutter::ExternalViewEmbedder> embedder =
      CreateTestExternalViewEmbedder(flutterPlatformViewsController);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];
  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 500, 500)];
  flutterPlatformViewsController.flutterView = flutterView;
  // Create embedded view params
  flutter::MutatorsStack stack;
  // Layer tree always pushes a screen scale factor to the stack
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  flutter::DlMatrix screenScaleMatrix = flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
  stack.PushTransform(screenScaleMatrix);
  // Push a translate matrix
  flutter::DlMatrix translateMatrix = flutter::DlMatrix::MakeTranslation({100, 100});
  stack.PushTransform(translateMatrix);
  flutter::DlMatrix finalMatrix = screenScaleMatrix * translateMatrix;

  auto embeddedViewParams =
      std::make_unique<flutter::EmbeddedViewParams>(finalMatrix, flutter::DlSize(300, 300), stack);

  embedder->PrerollCompositeEmbeddedView(2, std::move(embeddedViewParams));

  XCTAssertNotNil(gMockPlatformView);

  [flutterPlatformViewsController reset];
}

- (void)testCanCreatePlatformViewWithoutFlutterView {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);
}

- (void)testChildClippingViewHitTests {
  ChildClippingView* childClippingView =
      [[ChildClippingView alloc] initWithFrame:CGRectMake(0, 0, 500, 500)];
  UIView* childView = [[UIView alloc] initWithFrame:CGRectMake(100, 100, 100, 100)];
  [childClippingView addSubview:childView];

  XCTAssertFalse([childClippingView pointInside:CGPointMake(50, 50) withEvent:nil]);
  XCTAssertFalse([childClippingView pointInside:CGPointMake(99, 100) withEvent:nil]);
  XCTAssertFalse([childClippingView pointInside:CGPointMake(100, 99) withEvent:nil]);
  XCTAssertFalse([childClippingView pointInside:CGPointMake(201, 200) withEvent:nil]);
  XCTAssertFalse([childClippingView pointInside:CGPointMake(200, 201) withEvent:nil]);
  XCTAssertFalse([childClippingView pointInside:CGPointMake(99, 200) withEvent:nil]);
  XCTAssertFalse([childClippingView pointInside:CGPointMake(200, 299) withEvent:nil]);

  XCTAssertTrue([childClippingView pointInside:CGPointMake(150, 150) withEvent:nil]);
  XCTAssertTrue([childClippingView pointInside:CGPointMake(100, 100) withEvent:nil]);
  XCTAssertTrue([childClippingView pointInside:CGPointMake(199, 100) withEvent:nil]);
  XCTAssertTrue([childClippingView pointInside:CGPointMake(100, 199) withEvent:nil]);
  XCTAssertTrue([childClippingView pointInside:CGPointMake(199, 199) withEvent:nil]);

  // The clipping view never takes a touch itself.
  XCTAssertEqual([childClippingView hitTest:CGPointMake(150, 150) withEvent:nil], childView);
  childView.userInteractionEnabled = NO;
  XCTAssertNil([childClippingView hitTest:CGPointMake(150, 150) withEvent:nil]);
}

- (void)testReleasesBackdropFilterSubviewsOnChildClippingViewDealloc {
  __weak NSArray<UIVisualEffectView*>* weakBackdropFilterSubviews = nil;
  __weak UIVisualEffectView* weakVisualEffectView1 = nil;
  __weak UIVisualEffectView* weakVisualEffectView2 = nil;

  @autoreleasepool {
    ChildClippingView* clippingView = [[ChildClippingView alloc] initWithFrame:CGRectZero];
    UIVisualEffectView* visualEffectView1 = [[UIVisualEffectView alloc]
        initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleLight]];
    weakVisualEffectView1 = visualEffectView1;
    PlatformViewFilter* platformViewFilter1 =
        [[PlatformViewFilter alloc] initWithFrame:CGRectMake(0, 0, 10, 10)
                                       blurRadius:5
                                     cornerRadius:0
                            isRoundedSuperellipse:NO
                                 visualEffectView:visualEffectView1];

    [clippingView applyBlurBackdropFilters:@[ platformViewFilter1 ]];

    // Replace the blur filter to validate the original and new UIVisualEffectView are released.
    UIVisualEffectView* visualEffectView2 = [[UIVisualEffectView alloc]
        initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleDark]];
    weakVisualEffectView2 = visualEffectView2;
    PlatformViewFilter* platformViewFilter2 =
        [[PlatformViewFilter alloc] initWithFrame:CGRectMake(0, 0, 10, 10)
                                       blurRadius:5
                                     cornerRadius:0
                            isRoundedSuperellipse:NO
                                 visualEffectView:visualEffectView2];
    [clippingView applyBlurBackdropFilters:@[ platformViewFilter2 ]];

    weakBackdropFilterSubviews = clippingView.backdropFilterSubviews;
    XCTAssertNotNil(weakBackdropFilterSubviews);
    clippingView = nil;
  }
  XCTAssertNil(weakBackdropFilterSubviews);
  XCTAssertNil(weakVisualEffectView1);
  XCTAssertNil(weakVisualEffectView2);
}

- (void)testApplyBackdropFilter {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
  flutterPlatformViewsController.flutterView = flutterView;
  // Create embedded view params
  flutter::MutatorsStack stack;
  // Layer tree always pushes a screen scale factor to the stack
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  flutter::DlMatrix screenScaleMatrix = flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
  stack.PushTransform(screenScaleMatrix);
  // Push a backdrop filter
  auto filter = flutter::DlBlurImageFilter::Make(5, 2, flutter::DlTileMode::kClamp);
  stack.PushBackdropFilter(filter,
                           flutter::DlRect::MakeXYWH(0, 0, screenScale * 10, screenScale * 10));

  flutter::EmbeddedViewParams embeddedViewParams(screenScaleMatrix, flutter::DlSize(10, 10), stack);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  XCTAssertTrue([gMockPlatformView.superview.superview isKindOfClass:[ChildClippingView class]]);
  ChildClippingView* childClippingView = (ChildClippingView*)gMockPlatformView.superview.superview;
  [flutterView addSubview:childClippingView];

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  // childClippingView has visual effect view with the correct configurations.
  NSUInteger numberOfExpectedVisualEffectView = 0;
  for (UIView* subview in childClippingView.subviews) {
    if (![subview isKindOfClass:[UIVisualEffectView class]]) {
      continue;
    }
    XCTAssertLessThan(numberOfExpectedVisualEffectView, 1u);
    if ([self validateOneVisualEffectView:subview
                            expectedFrame:CGRectMake(0, 0, 10, 10)
                              inputRadius:5]) {
      numberOfExpectedVisualEffectView++;
    }
  }
  XCTAssertEqual(numberOfExpectedVisualEffectView, 1u);

  // The visual effect view shouldn't swallow touches.
  // See: https://github.com/flutter/flutter/issues/191203
  FlutterViewController* mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  flutterPlatformViewsController.flutterViewController = mockFlutterViewController;
  XCTAssertNil([childClippingView hitTest:CGPointMake(5, 5) withEvent:nil]);

  OCMStub([mockFlutterViewController platformViewShouldAcceptTouchAtTouchBeganLocation:CGPointZero])
      .ignoringNonObjectArgs()
      .andReturn(YES);
  XCTAssertEqual([childClippingView hitTest:CGPointMake(5, 5) withEvent:nil], gMockPlatformView);
}

- (void)testApplyBackdropFilterWithCorrectFrame {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
  flutterPlatformViewsController.flutterView = flutterView;
  // Create embedded view params
  flutter::MutatorsStack stack;
  // Layer tree always pushes a screen scale factor to the stack
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  flutter::DlMatrix screenScaleMatrix = flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
  stack.PushTransform(screenScaleMatrix);
  // Push a backdrop filter
  auto filter = flutter::DlBlurImageFilter::Make(5, 2, flutter::DlTileMode::kClamp);
  stack.PushBackdropFilter(filter,
                           flutter::DlRect::MakeXYWH(0, 0, screenScale * 8, screenScale * 8));

  flutter::EmbeddedViewParams embeddedViewParams(screenScaleMatrix, flutter::DlSize(5, 10), stack);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  XCTAssertTrue([gMockPlatformView.superview.superview isKindOfClass:[ChildClippingView class]]);
  ChildClippingView* childClippingView = (ChildClippingView*)gMockPlatformView.superview.superview;
  [flutterView addSubview:childClippingView];

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  // childClippingView has visual effect view with the correct configurations.
  NSUInteger numberOfExpectedVisualEffectView = 0;
  for (UIView* subview in childClippingView.subviews) {
    if (![subview isKindOfClass:[UIVisualEffectView class]]) {
      continue;
    }
    XCTAssertLessThan(numberOfExpectedVisualEffectView, 1u);
    if ([self validateOneVisualEffectView:subview
                            expectedFrame:CGRectMake(0, 0, 5, 8)
                              inputRadius:5]) {
      numberOfExpectedVisualEffectView++;
    }
  }
  XCTAssertEqual(numberOfExpectedVisualEffectView, 1u);
}

- (void)testApplyMultipleBackdropFilters {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
  flutterPlatformViewsController.flutterView = flutterView;
  // Create embedded view params
  flutter::MutatorsStack stack;
  // Layer tree always pushes a screen scale factor to the stack
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  flutter::DlMatrix screenScaleMatrix = flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
  stack.PushTransform(screenScaleMatrix);
  // Push backdrop filters
  for (int i = 0; i < 50; i++) {
    auto filter = flutter::DlBlurImageFilter::Make(i, 2, flutter::DlTileMode::kClamp);
    stack.PushBackdropFilter(filter,
                             flutter::DlRect::MakeXYWH(0, 0, screenScale * 10, screenScale * 10));
  }

  flutter::EmbeddedViewParams embeddedViewParams(screenScaleMatrix, flutter::DlSize(20, 20), stack);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  XCTAssertTrue([gMockPlatformView.superview.superview isKindOfClass:ChildClippingView.class]);
  ChildClippingView* childClippingView = (ChildClippingView*)gMockPlatformView.superview.superview;
  [flutterView addSubview:childClippingView];

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  NSUInteger numberOfExpectedVisualEffectView = 0;
  for (UIView* subview in childClippingView.subviews) {
    if (![subview isKindOfClass:[UIVisualEffectView class]]) {
      continue;
    }
    XCTAssertLessThan(numberOfExpectedVisualEffectView, 50u);
    if ([self validateOneVisualEffectView:subview
                            expectedFrame:CGRectMake(0, 0, 10, 10)
                              inputRadius:(CGFloat)numberOfExpectedVisualEffectView]) {
      numberOfExpectedVisualEffectView++;
    }
  }
  XCTAssertEqual(numberOfExpectedVisualEffectView, (NSUInteger)numberOfExpectedVisualEffectView);
}

- (void)testAddBackdropFilters {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
  flutterPlatformViewsController.flutterView = flutterView;
  // Create embedded view params
  flutter::MutatorsStack stack;
  // Layer tree always pushes a screen scale factor to the stack
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  flutter::DlMatrix screenScaleMatrix = flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
  stack.PushTransform(screenScaleMatrix);
  // Push a backdrop filter
  auto filter = flutter::DlBlurImageFilter::Make(5, 2, flutter::DlTileMode::kClamp);
  stack.PushBackdropFilter(filter,
                           flutter::DlRect::MakeXYWH(0, 0, screenScale * 10, screenScale * 10));

  flutter::EmbeddedViewParams embeddedViewParams(screenScaleMatrix, flutter::DlSize(10, 10), stack);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  XCTAssertTrue([gMockPlatformView.superview.superview isKindOfClass:[ChildClippingView class]]);
  ChildClippingView* childClippingView = (ChildClippingView*)gMockPlatformView.superview.superview;
  [flutterView addSubview:childClippingView];

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  NSMutableArray* originalVisualEffectViews = [[NSMutableArray alloc] init];
  for (UIView* subview in childClippingView.subviews) {
    if (![subview isKindOfClass:[UIVisualEffectView class]]) {
      continue;
    }
    XCTAssertLessThan(originalVisualEffectViews.count, 1u);
    if ([self validateOneVisualEffectView:subview
                            expectedFrame:CGRectMake(0, 0, 10, 10)
                              inputRadius:(CGFloat)5]) {
      [originalVisualEffectViews addObject:subview];
    }
  }
  XCTAssertEqual(originalVisualEffectViews.count, 1u);

  //
  // Simulate adding 1 backdrop filter (create a new mutators stack)
  // Create embedded view params
  flutter::MutatorsStack stack2;
  // Layer tree always pushes a screen scale factor to the stack
  stack2.PushTransform(screenScaleMatrix);
  // Push backdrop filters
  for (int i = 0; i < 2; i++) {
    stack2.PushBackdropFilter(filter,
                              flutter::DlRect::MakeXYWH(0, 0, screenScale * 10, screenScale * 10));
  }

  embeddedViewParams =
      flutter::EmbeddedViewParams(screenScaleMatrix, flutter::DlSize(10, 10), stack2);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  NSMutableArray* newVisualEffectViews = [[NSMutableArray alloc] init];
  for (UIView* subview in childClippingView.subviews) {
    if (![subview isKindOfClass:[UIVisualEffectView class]]) {
      continue;
    }
    XCTAssertLessThan(newVisualEffectViews.count, 2u);

    if ([self validateOneVisualEffectView:subview
                            expectedFrame:CGRectMake(0, 0, 10, 10)
                              inputRadius:(CGFloat)5]) {
      [newVisualEffectViews addObject:subview];
    }
  }
  XCTAssertEqual(newVisualEffectViews.count, 2u);
  for (NSUInteger i = 0; i < originalVisualEffectViews.count; i++) {
    UIView* originalView = originalVisualEffectViews[i];
    UIView* newView = newVisualEffectViews[i];
    // Compare reference.
    XCTAssertEqual(originalView, newView);
    id mockOrignalView = OCMPartialMock(originalView);
    OCMReject([mockOrignalView removeFromSuperview]);
    [mockOrignalView stopMocking];
  }
}

- (void)testRemoveBackdropFilters {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
  flutterPlatformViewsController.flutterView = flutterView;
  // Create embedded view params
  flutter::MutatorsStack stack;
  // Layer tree always pushes a screen scale factor to the stack
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  flutter::DlMatrix screenScaleMatrix = flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
  stack.PushTransform(screenScaleMatrix);
  // Push backdrop filters
  auto filter = flutter::DlBlurImageFilter::Make(5, 2, flutter::DlTileMode::kClamp);
  for (int i = 0; i < 5; i++) {
    stack.PushBackdropFilter(filter,
                             flutter::DlRect::MakeXYWH(0, 0, screenScale * 10, screenScale * 10));
  }

  flutter::EmbeddedViewParams embeddedViewParams(screenScaleMatrix, flutter::DlSize(10, 10), stack);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  XCTAssertTrue([gMockPlatformView.superview.superview isKindOfClass:ChildClippingView.class]);
  ChildClippingView* childClippingView = (ChildClippingView*)gMockPlatformView.superview.superview;
  [flutterView addSubview:childClippingView];

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  NSMutableArray* originalVisualEffectViews = [[NSMutableArray alloc] init];
  for (UIView* subview in childClippingView.subviews) {
    if (![subview isKindOfClass:[UIVisualEffectView class]]) {
      continue;
    }
    XCTAssertLessThan(originalVisualEffectViews.count, 5u);
    if ([self validateOneVisualEffectView:subview
                            expectedFrame:CGRectMake(0, 0, 10, 10)
                              inputRadius:(CGFloat)5]) {
      [originalVisualEffectViews addObject:subview];
    }
  }

  // Simulate removing 1 backdrop filter (create a new mutators stack)
  // Create embedded view params
  flutter::MutatorsStack stack2;
  // Layer tree always pushes a screen scale factor to the stack
  stack2.PushTransform(screenScaleMatrix);
  // Push backdrop filters
  for (int i = 0; i < 4; i++) {
    stack2.PushBackdropFilter(filter,
                              flutter::DlRect::MakeXYWH(0, 0, screenScale * 10, screenScale * 10));
  }

  embeddedViewParams =
      flutter::EmbeddedViewParams(screenScaleMatrix, flutter::DlSize(10, 10), stack2);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  NSMutableArray* newVisualEffectViews = [[NSMutableArray alloc] init];
  for (UIView* subview in childClippingView.subviews) {
    if (![subview isKindOfClass:[UIVisualEffectView class]]) {
      continue;
    }
    XCTAssertLessThan(newVisualEffectViews.count, 4u);
    if ([self validateOneVisualEffectView:subview
                            expectedFrame:CGRectMake(0, 0, 10, 10)
                              inputRadius:(CGFloat)5]) {
      [newVisualEffectViews addObject:subview];
    }
  }
  XCTAssertEqual(newVisualEffectViews.count, 4u);

  for (NSUInteger i = 0; i < newVisualEffectViews.count; i++) {
    UIView* newView = newVisualEffectViews[i];
    id mockNewView = OCMPartialMock(newView);
    UIView* originalView = originalVisualEffectViews[i];
    // Compare reference.
    XCTAssertEqual(originalView, newView);
    OCMReject([mockNewView removeFromSuperview]);
    [mockNewView stopMocking];
  }

  // Simulate removing all backdrop filters (replace the mutators stack)
  // Update embedded view params, delete except screenScaleMatrix
  for (int i = 0; i < 5; i++) {
    stack2.Pop();
  }
  // No backdrop filters in the stack, so no nothing to push

  embeddedViewParams =
      flutter::EmbeddedViewParams(screenScaleMatrix, flutter::DlSize(10, 10), stack2);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  NSUInteger numberOfExpectedVisualEffectView = 0u;
  for (UIView* subview in childClippingView.subviews) {
    if ([subview isKindOfClass:[UIVisualEffectView class]]) {
      numberOfExpectedVisualEffectView++;
    }
  }
  XCTAssertEqual(numberOfExpectedVisualEffectView, 0u);
}

- (void)testEditBackdropFilters {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
  flutterPlatformViewsController.flutterView = flutterView;
  // Create embedded view params
  flutter::MutatorsStack stack;
  // Layer tree always pushes a screen scale factor to the stack
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  flutter::DlMatrix screenScaleMatrix = flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
  stack.PushTransform(screenScaleMatrix);
  // Push backdrop filters
  auto filter = flutter::DlBlurImageFilter::Make(5, 2, flutter::DlTileMode::kClamp);
  for (int i = 0; i < 5; i++) {
    stack.PushBackdropFilter(filter,
                             flutter::DlRect::MakeXYWH(0, 0, screenScale * 10, screenScale * 10));
  }

  flutter::EmbeddedViewParams embeddedViewParams(screenScaleMatrix, flutter::DlSize(10, 10), stack);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  XCTAssertTrue([gMockPlatformView.superview.superview isKindOfClass:ChildClippingView.class]);
  ChildClippingView* childClippingView = (ChildClippingView*)gMockPlatformView.superview.superview;
  [flutterView addSubview:childClippingView];

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  NSMutableArray* originalVisualEffectViews = [[NSMutableArray alloc] init];
  for (UIView* subview in childClippingView.subviews) {
    if (![subview isKindOfClass:[UIVisualEffectView class]]) {
      continue;
    }
    XCTAssertLessThan(originalVisualEffectViews.count, 5u);
    if ([self validateOneVisualEffectView:subview
                            expectedFrame:CGRectMake(0, 0, 10, 10)
                              inputRadius:(CGFloat)5]) {
      [originalVisualEffectViews addObject:subview];
    }
  }

  // Simulate editing 1 backdrop filter in the middle of the stack (create a new mutators stack)
  // Create embedded view params
  flutter::MutatorsStack stack2;
  // Layer tree always pushes a screen scale factor to the stack
  stack2.PushTransform(screenScaleMatrix);
  // Push backdrop filters
  for (int i = 0; i < 5; i++) {
    if (i == 3) {
      auto filter2 = flutter::DlBlurImageFilter::Make(2, 5, flutter::DlTileMode::kClamp);

      stack2.PushBackdropFilter(
          filter2, flutter::DlRect::MakeXYWH(0, 0, screenScale * 10, screenScale * 10));
      continue;
    }

    stack2.PushBackdropFilter(filter,
                              flutter::DlRect::MakeXYWH(0, 0, screenScale * 10, screenScale * 10));
  }

  embeddedViewParams =
      flutter::EmbeddedViewParams(screenScaleMatrix, flutter::DlSize(10, 10), stack2);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  NSMutableArray* newVisualEffectViews = [[NSMutableArray alloc] init];
  for (UIView* subview in childClippingView.subviews) {
    if (![subview isKindOfClass:[UIVisualEffectView class]]) {
      continue;
    }
    XCTAssertLessThan(newVisualEffectViews.count, 5u);
    CGFloat expectInputRadius = 5;
    if (newVisualEffectViews.count == 3) {
      expectInputRadius = 2;
    }
    if ([self validateOneVisualEffectView:subview
                            expectedFrame:CGRectMake(0, 0, 10, 10)
                              inputRadius:expectInputRadius]) {
      [newVisualEffectViews addObject:subview];
    }
  }
  XCTAssertEqual(newVisualEffectViews.count, 5u);
  for (NSUInteger i = 0; i < newVisualEffectViews.count; i++) {
    UIView* newView = newVisualEffectViews[i];
    id mockNewView = OCMPartialMock(newView);
    UIView* originalView = originalVisualEffectViews[i];
    // Compare reference.
    XCTAssertEqual(originalView, newView);
    OCMReject([mockNewView removeFromSuperview]);
    [mockNewView stopMocking];
  }
  [newVisualEffectViews removeAllObjects];

  // Simulate editing 1 backdrop filter in the beginning of the stack (replace the mutators stack)
  // Update embedded view params, delete except screenScaleMatrix
  for (int i = 0; i < 5; i++) {
    stack2.Pop();
  }
  // Push backdrop filters
  for (int i = 0; i < 5; i++) {
    if (i == 0) {
      auto filter2 = flutter::DlBlurImageFilter::Make(2, 5, flutter::DlTileMode::kClamp);
      stack2.PushBackdropFilter(
          filter2, flutter::DlRect::MakeXYWH(0, 0, screenScale * 10, screenScale * 10));
      continue;
    }

    stack2.PushBackdropFilter(filter,
                              flutter::DlRect::MakeXYWH(0, 0, screenScale * 10, screenScale * 10));
  }

  embeddedViewParams =
      flutter::EmbeddedViewParams(screenScaleMatrix, flutter::DlSize(10, 10), stack2);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  for (UIView* subview in childClippingView.subviews) {
    if (![subview isKindOfClass:[UIVisualEffectView class]]) {
      continue;
    }
    XCTAssertLessThan(newVisualEffectViews.count, 5u);
    CGFloat expectInputRadius = 5;
    if (newVisualEffectViews.count == 0) {
      expectInputRadius = 2;
    }
    if ([self validateOneVisualEffectView:subview
                            expectedFrame:CGRectMake(0, 0, 10, 10)
                              inputRadius:expectInputRadius]) {
      [newVisualEffectViews addObject:subview];
    }
  }
  for (NSUInteger i = 0; i < newVisualEffectViews.count; i++) {
    UIView* newView = newVisualEffectViews[i];
    id mockNewView = OCMPartialMock(newView);
    UIView* originalView = originalVisualEffectViews[i];
    // Compare reference.
    XCTAssertEqual(originalView, newView);
    OCMReject([mockNewView removeFromSuperview]);
    [mockNewView stopMocking];
  }
  [newVisualEffectViews removeAllObjects];

  // Simulate editing 1 backdrop filter in the end of the stack (replace the mutators stack)
  // Update embedded view params, delete except screenScaleMatrix
  for (int i = 0; i < 5; i++) {
    stack2.Pop();
  }
  // Push backdrop filters
  for (int i = 0; i < 5; i++) {
    if (i == 4) {
      auto filter2 = flutter::DlBlurImageFilter::Make(2, 5, flutter::DlTileMode::kClamp);
      stack2.PushBackdropFilter(
          filter2, flutter::DlRect::MakeXYWH(0, 0, screenScale * 10, screenScale * 10));
      continue;
    }

    stack2.PushBackdropFilter(filter,
                              flutter::DlRect::MakeXYWH(0, 0, screenScale * 10, screenScale * 10));
  }

  embeddedViewParams =
      flutter::EmbeddedViewParams(screenScaleMatrix, flutter::DlSize(10, 10), stack2);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  for (UIView* subview in childClippingView.subviews) {
    if (![subview isKindOfClass:[UIVisualEffectView class]]) {
      continue;
    }
    XCTAssertLessThan(newVisualEffectViews.count, 5u);
    CGFloat expectInputRadius = 5;
    if (newVisualEffectViews.count == 4) {
      expectInputRadius = 2;
    }
    if ([self validateOneVisualEffectView:subview
                            expectedFrame:CGRectMake(0, 0, 10, 10)
                              inputRadius:expectInputRadius]) {
      [newVisualEffectViews addObject:subview];
    }
  }
  XCTAssertEqual(newVisualEffectViews.count, 5u);

  for (NSUInteger i = 0; i < newVisualEffectViews.count; i++) {
    UIView* newView = newVisualEffectViews[i];
    id mockNewView = OCMPartialMock(newView);
    UIView* originalView = originalVisualEffectViews[i];
    // Compare reference.
    XCTAssertEqual(originalView, newView);
    OCMReject([mockNewView removeFromSuperview]);
    [mockNewView stopMocking];
  }
  [newVisualEffectViews removeAllObjects];

  // Simulate editing all backdrop filters in the stack (replace the mutators stack)
  // Update embedded view params, delete except screenScaleMatrix
  for (int i = 0; i < 5; i++) {
    stack2.Pop();
  }
  // Push backdrop filters
  for (int i = 0; i < 5; i++) {
    auto filter2 = flutter::DlBlurImageFilter::Make(i, 2, flutter::DlTileMode::kClamp);

    stack2.PushBackdropFilter(filter2,
                              flutter::DlRect::MakeXYWH(0, 0, screenScale * 10, screenScale * 10));
  }

  embeddedViewParams =
      flutter::EmbeddedViewParams(screenScaleMatrix, flutter::DlSize(10, 10), stack2);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  for (UIView* subview in childClippingView.subviews) {
    if (![subview isKindOfClass:[UIVisualEffectView class]]) {
      continue;
    }
    XCTAssertLessThan(newVisualEffectViews.count, 5u);
    if ([self validateOneVisualEffectView:subview
                            expectedFrame:CGRectMake(0, 0, 10, 10)
                              inputRadius:(CGFloat)newVisualEffectViews.count]) {
      [newVisualEffectViews addObject:subview];
    }
  }
  XCTAssertEqual(newVisualEffectViews.count, 5u);

  for (NSUInteger i = 0; i < newVisualEffectViews.count; i++) {
    UIView* newView = newVisualEffectViews[i];
    id mockNewView = OCMPartialMock(newView);
    UIView* originalView = originalVisualEffectViews[i];
    // Compare reference.
    XCTAssertEqual(originalView, newView);
    OCMReject([mockNewView removeFromSuperview]);
    [mockNewView stopMocking];
  }
  [newVisualEffectViews removeAllObjects];
}

- (void)testApplyBackdropFilterNotDlBlurImageFilter {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
  flutterPlatformViewsController.flutterView = flutterView;
  // Create embedded view params
  flutter::MutatorsStack stack;
  // Layer tree always pushes a screen scale factor to the stack
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  flutter::DlMatrix screenScaleMatrix = flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
  stack.PushTransform(screenScaleMatrix);
  // Push a dilate backdrop filter
  auto dilateFilter = flutter::DlDilateImageFilter::Make(5, 2);
  stack.PushBackdropFilter(dilateFilter, flutter::DlRect());

  flutter::EmbeddedViewParams embeddedViewParams(screenScaleMatrix, flutter::DlSize(10, 10), stack);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  XCTAssertTrue([gMockPlatformView.superview.superview isKindOfClass:[ChildClippingView class]]);
  ChildClippingView* childClippingView = (ChildClippingView*)gMockPlatformView.superview.superview;

  [flutterView addSubview:childClippingView];

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  NSUInteger numberOfExpectedVisualEffectView = 0;
  for (UIView* subview in childClippingView.subviews) {
    if ([subview isKindOfClass:[UIVisualEffectView class]]) {
      numberOfExpectedVisualEffectView++;
    }
  }
  XCTAssertEqual(numberOfExpectedVisualEffectView, 0u);

  // Simulate adding a non-DlBlurImageFilter in the middle of the stack (create a new mutators
  // stack) Create embedded view params
  flutter::MutatorsStack stack2;
  // Layer tree always pushes a screen scale factor to the stack
  stack2.PushTransform(screenScaleMatrix);
  // Push backdrop filters and dilate filter
  auto blurFilter = flutter::DlBlurImageFilter::Make(5, 2, flutter::DlTileMode::kClamp);

  for (int i = 0; i < 5; i++) {
    if (i == 2) {
      stack2.PushBackdropFilter(
          dilateFilter, flutter::DlRect::MakeXYWH(0, 0, screenScale * 10, screenScale * 10));
      continue;
    }

    stack2.PushBackdropFilter(blurFilter,
                              flutter::DlRect::MakeXYWH(0, 0, screenScale * 10, screenScale * 10));
  }

  embeddedViewParams =
      flutter::EmbeddedViewParams(screenScaleMatrix, flutter::DlSize(10, 10), stack2);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  numberOfExpectedVisualEffectView = 0;
  for (UIView* subview in childClippingView.subviews) {
    if (![subview isKindOfClass:[UIVisualEffectView class]]) {
      continue;
    }
    XCTAssertLessThan(numberOfExpectedVisualEffectView, 4u);
    if ([self validateOneVisualEffectView:subview
                            expectedFrame:CGRectMake(0, 0, 10, 10)
                              inputRadius:(CGFloat)5]) {
      numberOfExpectedVisualEffectView++;
    }
  }
  XCTAssertEqual(numberOfExpectedVisualEffectView, 4u);

  // Simulate adding a non-DlBlurImageFilter to the beginning of the stack (replace the mutators
  // stack) Update embedded view params, delete except screenScaleMatrix
  for (int i = 0; i < 5; i++) {
    stack2.Pop();
  }
  // Push backdrop filters and dilate filter
  for (int i = 0; i < 5; i++) {
    if (i == 0) {
      stack2.PushBackdropFilter(
          dilateFilter, flutter::DlRect::MakeXYWH(0, 0, screenScale * 10, screenScale * 10));
      continue;
    }

    stack2.PushBackdropFilter(blurFilter,
                              flutter::DlRect::MakeXYWH(0, 0, screenScale * 10, screenScale * 10));
  }

  embeddedViewParams =
      flutter::EmbeddedViewParams(screenScaleMatrix, flutter::DlSize(10, 10), stack2);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  numberOfExpectedVisualEffectView = 0;
  for (UIView* subview in childClippingView.subviews) {
    if (![subview isKindOfClass:[UIVisualEffectView class]]) {
      continue;
    }
    XCTAssertLessThan(numberOfExpectedVisualEffectView, 4u);
    if ([self validateOneVisualEffectView:subview
                            expectedFrame:CGRectMake(0, 0, 10, 10)
                              inputRadius:(CGFloat)5]) {
      numberOfExpectedVisualEffectView++;
    }
  }
  XCTAssertEqual(numberOfExpectedVisualEffectView, 4u);

  // Simulate adding a non-DlBlurImageFilter to the end of the stack (replace the mutators stack)
  // Update embedded view params, delete except screenScaleMatrix
  for (int i = 0; i < 5; i++) {
    stack2.Pop();
  }
  // Push backdrop filters and dilate filter
  for (int i = 0; i < 5; i++) {
    if (i == 4) {
      stack2.PushBackdropFilter(
          dilateFilter, flutter::DlRect::MakeXYWH(0, 0, screenScale * 10, screenScale * 10));
      continue;
    }

    stack2.PushBackdropFilter(blurFilter,
                              flutter::DlRect::MakeXYWH(0, 0, screenScale * 10, screenScale * 10));
  }

  embeddedViewParams =
      flutter::EmbeddedViewParams(screenScaleMatrix, flutter::DlSize(10, 10), stack2);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  numberOfExpectedVisualEffectView = 0;
  for (UIView* subview in childClippingView.subviews) {
    if (![subview isKindOfClass:[UIVisualEffectView class]]) {
      continue;
    }
    XCTAssertLessThan(numberOfExpectedVisualEffectView, 4u);
    if ([self validateOneVisualEffectView:subview
                            expectedFrame:CGRectMake(0, 0, 10, 10)
                              inputRadius:(CGFloat)5]) {
      numberOfExpectedVisualEffectView++;
    }
  }
  XCTAssertEqual(numberOfExpectedVisualEffectView, 4u);

  // Simulate adding only non-DlBlurImageFilter to the stack (replace the mutators stack)
  // Update embedded view params, delete except screenScaleMatrix
  for (int i = 0; i < 5; i++) {
    stack2.Pop();
  }
  // Push dilate filters
  for (int i = 0; i < 5; i++) {
    stack2.PushBackdropFilter(dilateFilter,
                              flutter::DlRect::MakeXYWH(0, 0, screenScale * 10, screenScale * 10));
  }

  embeddedViewParams =
      flutter::EmbeddedViewParams(screenScaleMatrix, flutter::DlSize(10, 10), stack2);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  numberOfExpectedVisualEffectView = 0;
  for (UIView* subview in childClippingView.subviews) {
    if ([subview isKindOfClass:[UIVisualEffectView class]]) {
      numberOfExpectedVisualEffectView++;
    }
  }
  XCTAssertEqual(numberOfExpectedVisualEffectView, 0u);
}

- (void)testApplyBackdropFilterCorrectAPI {
  [PlatformViewFilter resetPreparation];
  // The gaussianBlur filter is extracted from UIVisualEffectView.
  // Each test requires a new PlatformViewFilter
  // Valid UIVisualEffectView API
  UIVisualEffectView* visualEffectView = [[UIVisualEffectView alloc]
      initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleLight]];
  PlatformViewFilter* platformViewFilter =
      [[PlatformViewFilter alloc] initWithFrame:CGRectMake(0, 0, 10, 10)
                                     blurRadius:5
                                   cornerRadius:0
                          isRoundedSuperellipse:NO
                               visualEffectView:visualEffectView];
  XCTAssertNotNil(platformViewFilter);
}

- (void)testApplyBackdropFilterAPIChangedInvalidUIVisualEffectView {
  [PlatformViewFilter resetPreparation];
  UIVisualEffectView* visualEffectView = [[UIVisualEffectView alloc] init];
  PlatformViewFilter* platformViewFilter =
      [[PlatformViewFilter alloc] initWithFrame:CGRectMake(0, 0, 10, 10)
                                     blurRadius:5
                                   cornerRadius:0
                          isRoundedSuperellipse:NO
                               visualEffectView:visualEffectView];
  XCTAssertNil(platformViewFilter);
}

- (void)testApplyBackdropFilterAPIChangedNoGaussianBlurFilter {
  [PlatformViewFilter resetPreparation];
  UIVisualEffectView* editedUIVisualEffectView = [[UIVisualEffectView alloc]
      initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleLight]];
  NSArray* subviews = editedUIVisualEffectView.subviews;
  for (UIView* view in subviews) {
    if ([NSStringFromClass([view class]) hasSuffix:@"BackdropView"]) {
      for (CIFilter* filter in view.layer.filters) {
        if ([[filter valueForKey:@"name"] isEqual:@"gaussianBlur"]) {
          [filter setValue:@"notGaussianBlur" forKey:@"name"];
          break;
        }
      }
      break;
    }
  }
  PlatformViewFilter* platformViewFilter =
      [[PlatformViewFilter alloc] initWithFrame:CGRectMake(0, 0, 10, 10)
                                     blurRadius:5
                                   cornerRadius:0
                          isRoundedSuperellipse:NO
                               visualEffectView:editedUIVisualEffectView];
  XCTAssertNil(platformViewFilter);
}

- (void)testApplyBackdropFilterAPIChangedInvalidInputRadius {
  [PlatformViewFilter resetPreparation];
  UIVisualEffectView* editedUIVisualEffectView = [[UIVisualEffectView alloc]
      initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleLight]];
  NSArray* subviews = editedUIVisualEffectView.subviews;
  for (UIView* view in subviews) {
    if ([NSStringFromClass([view class]) hasSuffix:@"BackdropView"]) {
      for (CIFilter* filter in view.layer.filters) {
        if ([[filter valueForKey:@"name"] isEqual:@"gaussianBlur"]) {
          [filter setValue:@"invalidInputRadius" forKey:@"inputRadius"];
          break;
        }
      }
      break;
    }
  }

  PlatformViewFilter* platformViewFilter =
      [[PlatformViewFilter alloc] initWithFrame:CGRectMake(0, 0, 10, 10)
                                     blurRadius:5
                                   cornerRadius:0
                          isRoundedSuperellipse:NO
                               visualEffectView:editedUIVisualEffectView];
  XCTAssertNil(platformViewFilter);
}

- (void)testApplyBackdropFilterRespectsClipRRect {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall
                       methodCallWithMethodName:@"create"
                                      arguments:@{
                                        @"id" : @2,
                                        @"viewType" : @"MockFlutterPlatformView",
                                        @"gestureBlockingPolicy" : @"fallbackToPluginDefault"
                                      }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
  flutterPlatformViewsController.flutterView = flutterView;
  // Create embedded view params
  flutter::MutatorsStack stack;
  // Layer tree always pushes a screen scale factor to the stack
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  flutter::DlMatrix screenScaleMatrix = flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
  stack.PushTransform(screenScaleMatrix);

  // Push a rounded rect clip
  auto clipRect = flutter::DlRect::MakeXYWH(2, 2, 6, 6);
  auto clipRRect = flutter::DlRoundRect::MakeRectXY(clipRect, 3, 3);
  stack.PushPlatformViewClipRRect(clipRRect);

  // Push a backdrop filter
  auto filter = flutter::DlBlurImageFilter::Make(5, 2, flutter::DlTileMode::kClamp);
  stack.PushBackdropFilter(filter,
                           flutter::DlRect::MakeXYWH(0, 0, screenScale * 10, screenScale * 10));

  flutter::EmbeddedViewParams embeddedViewParams(screenScaleMatrix, flutter::DlSize(10, 10), stack);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  XCTAssertTrue([gMockPlatformView.superview.superview isKindOfClass:[ChildClippingView class]]);
  ChildClippingView* childClippingView = (ChildClippingView*)gMockPlatformView.superview.superview;
  [flutterView addSubview:childClippingView];

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  NSArray<UIVisualEffectView*>* filters = childClippingView.backdropFilterSubviews;
  XCTAssertEqual(filters.count, 1u);

  UIVisualEffectView* visualEffectView = filters[0];
  auto radii = clipRRect.GetRadii();

  XCTAssertEqual(visualEffectView.layer.cornerRadius, radii.top_left.width);
  XCTAssertEqual(visualEffectView.layer.cornerCurve, kCACornerCurveCircular);
  XCTAssertFalse(visualEffectView.userInteractionEnabled);
}

- (void)testApplyBackdropFilterRespectsClipRSuperellipse {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall
                       methodCallWithMethodName:@"create"
                                      arguments:@{
                                        @"id" : @2,
                                        @"viewType" : @"MockFlutterPlatformView",
                                        @"gestureBlockingPolicy" : @"fallbackToPluginDefault"
                                      }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
  flutterPlatformViewsController.flutterView = flutterView;
  // Create embedded view params
  flutter::MutatorsStack stack;
  // Layer tree always pushes a screen scale factor to the stack
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  flutter::DlMatrix screenScaleMatrix = flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
  stack.PushTransform(screenScaleMatrix);

  // Push a rounded superellipse clip
  auto clipRect = flutter::DlRect::MakeXYWH(2, 2, 6, 6);
  auto clipRSE = flutter::DlRoundSuperellipse::MakeRectXY(clipRect, 3, 3);
  stack.PushPlatformViewClipRSuperellipse(clipRSE);

  // Push a backdrop filter
  auto filter = flutter::DlBlurImageFilter::Make(5, 2, flutter::DlTileMode::kClamp);
  stack.PushBackdropFilter(filter,
                           flutter::DlRect::MakeXYWH(0, 0, screenScale * 10, screenScale * 10));

  flutter::EmbeddedViewParams embeddedViewParams(screenScaleMatrix, flutter::DlSize(10, 10), stack);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  XCTAssertTrue([gMockPlatformView.superview.superview isKindOfClass:[ChildClippingView class]]);
  ChildClippingView* childClippingView = (ChildClippingView*)gMockPlatformView.superview.superview;
  [flutterView addSubview:childClippingView];

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  NSArray<UIVisualEffectView*>* filters = childClippingView.backdropFilterSubviews;
  XCTAssertEqual(filters.count, 1u);

  UIVisualEffectView* visualEffectView = filters[0];
  auto radii = clipRSE.GetRadii();

  XCTAssertEqual(visualEffectView.layer.cornerRadius, radii.top_left.width);
  XCTAssertEqual(visualEffectView.layer.cornerCurve, kCACornerCurveContinuous);
  XCTAssertFalse(visualEffectView.userInteractionEnabled);
}

- (void)testBackdropFilterVisualEffectSubviewBackgroundColor {
  __weak UIVisualEffectView* weakVisualEffectView;

  @autoreleasepool {
    UIVisualEffectView* visualEffectView = [[UIVisualEffectView alloc]
        initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleLight]];
    weakVisualEffectView = visualEffectView;
    PlatformViewFilter* platformViewFilter =
        [[PlatformViewFilter alloc] initWithFrame:CGRectMake(0, 0, 10, 10)
                                       blurRadius:5
                                     cornerRadius:0
                            isRoundedSuperellipse:NO
                                 visualEffectView:visualEffectView];
    CGColorRef visualEffectSubviewBackgroundColor = nil;
    for (UIView* view in [platformViewFilter backdropFilterView].subviews) {
      if ([NSStringFromClass([view class]) hasSuffix:@"VisualEffectSubview"]) {
        visualEffectSubviewBackgroundColor = view.layer.backgroundColor;
      }
    }
    XCTAssertTrue(
        CGColorEqualToColor(visualEffectSubviewBackgroundColor, UIColor.clearColor.CGColor));
  }
  XCTAssertNil(weakVisualEffectView);
}

- (void)testCompositePlatformView {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 500, 500)];
  flutterPlatformViewsController.flutterView = flutterView;
  // Create embedded view params
  flutter::MutatorsStack stack;
  // Layer tree always pushes a screen scale factor to the stack
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  flutter::DlMatrix screenScaleMatrix = flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
  stack.PushTransform(screenScaleMatrix);
  // Push a translate matrix
  flutter::DlMatrix translateMatrix = flutter::DlMatrix::MakeTranslation({100, 100});
  stack.PushTransform(translateMatrix);
  flutter::DlMatrix finalMatrix = screenScaleMatrix * translateMatrix;

  flutter::EmbeddedViewParams embeddedViewParams(finalMatrix, flutter::DlSize(300, 300), stack);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  CGRect platformViewRectInFlutterView = [gMockPlatformView convertRect:gMockPlatformView.bounds
                                                                 toView:flutterView];
  XCTAssertTrue(CGRectEqualToRect(platformViewRectInFlutterView, CGRectMake(100, 100, 300, 300)));
}

- (void)testBackdropFilterCorrectlyPushedAndReset {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  std::unique_ptr<flutter::ExternalViewEmbedder> embedder =
      CreateTestExternalViewEmbedder(flutterPlatformViewsController);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
  flutterPlatformViewsController.flutterView = flutterView;
  // Create embedded view params
  flutter::MutatorsStack stack;
  // Layer tree always pushes a screen scale factor to the stack
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  flutter::DlMatrix screenScaleMatrix = flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
  stack.PushTransform(screenScaleMatrix);

  auto embeddedViewParams = std::make_unique<flutter::EmbeddedViewParams>(
      screenScaleMatrix, flutter::DlSize(10, 10), stack);

  embedder->PrepareFlutterView(flutter::DlISize(0, 0), [UIScreen mainScreen].scale);
  embedder->PrerollCompositeEmbeddedView(2, std::move(embeddedViewParams));
  embedder->PushVisitedPlatformView(2);
  auto filter = flutter::DlBlurImageFilter::Make(5, 2, flutter::DlTileMode::kClamp, std::nullopt);
  embedder->PushFilterToVisitedPlatformViews(
      filter, flutter::DlRect::MakeXYWH(0, 0, screenScale * 10, screenScale * 10));
  embedder->SubmitFlutterView(flutter::kFlutterImplicitViewId, nullptr, nullptr,
                              CreateTestSurfaceFrame());

  XCTAssertTrue([gMockPlatformView.superview.superview isKindOfClass:[ChildClippingView class]]);
  ChildClippingView* childClippingView = (ChildClippingView*)gMockPlatformView.superview.superview;
  [flutterView addSubview:childClippingView];

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  // childClippingView has visual effect view with the correct configurations.
  NSUInteger numberOfExpectedVisualEffectView = 0;
  for (UIView* subview in childClippingView.subviews) {
    if (![subview isKindOfClass:[UIVisualEffectView class]]) {
      continue;
    }
    XCTAssertLessThan(numberOfExpectedVisualEffectView, 1u);
    if ([self validateOneVisualEffectView:subview
                            expectedFrame:CGRectMake(0, 0, 10, 10)
                              inputRadius:5]) {
      numberOfExpectedVisualEffectView++;
    }
  }
  XCTAssertEqual(numberOfExpectedVisualEffectView, 1u);

  // New frame, with no filter pushed.
  auto embeddedViewParams2 = std::make_unique<flutter::EmbeddedViewParams>(
      screenScaleMatrix, flutter::DlSize(10, 10), stack);
  embedder->PrepareFlutterView(flutter::DlISize(0, 0), [UIScreen mainScreen].scale);
  embedder->PrerollCompositeEmbeddedView(2, std::move(embeddedViewParams2));
  embedder->SubmitFlutterView(flutter::kFlutterImplicitViewId, nullptr, nullptr,
                              CreateTestSurfaceFrame());

  XCTAssertTrue([gMockPlatformView.superview.superview isKindOfClass:[ChildClippingView class]]);

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  numberOfExpectedVisualEffectView = 0;
  for (UIView* subview in childClippingView.subviews) {
    if (![subview isKindOfClass:[UIVisualEffectView class]]) {
      continue;
    }
    numberOfExpectedVisualEffectView++;
  }
  XCTAssertEqual(numberOfExpectedVisualEffectView, 0u);
}

- (void)testChildClippingViewShouldBeTheBoundingRectOfPlatformView {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 500, 500)];
  flutterPlatformViewsController.flutterView = flutterView;
  // Create embedded view params
  flutter::MutatorsStack stack;
  // Layer tree always pushes a screen scale factor to the stack
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  flutter::DlMatrix screenScaleMatrix = flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
  stack.PushTransform(screenScaleMatrix);
  // Push a rotate matrix
  flutter::DlMatrix rotateMatrix = flutter::DlMatrix::MakeRotationZ(flutter::DlDegrees(10));
  stack.PushTransform(rotateMatrix);
  flutter::DlMatrix finalMatrix = screenScaleMatrix * rotateMatrix;

  flutter::EmbeddedViewParams embeddedViewParams(finalMatrix, flutter::DlSize(300, 300), stack);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  CGRect platformViewRectInFlutterView = [gMockPlatformView convertRect:gMockPlatformView.bounds
                                                                 toView:flutterView];
  XCTAssertTrue([gMockPlatformView.superview.superview isKindOfClass:ChildClippingView.class]);
  ChildClippingView* childClippingView = (ChildClippingView*)gMockPlatformView.superview.superview;
  // The childclippingview's frame is set based on flow, but the platform view's frame is set based
  // on quartz. Although they should be the same, but we should tolerate small floating point
  // errors.
  XCTAssertLessThan(fabs(platformViewRectInFlutterView.origin.x - childClippingView.frame.origin.x),
                    kFloatCompareEpsilon);
  XCTAssertLessThan(fabs(platformViewRectInFlutterView.origin.y - childClippingView.frame.origin.y),
                    kFloatCompareEpsilon);
  XCTAssertLessThan(
      fabs(platformViewRectInFlutterView.size.width - childClippingView.frame.size.width),
      kFloatCompareEpsilon);
  XCTAssertLessThan(
      fabs(platformViewRectInFlutterView.size.height - childClippingView.frame.size.height),
      kFloatCompareEpsilon);
}

- (void)testClipsDoNotInterceptWithPlatformViewShouldNotAddMaskView {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 30, 30)];
  flutterPlatformViewsController.flutterView = flutterView;
  // Create embedded view params.
  flutter::MutatorsStack stack;
  // Layer tree always pushes a screen scale factor to the stack.
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  flutter::DlMatrix screenScaleMatrix = flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
  stack.PushTransform(screenScaleMatrix);
  flutter::DlMatrix translateMatrix = flutter::DlMatrix::MakeTranslation({5, 5});
  // The platform view's rect for this test will be (5, 5, 10, 10).
  stack.PushTransform(translateMatrix);
  // Push a clip rect, big enough to contain the entire platform view bound.
  flutter::DlRect rect = flutter::DlRect::MakeXYWH(0, 0, 25, 25);
  stack.PushClipRect(rect);
  // Push a clip rrect, big enough to contain the entire platform view bound without clipping it.
  // Make the origin (-1, -1) so that the top left rounded corner isn't clipping the PlatformView.
  flutter::DlRect rect_for_rrect = flutter::DlRect::MakeXYWH(-1, -1, 25, 25);
  flutter::DlRoundRect rrect = flutter::DlRoundRect::MakeRectXY(rect_for_rrect, 1, 1);
  stack.PushClipRRect(rrect);

  flutter::EmbeddedViewParams embeddedViewParams(screenScaleMatrix * translateMatrix,
                                                 flutter::DlSize(5, 5), stack);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  gMockPlatformView.backgroundColor = UIColor.redColor;
  XCTAssertTrue([gMockPlatformView.superview.superview isKindOfClass:ChildClippingView.class]);
  ChildClippingView* childClippingView = (ChildClippingView*)gMockPlatformView.superview.superview;
  [flutterView addSubview:childClippingView];

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];
  XCTAssertNil(childClippingView.maskView);
}

- (void)testClipRRectOnlyHasCornersInterceptWithPlatformViewShouldAddMaskView {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 30, 30)];
  flutterPlatformViewsController.flutterView = flutterView;
  // Create embedded view params
  flutter::MutatorsStack stack;
  // Layer tree always pushes a screen scale factor to the stack.
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  flutter::DlMatrix screenScaleMatrix = flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
  stack.PushTransform(screenScaleMatrix);
  flutter::DlMatrix translateMatrix = flutter::DlMatrix::MakeTranslation({5, 5});
  // The platform view's rect for this test will be (5, 5, 10, 10).
  stack.PushTransform(translateMatrix);

  // Push a clip rrect, the rect of the rrect is the same as the PlatformView of the corner should.
  // clip the PlatformView.
  flutter::DlRect rect_for_rrect = flutter::DlRect::MakeXYWH(0, 0, 10, 10);
  flutter::DlRoundRect rrect = flutter::DlRoundRect::MakeRectXY(rect_for_rrect, 1, 1);
  stack.PushClipRRect(rrect);

  flutter::EmbeddedViewParams embeddedViewParams(screenScaleMatrix * translateMatrix,
                                                 flutter::DlSize(5, 5), stack);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  gMockPlatformView.backgroundColor = UIColor.redColor;
  XCTAssertTrue([gMockPlatformView.superview.superview isKindOfClass:ChildClippingView.class]);
  ChildClippingView* childClippingView = (ChildClippingView*)gMockPlatformView.superview.superview;
  [flutterView addSubview:childClippingView];

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  XCTAssertNotNil(childClippingView.maskView);
}

- (void)testOpacity {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
  flutterPlatformViewsController.flutterView = flutterView;
  // Create embedded view params
  flutter::MutatorsStack stack;
  // Layer tree always pushes a screen scale factor to the stack
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  flutter::DlMatrix screenScaleMatrix = flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
  stack.PushTransform(screenScaleMatrix);
  // Push two opacities, which multiply.
  stack.PushOpacity(128);
  stack.PushOpacity(128);

  flutter::EmbeddedViewParams embeddedViewParams(screenScaleMatrix, flutter::DlSize(10, 10), stack);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  // Verify the view's alpha is the product of the opacities.
  FlutterTouchInterceptingView* touchInterceptor = FindTouchInterceptingView(gMockPlatformView);
  XCTAssertNotNil(touchInterceptor);
  CGFloat expectedAlpha = flutter::DlColor::toOpacity(128) * flutter::DlColor::toOpacity(128);
  XCTAssertEqualWithAccuracy(touchInterceptor.alpha, expectedAlpha, 1e-3);

  // compositeLayer: resets the interceptor's alpha to 1 before applying the opacities.
  // Verify the opacities are not applied a second time when the view is recomposited.
  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);
  XCTAssertEqualWithAccuracy(touchInterceptor.alpha, expectedAlpha, 1e-3);
}

- (void)testClipRect {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
  flutterPlatformViewsController.flutterView = flutterView;
  // Create embedded view params
  flutter::MutatorsStack stack;
  // Layer tree always pushes a screen scale factor to the stack
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  flutter::DlMatrix screenScaleMatrix = flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
  stack.PushTransform(screenScaleMatrix);
  // Push a clip rect
  flutter::DlRect rect = flutter::DlRect::MakeXYWH(2, 2, 3, 3);
  stack.PushClipRect(rect);

  flutter::EmbeddedViewParams embeddedViewParams(screenScaleMatrix, flutter::DlSize(10, 10), stack);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  gMockPlatformView.backgroundColor = UIColor.redColor;
  XCTAssertTrue([gMockPlatformView.superview.superview isKindOfClass:ChildClippingView.class]);
  ChildClippingView* childClippingView = (ChildClippingView*)gMockPlatformView.superview.superview;
  [flutterView addSubview:childClippingView];

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  CGRect insideClipping = CGRectMake(2, 2, 3, 3);
  for (int i = 0; i < 10; i++) {
    for (int j = 0; j < 10; j++) {
      CGPoint point = CGPointMake(i, j);
      int alpha = [self alphaOfPoint:CGPointMake(i, j) onView:flutterView];
      if (CGRectContainsPoint(insideClipping, point)) {
        XCTAssertEqual(alpha, 255);
      } else {
        XCTAssertEqual(alpha, 0);
      }
    }
  }
}

- (void)testClipRect_multipleClips {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
  flutterPlatformViewsController.flutterView = flutterView;
  // Create embedded view params
  flutter::MutatorsStack stack;
  // Layer tree always pushes a screen scale factor to the stack
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  flutter::DlMatrix screenScaleMatrix = flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
  stack.PushTransform(screenScaleMatrix);
  // Push a clip rect
  flutter::DlRect rect1 = flutter::DlRect::MakeXYWH(2, 2, 3, 3);
  stack.PushClipRect(rect1);
  // Push another clip rect
  flutter::DlRect rect2 = flutter::DlRect::MakeXYWH(3, 3, 3, 3);
  stack.PushClipRect(rect2);

  flutter::EmbeddedViewParams embeddedViewParams(screenScaleMatrix, flutter::DlSize(10, 10), stack);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  gMockPlatformView.backgroundColor = UIColor.redColor;
  XCTAssertTrue([gMockPlatformView.superview.superview isKindOfClass:ChildClippingView.class]);
  ChildClippingView* childClippingView = (ChildClippingView*)gMockPlatformView.superview.superview;
  [flutterView addSubview:childClippingView];

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  /*
  clip 1            clip 2
    2 3 4 5 6         2 3 4 5 6
  2 + - - +         2
  3 |     |         3   + - - +
  4 |     |         4   |     |
  5 + - - +         5   |     |
  6                 6   + - - +

  Result should be the intersection of 2 clips
    2 3 4 5 6
  2
  3   + - +
  4   |   |
  5   + - +
  6
  */
  CGRect insideClipping = CGRectMake(3, 3, 2, 2);
  for (int i = 0; i < 10; i++) {
    for (int j = 0; j < 10; j++) {
      CGPoint point = CGPointMake(i, j);
      int alpha = [self alphaOfPoint:CGPointMake(i, j) onView:flutterView];
      if (CGRectContainsPoint(insideClipping, point)) {
        XCTAssertEqual(alpha, 255);
      } else {
        XCTAssertEqual(alpha, 0);
      }
    }
  }
}

- (void)testClipRRect {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
  flutterPlatformViewsController.flutterView = flutterView;
  // Create embedded view params
  flutter::MutatorsStack stack;
  // Layer tree always pushes a screen scale factor to the stack
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  flutter::DlMatrix screenScaleMatrix = flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
  stack.PushTransform(screenScaleMatrix);
  // Push a clip rrect
  flutter::DlRoundRect rrect =
      flutter::DlRoundRect::MakeRectXY(flutter::DlRect::MakeXYWH(2, 2, 6, 6), 1, 1);
  stack.PushClipRRect(rrect);

  flutter::EmbeddedViewParams embeddedViewParams(screenScaleMatrix, flutter::DlSize(10, 10), stack);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  gMockPlatformView.backgroundColor = UIColor.redColor;
  XCTAssertTrue([gMockPlatformView.superview.superview isKindOfClass:ChildClippingView.class]);
  ChildClippingView* childClippingView = (ChildClippingView*)gMockPlatformView.superview.superview;
  [flutterView addSubview:childClippingView];

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  /*
  ClippingMask          outterClipping
    2 3 4 5 6 7           2 3 4 5 6 7
  2 / - - - - \         2 + - - - - +
  3 |         |         3 |         |
  4 |         |         4 |         |
  5 |         |         5 |         |
  6 |         |         6 |         |
  7 \ - - - - /         7 + - - - - +

  innerClipping1        innerClipping2
    2 3 4 5 6 7           2 3 4 5 6 7
  2   + - - +           2
  3   |     |           3 + - - - - +
  4   |     |           4 |         |
  5   |     |           5 |         |
  6   |     |           6 + - - - - +
  7   + - - +           7
  */
  CGRect innerClipping1 = CGRectMake(3, 2, 4, 6);
  CGRect innerClipping2 = CGRectMake(2, 3, 6, 4);
  CGRect outterClipping = CGRectMake(2, 2, 6, 6);
  for (int i = 0; i < 10; i++) {
    for (int j = 0; j < 10; j++) {
      CGPoint point = CGPointMake(i, j);
      int alpha = [self alphaOfPoint:CGPointMake(i, j) onView:flutterView];
      if (CGRectContainsPoint(innerClipping1, point) ||
          CGRectContainsPoint(innerClipping2, point)) {
        // Pixels inside either of the 2 inner clippings should be fully opaque.
        XCTAssertEqual(alpha, 255);
      } else if (CGRectContainsPoint(outterClipping, point)) {
        // Corner pixels (i.e. (2, 2), (2, 7), (7, 2) and (7, 7)) should be partially transparent.
        XCTAssert(0 < alpha && alpha < 255);
      } else {
        // Pixels outside outterClipping should be fully transparent.
        XCTAssertEqual(alpha, 0);
      }
    }
  }
}

- (void)testClipRRect_multipleClips {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
  flutterPlatformViewsController.flutterView = flutterView;
  // Create embedded view params
  flutter::MutatorsStack stack;
  // Layer tree always pushes a screen scale factor to the stack
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  flutter::DlMatrix screenScaleMatrix = flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
  stack.PushTransform(screenScaleMatrix);
  // Push a clip rrect
  flutter::DlRoundRect rrect =
      flutter::DlRoundRect::MakeRectXY(flutter::DlRect::MakeXYWH(2, 2, 6, 6), 1, 1);
  stack.PushClipRRect(rrect);
  // Push a clip rect
  flutter::DlRect rect = flutter::DlRect::MakeXYWH(4, 2, 6, 6);
  stack.PushClipRect(rect);

  flutter::EmbeddedViewParams embeddedViewParams(screenScaleMatrix, flutter::DlSize(10, 10), stack);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  gMockPlatformView.backgroundColor = UIColor.redColor;
  XCTAssertTrue([gMockPlatformView.superview.superview isKindOfClass:ChildClippingView.class]);
  ChildClippingView* childClippingView = (ChildClippingView*)gMockPlatformView.superview.superview;
  [flutterView addSubview:childClippingView];

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  /*
  clip 1                 clip 2
    2 3 4 5 6 7 8 9       2 3 4 5 6 7 8 9
  2 / - - - - \         2     + - - - - +
  3 |         |         3     |         |
  4 |         |         4     |         |
  5 |         |         5     |         |
  6 |         |         6     |         |
  7 \ - - - - /         7     + - - - - +

  Result should be the intersection of 2 clips
    2 3 4 5 6 7 8 9
  2     + - - \
  3     |     |
  4     |     |
  5     |     |
  6     |     |
  7     + - - /
  */
  CGRect clipping = CGRectMake(4, 2, 4, 6);
  for (int i = 0; i < 10; i++) {
    for (int j = 0; j < 10; j++) {
      CGPoint point = CGPointMake(i, j);
      int alpha = [self alphaOfPoint:CGPointMake(i, j) onView:flutterView];
      if (i == 7 && (j == 2 || j == 7)) {
        // Upper and lower right corners should be partially transparent.
        XCTAssert(0 < alpha && alpha < 255);
      } else if (
          // left
          (i == 4 && j >= 2 && j <= 7) ||
          // right
          (i == 7 && j >= 2 && j <= 7) ||
          // top
          (j == 2 && i >= 4 && i <= 7) ||
          // bottom
          (j == 7 && i >= 4 && i <= 7)) {
        // Since we are falling back to software rendering for this case
        // The edge pixels can be anti-aliased, so it may not be fully opaque.
        XCTAssert(alpha > 127);
      } else if ((i == 3 && j >= 1 && j <= 8) || (i == 8 && j >= 1 && j <= 8) ||
                 (j == 1 && i >= 3 && i <= 8) || (j == 8 && i >= 3 && i <= 8)) {
        // Since we are falling back to software rendering for this case
        // The edge pixels can be anti-aliased, so it may not be fully transparent.
        XCTAssert(alpha < 127);
      } else if (CGRectContainsPoint(clipping, point)) {
        // Other pixels inside clipping should be fully opaque.
        XCTAssertEqual(alpha, 255);
      } else {
        // Pixels outside clipping should be fully transparent.
        XCTAssertEqual(alpha, 0);
      }
    }
  }
}

- (void)testClipRRect_perCornerRadii {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id value) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 20, 20)];
  flutterPlatformViewsController.flutterView = flutterView;
  // Create embedded view params.
  flutter::MutatorsStack stack;

  // Layer tree always pushes a screen scale factor to the stack.
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  flutter::DlMatrix screenScaleMatrix = flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
  stack.PushTransform(screenScaleMatrix);

  // Push a clip rrect whose top left and bottom right corners are rounded, and whose other two
  // corners are square.
  flutter::DlRoundingRadii radii = {
      .top_left = flutter::DlSize(8, 8),
      .bottom_right = flutter::DlSize(4, 4),
  };
  flutter::DlRoundRect rrect =
      flutter::DlRoundRect::MakeRectRadii(flutter::DlRect::MakeXYWH(2, 2, 16, 16), radii);
  stack.PushClipRRect(rrect);

  flutter::EmbeddedViewParams embeddedViewParams(screenScaleMatrix, flutter::DlSize(20, 20), stack);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  gMockPlatformView.backgroundColor = UIColor.redColor;
  XCTAssertTrue([gMockPlatformView.superview.superview isKindOfClass:[ChildClippingView class]]);
  ChildClippingView* childClippingView = (ChildClippingView*)gMockPlatformView.superview.superview;
  [flutterView addSubview:childClippingView];

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  // Verify the pixels in the rounded corners are clipped.
  XCTAssertEqual([self alphaOfPoint:CGPointMake(2, 2) onView:flutterView], 0);
  XCTAssertNotEqual([self alphaOfPoint:CGPointMake(17, 17) onView:flutterView], 255);
  // Verify the top left corner has the larger radius, and the bottom right corner the smaller one.
  // A corner of radius 8 clips the pixel diagonally inward from the corner pixel, and a corner of
  // radius 4 doesn't.
  XCTAssertEqual([self alphaOfPoint:CGPointMake(3, 3) onView:flutterView], 0);
  XCTAssertGreaterThan([self alphaOfPoint:CGPointMake(16, 16) onView:flutterView], 0);
  // Verify the pixels in the square corners are not clipped.
  XCTAssertEqual([self alphaOfPoint:CGPointMake(17, 2) onView:flutterView], 255);
  XCTAssertEqual([self alphaOfPoint:CGPointMake(2, 17) onView:flutterView], 255);
  // Verify the centre of the clip rect is visible, and a pixel outside the clip rect is not.
  XCTAssertEqual([self alphaOfPoint:CGPointMake(10, 10) onView:flutterView], 255);
  XCTAssertEqual([self alphaOfPoint:CGPointMake(1, 1) onView:flutterView], 0);
}

- (void)testClipRRect_ellipticalRadii {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id value) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 20, 20)];
  flutterPlatformViewsController.flutterView = flutterView;
  // Create embedded view params.
  flutter::MutatorsStack stack;
  // Layer tree always pushes a screen scale factor to the stack.
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  flutter::DlMatrix screenScaleMatrix = flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
  stack.PushTransform(screenScaleMatrix);
  // Push a clip rrect whose corners are all 8 wide and 2 high.
  flutter::DlRoundRect rrect =
      flutter::DlRoundRect::MakeRectXY(flutter::DlRect::MakeXYWH(2, 2, 16, 16), 8, 2);
  stack.PushClipRRect(rrect);

  flutter::EmbeddedViewParams embeddedViewParams(screenScaleMatrix, flutter::DlSize(20, 20), stack);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  gMockPlatformView.backgroundColor = UIColor.redColor;
  XCTAssertTrue([gMockPlatformView.superview.superview isKindOfClass:[ChildClippingView class]]);
  ChildClippingView* childClippingView = (ChildClippingView*)gMockPlatformView.superview.superview;
  [flutterView addSubview:childClippingView];

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  // Verify the corners are wider than they are high.
  // The pixel to the right of the top left corner pixel is outside the corner's curve, and the
  // pixel below it is inside it. If the radii were swapped, it would be the other way round.
  XCTAssertLessThan([self alphaOfPoint:CGPointMake(3, 2) onView:flutterView],
                    [self alphaOfPoint:CGPointMake(2, 3) onView:flutterView]);
  // Verify the centre of the clip rect is visible, and a pixel outside the clip rect is not.
  XCTAssertEqual([self alphaOfPoint:CGPointMake(10, 10) onView:flutterView], 255);
  XCTAssertEqual([self alphaOfPoint:CGPointMake(1, 1) onView:flutterView], 0);
}

- (void)testClipPath {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
  flutterPlatformViewsController.flutterView = flutterView;
  // Create embedded view params
  flutter::MutatorsStack stack;
  // Layer tree always pushes a screen scale factor to the stack
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  flutter::DlMatrix screenScaleMatrix = flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
  stack.PushTransform(screenScaleMatrix);
  // Push a clip path
  flutter::DlPath path =
      flutter::DlPath::MakeRoundRectXY(flutter::DlRect::MakeXYWH(2, 2, 6, 6), 1, 1);
  stack.PushClipPath(path);

  flutter::EmbeddedViewParams embeddedViewParams(screenScaleMatrix, flutter::DlSize(10, 10), stack);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  gMockPlatformView.backgroundColor = UIColor.redColor;
  XCTAssertTrue([gMockPlatformView.superview.superview isKindOfClass:ChildClippingView.class]);
  ChildClippingView* childClippingView = (ChildClippingView*)gMockPlatformView.superview.superview;
  [flutterView addSubview:childClippingView];

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  /*
  ClippingMask          outterClipping
    2 3 4 5 6 7           2 3 4 5 6 7
  2 / - - - - \         2 + - - - - +
  3 |         |         3 |         |
  4 |         |         4 |         |
  5 |         |         5 |         |
  6 |         |         6 |         |
  7 \ - - - - /         7 + - - - - +

  innerClipping1        innerClipping2
    2 3 4 5 6 7           2 3 4 5 6 7
  2   + - - +           2
  3   |     |           3 + - - - - +
  4   |     |           4 |         |
  5   |     |           5 |         |
  6   |     |           6 + - - - - +
  7   + - - +           7
  */
  CGRect innerClipping1 = CGRectMake(3, 2, 4, 6);
  CGRect innerClipping2 = CGRectMake(2, 3, 6, 4);
  CGRect outterClipping = CGRectMake(2, 2, 6, 6);
  for (int i = 0; i < 10; i++) {
    for (int j = 0; j < 10; j++) {
      CGPoint point = CGPointMake(i, j);
      int alpha = [self alphaOfPoint:CGPointMake(i, j) onView:flutterView];
      if (CGRectContainsPoint(innerClipping1, point) ||
          CGRectContainsPoint(innerClipping2, point)) {
        // Pixels inside either of the 2 inner clippings should be fully opaque.
        XCTAssertEqual(alpha, 255);
      } else if (CGRectContainsPoint(outterClipping, point)) {
        // Corner pixels (i.e. (2, 2), (2, 7), (7, 2) and (7, 7)) should be partially transparent.
        XCTAssert(0 < alpha && alpha < 255);
      } else {
        // Pixels outside outterClipping should be fully transparent.
        XCTAssertEqual(alpha, 0);
      }
    }
  }
}

- (void)testClipPath_multipleClips {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
  flutterPlatformViewsController.flutterView = flutterView;
  // Create embedded view params
  flutter::MutatorsStack stack;
  // Layer tree always pushes a screen scale factor to the stack
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  flutter::DlMatrix screenScaleMatrix = flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
  stack.PushTransform(screenScaleMatrix);
  // Push a clip path
  flutter::DlPath path =
      flutter::DlPath::MakeRoundRectXY(flutter::DlRect::MakeXYWH(2, 2, 6, 6), 1, 1);
  stack.PushClipPath(path);
  // Push a clip rect
  flutter::DlRect rect = flutter::DlRect::MakeXYWH(4, 2, 6, 6);
  stack.PushClipRect(rect);

  flutter::EmbeddedViewParams embeddedViewParams(screenScaleMatrix, flutter::DlSize(10, 10), stack);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  gMockPlatformView.backgroundColor = UIColor.redColor;
  XCTAssertTrue([gMockPlatformView.superview.superview isKindOfClass:ChildClippingView.class]);
  ChildClippingView* childClippingView = (ChildClippingView*)gMockPlatformView.superview.superview;
  [flutterView addSubview:childClippingView];

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  /*
  clip 1                 clip 2
    2 3 4 5 6 7 8 9       2 3 4 5 6 7 8 9
  2 / - - - - \         2     + - - - - +
  3 |         |         3     |         |
  4 |         |         4     |         |
  5 |         |         5     |         |
  6 |         |         6     |         |
  7 \ - - - - /         7     + - - - - +

  Result should be the intersection of 2 clips
    2 3 4 5 6 7 8 9
  2     + - - \
  3     |     |
  4     |     |
  5     |     |
  6     |     |
  7     + - - /
  */
  CGRect clipping = CGRectMake(4, 2, 4, 6);
  for (int i = 0; i < 10; i++) {
    for (int j = 0; j < 10; j++) {
      CGPoint point = CGPointMake(i, j);
      int alpha = [self alphaOfPoint:CGPointMake(i, j) onView:flutterView];
      if (i == 7 && (j == 2 || j == 7)) {
        // Upper and lower right corners should be partially transparent.
        XCTAssert(0 < alpha && alpha < 255);
      } else if (
          // left
          (i == 4 && j >= 2 && j <= 7) ||
          // right
          (i == 7 && j >= 2 && j <= 7) ||
          // top
          (j == 2 && i >= 4 && i <= 7) ||
          // bottom
          (j == 7 && i >= 4 && i <= 7)) {
        // Since we are falling back to software rendering for this case
        // The edge pixels can be anti-aliased, so it may not be fully opaque.
        XCTAssert(alpha > 127);
      } else if ((i == 3 && j >= 1 && j <= 8) || (i == 8 && j >= 1 && j <= 8) ||
                 (j == 1 && i >= 3 && i <= 8) || (j == 8 && i >= 3 && i <= 8)) {
        // Since we are falling back to software rendering for this case
        // The edge pixels can be anti-aliased, so it may not be fully transparent.
        XCTAssert(alpha < 127);
      } else if (CGRectContainsPoint(clipping, point)) {
        // Other pixels inside clipping should be fully opaque.
        XCTAssertEqual(alpha, 255);
      } else {
        // Pixels outside clipping should be fully transparent.
        XCTAssertEqual(alpha, 0);
      }
    }
  }
}

- (void)testSetFlutterViewControllerAfterCreateCanStillDispatchTouchEvents {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  FlutterTouchInterceptingView* touchInterceptorView = FindTouchInterceptingView(gMockPlatformView);
  XCTAssertNotNil(touchInterceptorView);

  UIGestureRecognizer* forwardGectureRecognizer =
      FindForwardingGestureRecognizer(touchInterceptorView);

  // Before setting flutter view controller, events are not dispatched.
  NSSet* touches1 = [[NSSet alloc] init];
  id event1 = OCMClassMock([UIEvent class]);
  id flutterViewController = OCMClassMock([FlutterViewController class]);
  [forwardGectureRecognizer touchesBegan:touches1 withEvent:event1];
  OCMReject([flutterViewController touchesBegan:touches1 withEvent:event1]);

  // Set flutter view controller allows events to be dispatched.
  NSSet* touches2 = [[NSSet alloc] init];
  id event2 = OCMClassMock([UIEvent class]);
  flutterPlatformViewsController.flutterViewController = flutterViewController;
  [forwardGectureRecognizer touchesBegan:touches2 withEvent:event2];
  OCMVerify([flutterViewController touchesBegan:touches2 withEvent:event2]);
}

- (void)testSetFlutterViewControllerInTheMiddleOfTouchEventShouldStillAllowGesturesToBeHandled {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  FlutterTouchInterceptingView* touchInterceptorView = FindTouchInterceptingView(gMockPlatformView);
  XCTAssertNotNil(touchInterceptorView);

  UIGestureRecognizer* forwardGectureRecognizer =
      FindForwardingGestureRecognizer(touchInterceptorView);
  id flutterViewController = OCMClassMock([FlutterViewController class]);
  {
    // ***** Sequence 1, finishing touch event with touchEnded ***** //
    flutterPlatformViewsController.flutterViewController = flutterViewController;

    NSSet* touches1 = [[NSSet alloc] init];
    id event1 = OCMClassMock([UIEvent class]);
    [forwardGectureRecognizer touchesBegan:touches1 withEvent:event1];
    OCMVerify([flutterViewController touchesBegan:touches1 withEvent:event1]);

    flutterPlatformViewsController.flutterViewController = nil;

    // Allow the touch events to finish
    NSSet* touches2 = [[NSSet alloc] init];
    id event2 = OCMClassMock([UIEvent class]);
    [forwardGectureRecognizer touchesMoved:touches2 withEvent:event2];
    OCMVerify([flutterViewController touchesMoved:touches2 withEvent:event2]);

    NSSet* touches3 = [[NSSet alloc] init];
    id event3 = OCMClassMock([UIEvent class]);
    [forwardGectureRecognizer touchesEnded:touches3 withEvent:event3];
    OCMVerify([flutterViewController touchesEnded:touches3 withEvent:event3]);

    // Now the 2nd touch sequence should not be allowed.
    NSSet* touches4 = [[NSSet alloc] init];
    id event4 = OCMClassMock([UIEvent class]);
    [forwardGectureRecognizer touchesBegan:touches4 withEvent:event4];
    OCMReject([flutterViewController touchesBegan:touches4 withEvent:event4]);

    NSSet* touches5 = [[NSSet alloc] init];
    id event5 = OCMClassMock([UIEvent class]);
    [forwardGectureRecognizer touchesEnded:touches5 withEvent:event5];
    OCMReject([flutterViewController touchesEnded:touches5 withEvent:event5]);
  }

  {
    // ***** Sequence 2, finishing touch event with touchCancelled ***** //
    flutterPlatformViewsController.flutterViewController = flutterViewController;

    NSSet* touches1 = [[NSSet alloc] init];
    id event1 = OCMClassMock([UIEvent class]);
    [forwardGectureRecognizer touchesBegan:touches1 withEvent:event1];
    OCMVerify([flutterViewController touchesBegan:touches1 withEvent:event1]);

    flutterPlatformViewsController.flutterViewController = nil;

    // Allow the touch events to finish
    NSSet* touches2 = [[NSSet alloc] init];
    id event2 = OCMClassMock([UIEvent class]);
    [forwardGectureRecognizer touchesMoved:touches2 withEvent:event2];
    OCMVerify([flutterViewController touchesMoved:touches2 withEvent:event2]);

    NSSet* touches3 = [[NSSet alloc] init];
    id event3 = OCMClassMock([UIEvent class]);
    [forwardGectureRecognizer touchesCancelled:touches3 withEvent:event3];
    OCMVerify([flutterViewController forceTouchesCancelled:touches3]);

    // Now the 2nd touch sequence should not be allowed.
    NSSet* touches4 = [[NSSet alloc] init];
    id event4 = OCMClassMock([UIEvent class]);
    [forwardGectureRecognizer touchesBegan:touches4 withEvent:event4];
    OCMReject([flutterViewController touchesBegan:touches4 withEvent:event4]);

    NSSet* touches5 = [[NSSet alloc] init];
    id event5 = OCMClassMock([UIEvent class]);
    [forwardGectureRecognizer touchesEnded:touches5 withEvent:event5];
    OCMReject([flutterViewController touchesEnded:touches5 withEvent:event5]);
  }

  [flutterPlatformViewsController reset];
}

- (void)
    testSetFlutterViewControllerInTheMiddleOfTouchEventAllowsTheNewControllerToHandleSecondTouchSequence {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  FlutterTouchInterceptingView* touchInterceptorView = FindTouchInterceptingView(gMockPlatformView);
  XCTAssertNotNil(touchInterceptorView);

  UIGestureRecognizer* forwardGectureRecognizer =
      FindForwardingGestureRecognizer(touchInterceptorView);
  id flutterViewController = OCMClassMock([FlutterViewController class]);
  flutterPlatformViewsController.flutterViewController = flutterViewController;

  // The touches in this sequence requires 1 touch object, we always create the NSSet with one item.
  NSSet* touches1 = [NSSet setWithObject:@1];
  id event1 = OCMClassMock([UIEvent class]);
  [forwardGectureRecognizer touchesBegan:touches1 withEvent:event1];
  OCMVerify([flutterViewController touchesBegan:touches1 withEvent:event1]);

  FlutterViewController* flutterViewController2 = OCMClassMock([FlutterViewController class]);
  flutterPlatformViewsController.flutterViewController = flutterViewController2;

  // Touch events should still send to the old FlutterViewController if FlutterViewController
  // is updated in between.
  NSSet* touches2 = [NSSet setWithObject:@1];
  id event2 = OCMClassMock([UIEvent class]);
  [forwardGectureRecognizer touchesBegan:touches2 withEvent:event2];
  OCMVerify([flutterViewController touchesBegan:touches2 withEvent:event2]);
  OCMReject([flutterViewController2 touchesBegan:touches2 withEvent:event2]);

  NSSet* touches3 = [NSSet setWithObject:@1];
  id event3 = OCMClassMock([UIEvent class]);
  [forwardGectureRecognizer touchesMoved:touches3 withEvent:event3];
  OCMVerify([flutterViewController touchesMoved:touches3 withEvent:event3]);
  OCMReject([flutterViewController2 touchesMoved:touches3 withEvent:event3]);

  NSSet* touches4 = [NSSet setWithObject:@1];
  id event4 = OCMClassMock([UIEvent class]);
  [forwardGectureRecognizer touchesEnded:touches4 withEvent:event4];
  OCMVerify([flutterViewController touchesEnded:touches4 withEvent:event4]);
  OCMReject([flutterViewController2 touchesEnded:touches4 withEvent:event4]);

  NSSet* touches5 = [NSSet setWithObject:@1];
  id event5 = OCMClassMock([UIEvent class]);
  [forwardGectureRecognizer touchesEnded:touches5 withEvent:event5];
  OCMVerify([flutterViewController touchesEnded:touches5 withEvent:event5]);
  OCMReject([flutterViewController2 touchesEnded:touches5 withEvent:event5]);

  // Now the 2nd touch sequence should go to the new FlutterViewController

  NSSet* touches6 = [NSSet setWithObject:@1];
  id event6 = OCMClassMock([UIEvent class]);
  [forwardGectureRecognizer touchesBegan:touches6 withEvent:event6];
  OCMVerify([flutterViewController2 touchesBegan:touches6 withEvent:event6]);
  OCMReject([flutterViewController touchesBegan:touches6 withEvent:event6]);

  // Allow the touch events to finish
  NSSet* touches7 = [NSSet setWithObject:@1];
  id event7 = OCMClassMock([UIEvent class]);
  [forwardGectureRecognizer touchesMoved:touches7 withEvent:event7];
  OCMVerify([flutterViewController2 touchesMoved:touches7 withEvent:event7]);
  OCMReject([flutterViewController touchesMoved:touches7 withEvent:event7]);

  NSSet* touches8 = [NSSet setWithObject:@1];
  id event8 = OCMClassMock([UIEvent class]);
  [forwardGectureRecognizer touchesEnded:touches8 withEvent:event8];
  OCMVerify([flutterViewController2 touchesEnded:touches8 withEvent:event8]);
  OCMReject([flutterViewController touchesEnded:touches8 withEvent:event8]);

  [flutterPlatformViewsController reset];
}

- (void)testFlutterPlatformViewTouchesCancelledEventAreForcedToBeCancelled {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  FlutterTouchInterceptingView* touchInterceptorView = FindTouchInterceptingView(gMockPlatformView);
  XCTAssertNotNil(touchInterceptorView);

  UIGestureRecognizer* forwardGectureRecognizer =
      FindForwardingGestureRecognizer(touchInterceptorView);
  id flutterViewController = OCMClassMock([FlutterViewController class]);
  flutterPlatformViewsController.flutterViewController = flutterViewController;

  NSSet* touches1 = [NSSet setWithObject:@1];
  id event1 = OCMClassMock([UIEvent class]);
  [forwardGectureRecognizer touchesBegan:touches1 withEvent:event1];

  [forwardGectureRecognizer touchesCancelled:touches1 withEvent:event1];
  OCMVerify([flutterViewController forceTouchesCancelled:touches1]);

  [flutterPlatformViewsController reset];
}

- (void)testFlutterPlatformViewTouchesEndedOrTouchesCancelledEventDoesNotFailTheGestureRecognizer {
  // This test verifies a workaround for an Apple bug (flutter/flutter#136244) where the gesture
  // recognizer gets stuck at UIGestureRecognizerStateFailed. Apple fixed this bug in iOS 26,
  // so the workaround (and this test) is no longer needed on iOS 26+.
  // See: https://github.com/flutter/flutter/issues/179907
  if (@available(iOS 26.0, *)) {
    return;
  }

  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  FlutterTouchInterceptingView* touchInterceptorView = FindTouchInterceptingView(gMockPlatformView);
  XCTAssertNotNil(touchInterceptorView);

  __block UIGestureRecognizer* forwardGestureRecognizer =
      FindForwardingGestureRecognizer(touchInterceptorView);
  id flutterViewController = OCMClassMock([FlutterViewController class]);
  flutterPlatformViewsController.flutterViewController = flutterViewController;

  NSSet* touches1 = [NSSet setWithObject:@1];
  id event1 = OCMClassMock([UIEvent class]);
  XCTAssert(forwardGestureRecognizer.state == UIGestureRecognizerStatePossible,
            @"Forwarding gesture recognizer must start with possible state.");
  [forwardGestureRecognizer touchesBegan:touches1 withEvent:event1];
  [forwardGestureRecognizer touchesEnded:touches1 withEvent:event1];
  XCTAssert(forwardGestureRecognizer.state == UIGestureRecognizerStateFailed,
            @"Forwarding gesture recognizer must end with failed state.");

  XCTestExpectation* touchEndedExpectation =
      [self expectationWithDescription:@"Wait for gesture recognizer's state change."];
  dispatch_async(dispatch_get_main_queue(), ^{
    // Re-query forward gesture recognizer since it's recreated.
    forwardGestureRecognizer = FindForwardingGestureRecognizer(touchInterceptorView);
    XCTAssert(forwardGestureRecognizer.state == UIGestureRecognizerStatePossible,
              @"Forwarding gesture recognizer must be reset to possible state.");
    [touchEndedExpectation fulfill];
  });
  [self waitForExpectationsWithTimeout:30 handler:nil];

  XCTAssert(forwardGestureRecognizer.state == UIGestureRecognizerStatePossible,
            @"Forwarding gesture recognizer must start with possible state.");
  [forwardGestureRecognizer touchesBegan:touches1 withEvent:event1];
  [forwardGestureRecognizer touchesCancelled:touches1 withEvent:event1];
  XCTAssert(forwardGestureRecognizer.state == UIGestureRecognizerStateFailed,
            @"Forwarding gesture recognizer must end with failed state.");
  XCTestExpectation* touchCancelledExpectation =
      [self expectationWithDescription:@"Wait for gesture recognizer's state change."];
  dispatch_async(dispatch_get_main_queue(), ^{
    // Re-query forward gesture recognizer since it's recreated.
    forwardGestureRecognizer = FindForwardingGestureRecognizer(touchInterceptorView);
    XCTAssert(forwardGestureRecognizer.state == UIGestureRecognizerStatePossible,
              @"Forwarding gesture recognizer must be reset to possible state.");
    [touchCancelledExpectation fulfill];
  });
  [self waitForExpectationsWithTimeout:30 handler:nil];

  [flutterPlatformViewsController reset];
}

- (void)
    testFlutterPlatformViewBlockGestureUnderEagerPolicyShouldRemoveAndAddBackDelayingRecognizerForWebView {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockWebViewFactory* factory =
      [[FlutterPlatformViewsTestMockWebViewFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockWebView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockWebView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  FlutterTouchInterceptingView* touchInterceptorView = FindTouchInterceptingView(gMockPlatformView);
  XCTAssertNotNil(touchInterceptorView);

  XCTAssert(touchInterceptorView.gestureRecognizers.count == 2);
  UIGestureRecognizer* delayingRecognizer = touchInterceptorView.gestureRecognizers[0];
  UIGestureRecognizer* forwardingRecognizer = touchInterceptorView.gestureRecognizers[1];

  XCTAssert([delayingRecognizer isKindOfClass:[FlutterDelayingGestureRecognizer class]]);
  XCTAssert([forwardingRecognizer isKindOfClass:[ForwardingGestureRecognizer class]]);

  [touchInterceptorView blockGesture];

  BOOL shouldReAddDelayingRecognizer = NO;
  if (@available(iOS 26.0, *)) {
    // We use a different workaround for iOS 26 and it is tested separately.
    // See:
    // testFlutterPlatformViewBlockGestureUnderEagerPolicyShouldDisableAndReEnableTouchEventsGestureRecognizerForSimpleWebView.
  } else if (@available(iOS 18.2, *)) {
    shouldReAddDelayingRecognizer = YES;
  }
  if (shouldReAddDelayingRecognizer) {
    // Since we remove and add back delayingRecognizer, it would be reordered to the last.
    XCTAssertEqual(touchInterceptorView.gestureRecognizers[0], forwardingRecognizer);
    XCTAssertEqual(touchInterceptorView.gestureRecognizers[1], delayingRecognizer);
  } else {
    XCTAssertEqual(touchInterceptorView.gestureRecognizers[0], delayingRecognizer);
    XCTAssertEqual(touchInterceptorView.gestureRecognizers[1], forwardingRecognizer);
  }
}

- (void)
    testFlutterPlatformViewBlockGestureUnderEagerPolicyShouldRemoveAndAddBackDelayingRecognizerForWrapperWebView {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockWrapperWebViewFactory* factory =
      [[FlutterPlatformViewsTestMockWrapperWebViewFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockWrapperWebView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall
                       methodCallWithMethodName:@"create"
                                      arguments:@{
                                        @"id" : @2,
                                        @"viewType" : @"MockWrapperWebView",
                                        @"gestureBlockingPolicy" : @"fallbackToPluginDefault"
                                      }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  FlutterTouchInterceptingView* touchInterceptorView = FindTouchInterceptingView(gMockPlatformView);
  XCTAssertNotNil(touchInterceptorView);

  XCTAssert(touchInterceptorView.gestureRecognizers.count == 2);
  UIGestureRecognizer* delayingRecognizer = touchInterceptorView.gestureRecognizers[0];
  UIGestureRecognizer* forwardingRecognizer = touchInterceptorView.gestureRecognizers[1];

  XCTAssert([delayingRecognizer isKindOfClass:[FlutterDelayingGestureRecognizer class]]);
  XCTAssert([forwardingRecognizer isKindOfClass:[ForwardingGestureRecognizer class]]);

  [touchInterceptorView blockGesture];

  BOOL shouldReAddDelayingRecognizer = NO;
  if (@available(iOS 26.0, *)) {
    // We use a different workaround for iOS 26 and it is tested separately.
    // See:
    // testFlutterPlatformViewBlockGestureUnderEagerPolicyShouldDisableAndReEnableTouchEventsGestureRecognizerForSimpleWebView.
  } else if (@available(iOS 18.2, *)) {
    shouldReAddDelayingRecognizer = YES;
  }
  if (shouldReAddDelayingRecognizer) {
    // Since we remove and add back delayingRecognizer, it would be reordered to the last.
    XCTAssertEqual(touchInterceptorView.gestureRecognizers[0], forwardingRecognizer);
    XCTAssertEqual(touchInterceptorView.gestureRecognizers[1], delayingRecognizer);
  } else {
    XCTAssertEqual(touchInterceptorView.gestureRecognizers[0], delayingRecognizer);
    XCTAssertEqual(touchInterceptorView.gestureRecognizers[1], forwardingRecognizer);
  }
}

- (void)
    testFlutterPlatformViewBlockGestureUnderEagerPolicyShouldRemoveAndAddBackDelayingRecognizerForNestedWrapperWebView {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockNestedWrapperWebViewFactory* factory =
      [[FlutterPlatformViewsTestMockNestedWrapperWebViewFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockNestedWrapperWebView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockNestedWrapperWebView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  FlutterTouchInterceptingView* touchInterceptorView = FindTouchInterceptingView(gMockPlatformView);
  XCTAssertNotNil(touchInterceptorView);

  XCTAssert(touchInterceptorView.gestureRecognizers.count == 2);
  UIGestureRecognizer* delayingRecognizer = touchInterceptorView.gestureRecognizers[0];
  UIGestureRecognizer* forwardingRecognizer = touchInterceptorView.gestureRecognizers[1];

  XCTAssert([delayingRecognizer isKindOfClass:[FlutterDelayingGestureRecognizer class]]);
  XCTAssert([forwardingRecognizer isKindOfClass:[ForwardingGestureRecognizer class]]);

  [touchInterceptorView blockGesture];

  BOOL shouldReAddDelayingRecognizer = NO;
  if (@available(iOS 26.0, *)) {
    // We use a different workaround for iOS 26 and it is tested separately.
    // See:
    // testFlutterPlatformViewBlockGestureUnderEagerPolicyShouldDisableAndReEnableTouchEventsGestureRecognizerForSimpleWebView.
  } else if (@available(iOS 18.2, *)) {
    shouldReAddDelayingRecognizer = YES;
  }
  if (shouldReAddDelayingRecognizer) {
    // Since we remove and add back delayingRecognizer, it would be reordered to the last.
    XCTAssertEqual(touchInterceptorView.gestureRecognizers[0], forwardingRecognizer);
    XCTAssertEqual(touchInterceptorView.gestureRecognizers[1], delayingRecognizer);
  } else {
    XCTAssertEqual(touchInterceptorView.gestureRecognizers[0], delayingRecognizer);
    XCTAssertEqual(touchInterceptorView.gestureRecognizers[1], forwardingRecognizer);
  }
}

- (void)
    testFlutterPlatformViewBlockGestureUnderEagerPolicyShouldNotRemoveAndAddBackDelayingRecognizerForNonWebView {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  FlutterTouchInterceptingView* touchInterceptorView = FindTouchInterceptingView(gMockPlatformView);
  XCTAssertNotNil(touchInterceptorView);

  XCTAssert(touchInterceptorView.gestureRecognizers.count == 2);
  UIGestureRecognizer* delayingRecognizer = touchInterceptorView.gestureRecognizers[0];
  UIGestureRecognizer* forwardingRecognizer = touchInterceptorView.gestureRecognizers[1];

  XCTAssert([delayingRecognizer isKindOfClass:[FlutterDelayingGestureRecognizer class]]);
  XCTAssert([forwardingRecognizer isKindOfClass:[ForwardingGestureRecognizer class]]);

  [touchInterceptorView blockGesture];

  XCTAssertEqual(touchInterceptorView.gestureRecognizers[0], delayingRecognizer);
  XCTAssertEqual(touchInterceptorView.gestureRecognizers[1], forwardingRecognizer);
}

- (void)
    testFlutterPlatformViewBlockGestureUnderEagerPolicyShouldDisableAndReEnableTouchEventsGestureRecognizerForSimpleWebView {
  if (@available(iOS 26.4, *)) {
    // Skip workaround as this non-tappable web view bug has been fixed on iOS 26.4.
  } else if (@available(iOS 26.0, *)) {
    FlutterPlatformViewsController* flutterPlatformViewsController =
        CreateTestPlatformViewsController(self.name);
    FlutterPlatformViewsTestMockWebViewFactory* factory =
        [[FlutterPlatformViewsTestMockWebViewFactory alloc] init];
    [flutterPlatformViewsController
                     registerViewFactory:factory
                                  withId:@"MockWebView"
        gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
    FlutterResult result = ^(id result) {
    };
    [flutterPlatformViewsController
        onMethodCall:[FlutterMethodCall
                         methodCallWithMethodName:@"create"
                                        arguments:@{
                                          @"id" : @2,
                                          @"viewType" : @"MockWebView",
                                          @"gestureBlockingPolicy" : @"fallbackToPluginDefault"
                                        }]
              result:result];

    XCTAssertNotNil(gMockPlatformView);

    FlutterTouchInterceptingView* touchInterceptorView =
        FindTouchInterceptingView(gMockPlatformView);
    XCTAssertNotNil(touchInterceptorView);

    /*
      Simple Web View at root, with [*] indicating views containing
      MockTouchEventsGestureRecognizer.

      Root (Web View) [*]
        ├── Child 1
        └── Child 2
              ├── Child 2.1
              └── Child 2.2 [*]
    */

    UIView* root = gMockPlatformView;
    root.gestureRecognizers = nil;
    for (UIView* subview in root.subviews) {
      [subview removeFromSuperview];
    }

    MockGestureRecognizer* normalRecognizer0 = [[MockGestureRecognizer alloc] init];
    [root addGestureRecognizer:normalRecognizer0];

    UIView* child1 = [[UIView alloc] init];
    [root addSubview:child1];
    MockGestureRecognizer* normalRecognizer1 = [[MockGestureRecognizer alloc] init];
    [child1 addGestureRecognizer:normalRecognizer1];

    UIView* child2 = [[UIView alloc] init];
    [root addSubview:child2];
    MockGestureRecognizer* normalRecognizer2 = [[MockGestureRecognizer alloc] init];
    [child2 addGestureRecognizer:normalRecognizer2];

    UIView* child2_1 = [[UIView alloc] init];
    [child2 addSubview:child2_1];
    MockGestureRecognizer* normalRecognizer2_1 = [[MockGestureRecognizer alloc] init];
    [child2_1 addGestureRecognizer:normalRecognizer2_1];

    UIView* child2_2 = [[UIView alloc] init];
    [child2 addSubview:child2_2];
    MockGestureRecognizer* normalRecognizer2_2 = [[MockGestureRecognizer alloc] init];
    [child2_2 addGestureRecognizer:normalRecognizer2_2];

    // Add the target recognizer at root & child2_2.
    MockTouchEventsGestureRecognizer* targetRecognizer0 =
        [[MockTouchEventsGestureRecognizer alloc] init];
    [root addGestureRecognizer:targetRecognizer0];

    MockTouchEventsGestureRecognizer* targetRecognizer2_2 =
        [[MockTouchEventsGestureRecognizer alloc] init];
    [child2_2 addGestureRecognizer:targetRecognizer2_2];

    [touchInterceptorView blockGesture];

    NSArray* normalRecognizers = @[
      normalRecognizer0, normalRecognizer1, normalRecognizer2, normalRecognizer2_1,
      normalRecognizer2_2
    ];

    NSArray* targetRecognizers = @[ targetRecognizer0, targetRecognizer2_2 ];

    NSArray* expectedEmptyHistory = @[];
    NSArray* expectedToggledHistory = @[ @NO, @YES ];

    for (MockGestureRecognizer* recognizer in normalRecognizers) {
      XCTAssertEqualObjects(recognizer.toggleHistory, expectedEmptyHistory);
    }
    for (MockGestureRecognizer* recognizer in targetRecognizers) {
      XCTAssertEqualObjects(recognizer.toggleHistory, expectedToggledHistory);
    }
  }
}

- (void)
    testFlutterPlatformViewBlockGestureUnderEagerPolicyShouldDisableAndReEnableTouchEventsGestureRecognizerForMultipleWebViewInDifferentBranches {
  if (@available(iOS 26.4, *)) {
    // Skip workaround as this non-tappable web view bug has been fixed on iOS 26.4.
  } else if (@available(iOS 26.0, *)) {
    FlutterPlatformViewsController* flutterPlatformViewsController =
        CreateTestPlatformViewsController(self.name);
    FlutterPlatformViewsTestMockWrapperWebViewFactory* factory =
        [[FlutterPlatformViewsTestMockWrapperWebViewFactory alloc] init];
    [flutterPlatformViewsController
                     registerViewFactory:factory
                                  withId:@"MockWrapperWebView"
        gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
    FlutterResult result = ^(id result) {
    };
    [flutterPlatformViewsController
        onMethodCall:[FlutterMethodCall
                         methodCallWithMethodName:@"create"
                                        arguments:@{
                                          @"id" : @2,
                                          @"viewType" : @"MockWrapperWebView",
                                          @"gestureBlockingPolicy" : @"fallbackToPluginDefault"
                                        }]
              result:result];

    XCTAssertNotNil(gMockPlatformView);

    FlutterTouchInterceptingView* touchInterceptorView =
        FindTouchInterceptingView(gMockPlatformView);
    XCTAssertNotNil(touchInterceptorView);

    /*
      Platform View with Multiple Web Views in different branches, with [*] indicating views
      containing MockTouchEventsGestureRecognizer.

      Root (Platform View)
        ├── Child 1
        ├── Child 2 (Web View)
        |       ├── Child 2.1
        |       └── Child 2.2 [*]
        └── Child 3
                └── Child 3.1 (Web View)
                        ├── Child 3.1.1
                        └── Child 3.1.2 [*]
      */

    UIView* root = gMockPlatformView;
    for (UIView* subview in root.subviews) {
      [subview removeFromSuperview];
    }

    MockGestureRecognizer* normalRecognizer0 = [[MockGestureRecognizer alloc] init];
    [root addGestureRecognizer:normalRecognizer0];

    UIView* child1 = [[UIView alloc] init];
    [root addSubview:child1];
    MockGestureRecognizer* normalRecognizer1 = [[MockGestureRecognizer alloc] init];
    [child1 addGestureRecognizer:normalRecognizer1];

    UIView* child2 = [[WKWebView alloc] init];
    child2.gestureRecognizers = nil;
    for (UIView* subview in child2.subviews) {
      [subview removeFromSuperview];
    }
    [root addSubview:child2];
    MockGestureRecognizer* normalRecognizer2 = [[MockGestureRecognizer alloc] init];
    [child2 addGestureRecognizer:normalRecognizer2];

    UIView* child2_1 = [[UIView alloc] init];
    [child2 addSubview:child2_1];
    MockGestureRecognizer* normalRecognizer2_1 = [[MockGestureRecognizer alloc] init];
    [child2_1 addGestureRecognizer:normalRecognizer2_1];

    UIView* child2_2 = [[UIView alloc] init];
    [child2 addSubview:child2_2];
    MockGestureRecognizer* normalRecognizer2_2 = [[MockGestureRecognizer alloc] init];
    [child2_2 addGestureRecognizer:normalRecognizer2_2];

    UIView* child3 = [[UIView alloc] init];
    [root addSubview:child3];
    MockGestureRecognizer* normalRecognizer3 = [[MockGestureRecognizer alloc] init];
    [child3 addGestureRecognizer:normalRecognizer3];

    UIView* child3_1 = [[WKWebView alloc] init];
    child3_1.gestureRecognizers = nil;
    for (UIView* subview in child3_1.subviews) {
      [subview removeFromSuperview];
    }
    [child3 addSubview:child3_1];
    MockGestureRecognizer* normalRecognizer3_1 = [[MockGestureRecognizer alloc] init];
    [child3_1 addGestureRecognizer:normalRecognizer3_1];

    UIView* child3_1_1 = [[UIView alloc] init];
    [child3_1 addSubview:child3_1_1];
    MockGestureRecognizer* normalRecognizer3_1_1 = [[MockGestureRecognizer alloc] init];
    [child3_1_1 addGestureRecognizer:normalRecognizer3_1_1];

    UIView* child3_1_2 = [[UIView alloc] init];
    [child3_1 addSubview:child3_1_2];
    MockGestureRecognizer* normalRecognizer3_1_2 = [[MockGestureRecognizer alloc] init];
    [child3_1_2 addGestureRecognizer:normalRecognizer3_1_2];

    // Add the target recognizer at child2_2 & child3_1_2

    MockTouchEventsGestureRecognizer* targetRecognizer2_2 =
        [[MockTouchEventsGestureRecognizer alloc] init];
    [child2_2 addGestureRecognizer:targetRecognizer2_2];

    MockTouchEventsGestureRecognizer* targetRecognizer3_1_2 =
        [[MockTouchEventsGestureRecognizer alloc] init];
    [child3_1_2 addGestureRecognizer:targetRecognizer3_1_2];

    [touchInterceptorView blockGesture];

    NSArray* normalRecognizers = @[
      normalRecognizer0, normalRecognizer1, normalRecognizer2, normalRecognizer2_1,
      normalRecognizer2_2, normalRecognizer3, normalRecognizer3_1, normalRecognizer3_1_1,
      normalRecognizer3_1_2
    ];
    NSArray* targetRecognizers = @[ targetRecognizer2_2, targetRecognizer3_1_2 ];

    NSArray* expectedEmptyHistory = @[];
    NSArray* expectedToggledHistory = @[ @NO, @YES ];

    for (MockGestureRecognizer* recognizer in normalRecognizers) {
      XCTAssertEqualObjects(recognizer.toggleHistory, expectedEmptyHistory);
    }

    for (MockGestureRecognizer* recognizer in targetRecognizers) {
      XCTAssertEqualObjects(recognizer.toggleHistory, expectedToggledHistory);
    }
  }
}

- (void)
    testFlutterPlatformViewBlockGestureUnderEagerPolicyShouldDisableAndReEnableTouchEventsGestureRecognizerForNestedMultipleWebView {
  if (@available(iOS 26.4, *)) {
    // Skip workaround as this non-tappable web view bug has been fixed on iOS 26.4.
  } else if (@available(iOS 26.0, *)) {
    FlutterPlatformViewsController* flutterPlatformViewsController =
        CreateTestPlatformViewsController(self.name);
    FlutterPlatformViewsTestMockWebViewFactory* factory =
        [[FlutterPlatformViewsTestMockWebViewFactory alloc] init];
    [flutterPlatformViewsController
                     registerViewFactory:factory
                                  withId:@"MockWebView"
        gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
    FlutterResult result = ^(id result) {
    };
    [flutterPlatformViewsController
        onMethodCall:[FlutterMethodCall
                         methodCallWithMethodName:@"create"
                                        arguments:@{
                                          @"id" : @2,
                                          @"viewType" : @"MockWebView",
                                          @"gestureBlockingPolicy" : @"fallbackToPluginDefault"
                                        }]
              result:result];

    XCTAssertNotNil(gMockPlatformView);

    FlutterTouchInterceptingView* touchInterceptorView =
        FindTouchInterceptingView(gMockPlatformView);
    XCTAssertNotNil(touchInterceptorView);

    /*
      Platform View with nested web views, with [*] indicating views containing
    MockTouchEventsGestureRecognizer.

    Root (Web View)
      ├── Child 1
      ├── Child 2
      |     ├── Child 2.1
      |     └── Child 2.2 [*]
      └── Child 3
            └── Child 3.1 (Another Web View)
                  └── Child 3.1.1
                  └── Child 3.1.2
                        ├── Child 3.1.2.1
                        └── Child 3.1.2.2 [*]
      */

    UIView* root = gMockPlatformView;
    root.gestureRecognizers = nil;
    for (UIView* subview in root.subviews) {
      [subview removeFromSuperview];
    }

    MockGestureRecognizer* normalRecognizer0 = [[MockGestureRecognizer alloc] init];
    [root addGestureRecognizer:normalRecognizer0];

    UIView* child1 = [[UIView alloc] init];
    [root addSubview:child1];
    MockGestureRecognizer* normalRecognizer1 = [[MockGestureRecognizer alloc] init];
    [child1 addGestureRecognizer:normalRecognizer1];

    UIView* child2 = [[UIView alloc] init];
    [root addSubview:child2];
    MockGestureRecognizer* normalRecognizer2 = [[MockGestureRecognizer alloc] init];
    [child2 addGestureRecognizer:normalRecognizer2];

    UIView* child2_1 = [[UIView alloc] init];
    [child2 addSubview:child2_1];
    MockGestureRecognizer* normalRecognizer2_1 = [[MockGestureRecognizer alloc] init];
    [child2_1 addGestureRecognizer:normalRecognizer2_1];

    UIView* child2_2 = [[UIView alloc] init];
    [child2 addSubview:child2_2];
    MockGestureRecognizer* normalRecognizer2_2 = [[MockGestureRecognizer alloc] init];
    [child2_2 addGestureRecognizer:normalRecognizer2_2];

    UIView* child3 = [[UIView alloc] init];
    [root addSubview:child3];
    MockGestureRecognizer* normalRecognizer3 = [[MockGestureRecognizer alloc] init];
    [child3 addGestureRecognizer:normalRecognizer3];

    UIView* child3_1 = [[WKWebView alloc] init];
    child3_1.gestureRecognizers = nil;
    for (UIView* subview in child3_1.subviews) {
      [subview removeFromSuperview];
    }
    [child3 addSubview:child3_1];
    MockGestureRecognizer* normalRecognizer3_1 = [[MockGestureRecognizer alloc] init];
    [child3_1 addGestureRecognizer:normalRecognizer3_1];

    UIView* child3_1_1 = [[UIView alloc] init];
    [child3_1 addSubview:child3_1_1];
    MockGestureRecognizer* normalRecognizer3_1_1 = [[MockGestureRecognizer alloc] init];
    [child3_1_1 addGestureRecognizer:normalRecognizer3_1_1];

    UIView* child3_1_2 = [[UIView alloc] init];
    [child3_1 addSubview:child3_1_2];
    MockGestureRecognizer* normalRecognizer3_1_2 = [[MockGestureRecognizer alloc] init];
    [child3_1_2 addGestureRecognizer:normalRecognizer3_1_2];

    UIView* child3_1_2_1 = [[UIView alloc] init];
    [child3_1_2 addSubview:child3_1_2_1];
    MockGestureRecognizer* normalRecognizer3_1_2_1 = [[MockGestureRecognizer alloc] init];
    [child3_1_2_1 addGestureRecognizer:normalRecognizer3_1_2_1];

    UIView* child3_1_2_2 = [[UIView alloc] init];
    [child3_1_2 addSubview:child3_1_2_2];
    MockGestureRecognizer* normalRecognizer3_1_2_2 = [[MockGestureRecognizer alloc] init];
    [child3_1_2_2 addGestureRecognizer:normalRecognizer3_1_2_2];

    // Add the target recognizer at child2_2 & child3_1_2_2

    MockTouchEventsGestureRecognizer* targetRecognizer2_2 =
        [[MockTouchEventsGestureRecognizer alloc] init];
    [child2_2 addGestureRecognizer:targetRecognizer2_2];

    MockTouchEventsGestureRecognizer* targetRecognizer3_1_2_2 =
        [[MockTouchEventsGestureRecognizer alloc] init];
    [child3_1_2_2 addGestureRecognizer:targetRecognizer3_1_2_2];

    [touchInterceptorView blockGesture];

    NSArray* normalRecognizers = @[
      normalRecognizer0, normalRecognizer1, normalRecognizer2, normalRecognizer2_1,
      normalRecognizer2_2, normalRecognizer3, normalRecognizer3_1, normalRecognizer3_1_1,
      normalRecognizer3_1_2, normalRecognizer3_1_2_1, normalRecognizer3_1_2_2
    ];

    NSArray* targetRecognizers = @[ targetRecognizer2_2, targetRecognizer3_1_2_2 ];

    NSArray* expectedEmptyHistory = @[];
    NSArray* expectedToggledHistory = @[ @NO, @YES ];

    for (MockGestureRecognizer* recognizer in normalRecognizers) {
      XCTAssertEqualObjects(recognizer.toggleHistory, expectedEmptyHistory);
    }

    for (MockGestureRecognizer* recognizer in targetRecognizers) {
      XCTAssertEqualObjects(recognizer.toggleHistory, expectedToggledHistory);
    }
  }
}

- (void)
    testFlutterPlatformViewGestureBlockingPolicy_ShouldNotAddDelayingRecognizerUnderDoNotBlockGesturePolicy {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController registerViewFactory:factory
                                               withId:@"MockFlutterPlatformView"
                     gestureRecognizersBlockingPolicy:
                         FlutterPlatformViewGestureRecognizersBlockingPolicyDoNotBlockGesture];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall
                       methodCallWithMethodName:@"create"
                                      arguments:@{
                                        @"id" : @2,
                                        @"viewType" : @"MockFlutterPlatformView",
                                        @"gestureBlockingPolicy" : @"doNotBlockGesture"
                                      }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  FlutterTouchInterceptingView* touchInterceptorView = FindTouchInterceptingView(gMockPlatformView);
  XCTAssertNotNil(touchInterceptorView);

  XCTAssert(touchInterceptorView.gestureRecognizers.count == 1);
  UIGestureRecognizer* forwardingRecognizer = touchInterceptorView.gestureRecognizers[0];
  XCTAssert([forwardingRecognizer isKindOfClass:[ForwardingGestureRecognizer class]]);
}

- (void)testFlutterPlatformViewGestureBlockingPolicy_ShouldAddDelayingRecognizerUnderEagerPolicy {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  FlutterTouchInterceptingView* touchInterceptorView = FindTouchInterceptingView(gMockPlatformView);
  XCTAssertNotNil(touchInterceptorView);

  XCTAssert(touchInterceptorView.gestureRecognizers.count == 2);
  UIGestureRecognizer* delayingRecognizer = touchInterceptorView.gestureRecognizers[0];
  UIGestureRecognizer* forwardingRecognizer = touchInterceptorView.gestureRecognizers[1];
  XCTAssert([delayingRecognizer isKindOfClass:[FlutterDelayingGestureRecognizer class]]);
  XCTAssert([forwardingRecognizer isKindOfClass:[ForwardingGestureRecognizer class]]);
}

- (void)testFlutterPlatformViewHitTest_AcceptTouchIfInstructedByFramework {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);

  FlutterViewController* mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  flutterPlatformViewsController.flutterViewController = mockFlutterViewController;

  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController registerViewFactory:factory
                                               withId:@"MockFlutterPlatformView"
                     gestureRecognizersBlockingPolicy:
                         FlutterPlatformViewGestureRecognizersBlockingPolicyDoNotBlockGesture];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall
                       methodCallWithMethodName:@"create"
                                      arguments:@{
                                        @"id" : @2,
                                        @"viewType" : @"MockFlutterPlatformView",
                                        @"gestureBlockingPolicy" : @"doNotBlockGesture"
                                      }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  FlutterTouchInterceptingView* touchInterceptorView = FindTouchInterceptingView(gMockPlatformView);
  XCTAssertNotNil(touchInterceptorView);

  touchInterceptorView.frame = CGRectMake(0, 0, 100, 100);
  CGPoint touchBeganLocation = CGPointMake(1, 1);

  UIEvent* mockEvent = OCMClassMock([UIEvent class]);
  OCMStub([mockEvent type]).andReturn(UIEventTypeTouches);

  // Framework instructs "accept touch".
  OCMStub([mockFlutterViewController
              platformViewShouldAcceptTouchAtTouchBeganLocation:touchBeganLocation])
      .andReturn(YES);
  UIView* hitTestResult = [touchInterceptorView hitTest:touchBeganLocation withEvent:mockEvent];
  // HitTest returning the platform view means platform view will receive touch events.
  XCTAssert(hitTestResult == gMockPlatformView);
}

- (void)testFlutterPlatformViewHitTest_RejectTouchIfInstructedByFramework {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);

  FlutterViewController* mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  flutterPlatformViewsController.flutterViewController = mockFlutterViewController;

  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController registerViewFactory:factory
                                               withId:@"MockFlutterPlatformView"
                     gestureRecognizersBlockingPolicy:
                         FlutterPlatformViewGestureRecognizersBlockingPolicyDoNotBlockGesture];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall
                       methodCallWithMethodName:@"create"
                                      arguments:@{
                                        @"id" : @2,
                                        @"viewType" : @"MockFlutterPlatformView",
                                        @"gestureBlockingPolicy" : @"doNotBlockGesture"
                                      }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  FlutterTouchInterceptingView* touchInterceptorView = FindTouchInterceptingView(gMockPlatformView);
  XCTAssertNotNil(touchInterceptorView);

  touchInterceptorView.frame = CGRectMake(0, 0, 100, 100);
  CGPoint touchBeganLocation = CGPointMake(1, 1);

  UIEvent* mockEvent = OCMClassMock([UIEvent class]);
  OCMStub([mockEvent type]).andReturn(UIEventTypeTouches);

  // Framework instructs "reject touch".
  OCMStub([mockFlutterViewController
              platformViewShouldAcceptTouchAtTouchBeganLocation:touchBeganLocation])
      .andReturn(NO);

  // The touch goes to whatever is behind the platform view, as if the platform view were not there.
  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 100, 100)];
  UIView* viewBehindPlatformView = [[UIView alloc] initWithFrame:flutterView.bounds];
  [flutterView addSubview:viewBehindPlatformView];
  UIView* clippingView = touchInterceptorView.superview;
  clippingView.frame = flutterView.bounds;
  [flutterView addSubview:clippingView];
  XCTAssertEqual([flutterView hitTest:touchBeganLocation withEvent:mockEvent],
                 viewBehindPlatformView);

  [viewBehindPlatformView removeFromSuperview];
  XCTAssertEqual([flutterView hitTest:touchBeganLocation withEvent:mockEvent], flutterView);
}

- (void)testBlockGestureUnderWaitUntilTouchesEndedPolicyOnlyBlocksATouchInProgress {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController registerViewFactory:factory
                                               withId:@"MockFlutterPlatformView"
                     gestureRecognizersBlockingPolicy:
                         FlutterPlatformViewGestureRecognizersBlockingPolicyWaitUntilTouchesEnded];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall
                       methodCallWithMethodName:@"create"
                                      arguments:@{
                                        @"id" : @2,
                                        @"viewType" : @"MockFlutterPlatformView",
                                        @"gestureBlockingPolicy" : @"waitUntilTouchesEnded"
                                      }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  FlutterTouchInterceptingView* touchInterceptorView = FindTouchInterceptingView(gMockPlatformView);
  FlutterDelayingGestureRecognizer* delayingRecognizer =
      (FlutterDelayingGestureRecognizer*)touchInterceptorView.gestureRecognizers[0];
  XCTAssert([delayingRecognizer isKindOfClass:[FlutterDelayingGestureRecognizer class]]);

  // The framework also rejects touches that the platform view never received, such as a touch on
  // Flutter UI that covers it. Those must not block the next touch on the platform view.
  [touchInterceptorView blockGesture];
  XCTAssertFalse(delayingRecognizer.shouldEndInNextTouchesEnded);

  id mockDelayingRecognizer = OCMPartialMock(delayingRecognizer);
  OCMStub([mockDelayingRecognizer numberOfTouches]).andReturn((NSUInteger)1);
  [touchInterceptorView blockGesture];
  XCTAssertTrue(delayingRecognizer.shouldEndInNextTouchesEnded);
  [mockDelayingRecognizer stopMocking];
}

- (void)testFlutterPlatformViewGestureBlockingPolicy_PolicyMappingIsCorrect {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);

  FlutterViewController* mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  flutterPlatformViewsController.flutterViewController = mockFlutterViewController;

  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController registerViewFactory:factory
                                               withId:@"MockFlutterPlatformView"
                     // the policy set by engine API will be overwritten by the dart API, unless
                     // `fallbackToPluginDefault` is used in dart API.
                     gestureRecognizersBlockingPolicy:
                         FlutterPlatformViewGestureRecognizersBlockingPolicyWaitUntilTouchesEnded];
  __block id methodResult;
  FlutterResult result = ^(id result) {
    methodResult = result;
  };

  // eager
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  FlutterTouchInterceptingView* touchInterceptorView = FindTouchInterceptingView(gMockPlatformView);
  XCTAssertEqual(touchInterceptorView.blockingPolicy,
                 FlutterPlatformViewGestureRecognizersBlockingPolicyEager);

  // waitUntilTouchesEnded
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall
                       methodCallWithMethodName:@"create"
                                      arguments:@{
                                        @"id" : @3,
                                        @"viewType" : @"MockFlutterPlatformView",
                                        @"gestureBlockingPolicy" : @"waitUntilTouchesEnded"
                                      }]
            result:result];
  touchInterceptorView = FindTouchInterceptingView(gMockPlatformView);
  XCTAssertEqual(touchInterceptorView.blockingPolicy,
                 FlutterPlatformViewGestureRecognizersBlockingPolicyWaitUntilTouchesEnded);

  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall
                       methodCallWithMethodName:@"create"
                                      arguments:@{
                                        @"id" : @4,
                                        @"viewType" : @"MockFlutterPlatformView",
                                        @"gestureBlockingPolicy" : @"doNotBlockGesture"
                                      }]
            result:result];
  touchInterceptorView = FindTouchInterceptingView(gMockPlatformView);
  XCTAssertEqual(touchInterceptorView.blockingPolicy,
                 FlutterPlatformViewGestureRecognizersBlockingPolicyDoNotBlockGesture);
  XCTAssertNil(methodResult);

  // fallbackToPluginDefault (which is waitUntilTouchesEnded)
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall
                       methodCallWithMethodName:@"create"
                                      arguments:@{
                                        @"id" : @5,
                                        @"viewType" : @"MockFlutterPlatformView",
                                        @"gestureBlockingPolicy" : @"fallbackToPluginDefault"
                                      }]
            result:result];
  touchInterceptorView = FindTouchInterceptingView(gMockPlatformView);
  XCTAssertEqual(touchInterceptorView.blockingPolicy,
                 FlutterPlatformViewGestureRecognizersBlockingPolicyWaitUntilTouchesEnded);
  XCTAssertNil(methodResult);

  // Unkonwn gesture blocking policy should fail
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @6,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"unknownPolicy"
                                                     }]
            result:result];
  XCTAssertTrue([methodResult isKindOfClass:[FlutterError class]]);
  FlutterError* resultError = (FlutterError*)methodResult;
  XCTAssertEqualObjects(resultError.code, @"unknown_gesture_blocking_policy");
  XCTAssertEqualObjects(
      resultError.message,
      @"Trying to create a platform view with an unknown gesture blocking policy");
  XCTAssertEqualObjects(resultError.details, @"view id: '6'");
}

- (void)testFlutterPlatformViewControllerSubmitFrameWithoutFlutterViewNotCrashing {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  std::unique_ptr<flutter::ExternalViewEmbedder> embedder =
      CreateTestExternalViewEmbedder(flutterPlatformViewsController);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  // Create embedded view params
  flutter::MutatorsStack stack;
  flutter::DlMatrix finalMatrix;

  // `SubmitFrame` presents the frame even when there is no Flutter view, and converts it to points
  // using the frame's device pixel ratio.
  embedder->PrepareFlutterView(flutter::DlISize(300, 300), [UIScreen mainScreen].scale);
  auto embeddedViewParams_1 =
      std::make_unique<flutter::EmbeddedViewParams>(finalMatrix, flutter::DlSize(300, 300), stack);

  CompositeView(flutterPlatformViewsController, 2, *embeddedViewParams_1);
  embedder->PrerollCompositeEmbeddedView(2, std::move(embeddedViewParams_1));

  // A frame whose encode fails is not submitted.
  auto encode_failed_frame_submitted = std::make_shared<bool>(false);
  auto mock_surface = CreateTestSurfaceFrame(
      [](const flutter::SurfaceFrame& surface_frame, flutter::DlCanvas* canvas) { return false; },
      [encode_failed_frame_submitted](const flutter::SurfaceFrame& surface_frame) {
        *encode_failed_frame_submitted = true;
        return true;
      });
  embedder->SubmitFlutterView(flutter::kFlutterImplicitViewId, nullptr, nullptr,
                              std::move(mock_surface));
  XCTAssertFalse(*encode_failed_frame_submitted);

  embedder->PrepareFlutterView(flutter::DlISize(300, 300), [UIScreen mainScreen].scale);
  auto embeddedViewParams_2 =
      std::make_unique<flutter::EmbeddedViewParams>(finalMatrix, flutter::DlSize(300, 300), stack);
  CompositeView(flutterPlatformViewsController, 2, *embeddedViewParams_2);
  embedder->PrerollCompositeEmbeddedView(2, std::move(embeddedViewParams_2));

  // A frame whose encode succeeds is submitted.
  auto encode_succeeded_frame_submitted = std::make_shared<bool>(false);
  auto mock_surface_submit_true = CreateTestSurfaceFrame(
      [](const flutter::SurfaceFrame& surface_frame, flutter::DlCanvas* canvas) { return true; },
      [encode_succeeded_frame_submitted](const flutter::SurfaceFrame& surface_frame) {
        *encode_succeeded_frame_submitted = true;
        return true;
      });
  embedder->SubmitFlutterView(flutter::kFlutterImplicitViewId, nullptr, nullptr,
                              std::move(mock_surface_submit_true));
  XCTAssertTrue(*encode_succeeded_frame_submitted);
}

- (void)
    testFlutterPlatformViewControllerResetDeallocsPlatformViewWhenRootViewsNotBindedToFlutterView {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  std::unique_ptr<flutter::ExternalViewEmbedder> embedder =
      CreateTestExternalViewEmbedder(flutterPlatformViewsController);
  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 500, 500)];
  flutterPlatformViewsController.flutterView = flutterView;

  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  // autorelease pool to trigger an autorelease for all the root_views_ and touch_interceptors_.
  @autoreleasepool {
    [flutterPlatformViewsController
        onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                       arguments:@{
                                                         @"id" : @2,
                                                         @"viewType" : @"MockFlutterPlatformView",
                                                         @"gestureBlockingPolicy" : @"eager"
                                                       }]
              result:result];

    flutter::MutatorsStack stack;
    flutter::DlMatrix finalMatrix;
    auto embeddedViewParams = std::make_unique<flutter::EmbeddedViewParams>(
        finalMatrix, flutter::DlSize(300, 300), stack);
    embedder->PrerollCompositeEmbeddedView(2, std::move(embeddedViewParams));

    // Not calling |SubmitFlutterView| so that the platform views are not added to flutter_view_.

    XCTAssertNotNil(gMockPlatformView);
    [flutterPlatformViewsController reset];
  }
  XCTAssertNil(gMockPlatformView);
}

- (void)testFlutterPlatformViewControllerBeginFrameShouldResetCompisitionOrder {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  std::unique_ptr<flutter::ExternalViewEmbedder> embedder =
      CreateTestExternalViewEmbedder(flutterPlatformViewsController);
  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 500, 500)];
  flutterPlatformViewsController.flutterView = flutterView;

  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };

  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @0,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"

                                                     }]
            result:result];
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @1,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  // First frame, which is prerolled but not submitted.
  embedder->PrepareFlutterView(flutter::DlISize(300, 300), [UIScreen mainScreen].scale);
  flutter::MutatorsStack stack;
  flutter::DlMatrix finalMatrix;
  auto embeddedViewParams1 =
      std::make_unique<flutter::EmbeddedViewParams>(finalMatrix, flutter::DlSize(300, 300), stack);
  embedder->PrerollCompositeEmbeddedView(0, std::move(embeddedViewParams1));

  // Second frame, with view 1.
  // We submit this frame so we can check which views were presented.
  // No earlier frame was submitted, so this frame is only presented if it has a platform view.
  embedder->PrepareFlutterView(flutter::DlISize(300, 300), [UIScreen mainScreen].scale);
  auto embeddedViewParams2 =
      std::make_unique<flutter::EmbeddedViewParams>(finalMatrix, flutter::DlSize(300, 300), stack);
  embedder->PrerollCompositeEmbeddedView(1, std::move(embeddedViewParams2));
  embedder->SubmitFlutterView(flutter::kFlutterImplicitViewId, nullptr, nullptr,
                              CreateTestSurfaceFrame());

  // Verify that view 0 from the first frame was not carried over.
  XCTAssertEqualObjects(flutterPlatformViewsController.previousCompositionOrder, (@[ @1 ]));
}

- (void)
    testFlutterPlatformViewControllerSubmitFrameShouldOrderSubviewsCorrectlyWithDifferentViewHierarchy {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  std::unique_ptr<flutter::ExternalViewEmbedder> embedder =
      CreateTestExternalViewEmbedder(flutterPlatformViewsController);
  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 500, 500)];
  flutterPlatformViewsController.flutterView = flutterView;

  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @0,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];
  UIView* view1 = gMockPlatformView;

  // This overwrites `gMockPlatformView` to another view.
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @1,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];
  UIView* view2 = gMockPlatformView;

  embedder->PrepareFlutterView(flutter::DlISize(300, 300), [UIScreen mainScreen].scale);
  flutter::MutatorsStack stack;
  flutter::DlMatrix finalMatrix;
  auto embeddedViewParams1 =
      std::make_unique<flutter::EmbeddedViewParams>(finalMatrix, flutter::DlSize(300, 300), stack);
  embedder->PrerollCompositeEmbeddedView(0, std::move(embeddedViewParams1));

  auto embeddedViewParams2 =
      std::make_unique<flutter::EmbeddedViewParams>(finalMatrix, flutter::DlSize(500, 500), stack);
  embedder->PrerollCompositeEmbeddedView(1, std::move(embeddedViewParams2));

  auto mock_surface = CreateTestSurfaceFrame();
  embedder->SubmitFlutterView(flutter::kFlutterImplicitViewId, nullptr, nullptr,
                              std::move(mock_surface));

  // platform view is wrapped by touch interceptor, which itself is wrapped by clipping view.
  UIView* clippingView1 = view1.superview.superview;
  UIView* clippingView2 = view2.superview.superview;
  XCTAssertTrue([flutterView.subviews indexOfObject:clippingView1] <
                    [flutterView.subviews indexOfObject:clippingView2],
                @"The first clipping view should be added before the second clipping view.");

  // Need to recreate these params since they are `std::move`ed.
  embedder->PrepareFlutterView(flutter::DlISize(300, 300), [UIScreen mainScreen].scale);
  // Process the second frame in the opposite order.
  embeddedViewParams2 =
      std::make_unique<flutter::EmbeddedViewParams>(finalMatrix, flutter::DlSize(500, 500), stack);
  embedder->PrerollCompositeEmbeddedView(1, std::move(embeddedViewParams2));

  embeddedViewParams1 =
      std::make_unique<flutter::EmbeddedViewParams>(finalMatrix, flutter::DlSize(300, 300), stack);
  embedder->PrerollCompositeEmbeddedView(0, std::move(embeddedViewParams1));

  mock_surface = CreateTestSurfaceFrame();
  embedder->SubmitFlutterView(flutter::kFlutterImplicitViewId, nullptr, nullptr,
                              std::move(mock_surface));

  XCTAssertTrue([flutterView.subviews indexOfObject:clippingView1] >
                    [flutterView.subviews indexOfObject:clippingView2],
                @"The first clipping view should be added after the second clipping view.");
}

- (void)
    testFlutterPlatformViewControllerSubmitFrameShouldOrderSubviewsCorrectlyWithSameViewHierarchy {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  std::unique_ptr<flutter::ExternalViewEmbedder> embedder =
      CreateTestExternalViewEmbedder(flutterPlatformViewsController);
  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 500, 500)];
  flutterPlatformViewsController.flutterView = flutterView;

  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @0,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];
  UIView* view1 = gMockPlatformView;

  // This overwrites `gMockPlatformView` to another view.
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @1,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];
  UIView* view2 = gMockPlatformView;

  embedder->PrepareFlutterView(flutter::DlISize(300, 300), [UIScreen mainScreen].scale);
  flutter::MutatorsStack stack;
  flutter::DlMatrix finalMatrix;
  auto embeddedViewParams1 =
      std::make_unique<flutter::EmbeddedViewParams>(finalMatrix, flutter::DlSize(300, 300), stack);
  embedder->PrerollCompositeEmbeddedView(0, std::move(embeddedViewParams1));

  auto embeddedViewParams2 =
      std::make_unique<flutter::EmbeddedViewParams>(finalMatrix, flutter::DlSize(500, 500), stack);
  embedder->PrerollCompositeEmbeddedView(1, std::move(embeddedViewParams2));

  auto mock_surface = CreateTestSurfaceFrame();
  embedder->SubmitFlutterView(flutter::kFlutterImplicitViewId, nullptr, nullptr,
                              std::move(mock_surface));

  // platform view is wrapped by touch interceptor, which itself is wrapped by clipping view.
  UIView* clippingView1 = view1.superview.superview;
  UIView* clippingView2 = view2.superview.superview;
  XCTAssertTrue([flutterView.subviews indexOfObject:clippingView1] <
                    [flutterView.subviews indexOfObject:clippingView2],
                @"The first clipping view should be added before the second clipping view.");

  // Need to recreate these params since they are `std::move`ed.
  embedder->PrepareFlutterView(flutter::DlISize(300, 300), [UIScreen mainScreen].scale);
  // Process the second frame in the same order.
  embeddedViewParams1 =
      std::make_unique<flutter::EmbeddedViewParams>(finalMatrix, flutter::DlSize(300, 300), stack);
  embedder->PrerollCompositeEmbeddedView(0, std::move(embeddedViewParams1));

  embeddedViewParams2 =
      std::make_unique<flutter::EmbeddedViewParams>(finalMatrix, flutter::DlSize(500, 500), stack);
  embedder->PrerollCompositeEmbeddedView(1, std::move(embeddedViewParams2));

  mock_surface = CreateTestSurfaceFrame();
  embedder->SubmitFlutterView(flutter::kFlutterImplicitViewId, nullptr, nullptr,
                              std::move(mock_surface));

  XCTAssertTrue([flutterView.subviews indexOfObject:clippingView1] <
                    [flutterView.subviews indexOfObject:clippingView2],
                @"The first clipping view should be added before the second clipping view.");
}

- (int)alphaOfPoint:(CGPoint)point onView:(UIView*)view {
  unsigned char pixel[4] = {0};

  CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();

  // Draw the pixel on `point` in the context.
  CGContextRef context =
      CGBitmapContextCreate(pixel, 1, 1, 8, 4, colorSpace,
                            static_cast<uint32_t>(kCGBitmapAlphaInfoMask) &
                                static_cast<uint32_t>(kCGImageAlphaPremultipliedLast));
  CGContextTranslateCTM(context, -point.x, -point.y);
  [view.layer renderInContext:context];

  CGContextRelease(context);
  CGColorSpaceRelease(colorSpace);
  // Get the alpha from the pixel that we just rendered.
  return pixel[3];
}

- (void)testFlutterClippingMaskViewPoolReuseViewsAfterRecycle {
  FlutterClippingMaskViewPool* pool = [[FlutterClippingMaskViewPool alloc] initWithCapacity:2];
  FlutterClippingMaskView* view1 = [pool getMaskViewWithFrame:CGRectZero
                                             devicePixelRatio:[UIScreen mainScreen].scale];
  FlutterClippingMaskView* view2 = [pool getMaskViewWithFrame:CGRectZero
                                             devicePixelRatio:[UIScreen mainScreen].scale];
  [pool insertViewToPoolIfNeeded:view1];
  [pool insertViewToPoolIfNeeded:view2];
  CGRect newRect = CGRectMake(0, 0, 10, 10);
  FlutterClippingMaskView* view3 = [pool getMaskViewWithFrame:newRect
                                             devicePixelRatio:[UIScreen mainScreen].scale];
  FlutterClippingMaskView* view4 = [pool getMaskViewWithFrame:newRect
                                             devicePixelRatio:[UIScreen mainScreen].scale];
  // view3 and view4 should randomly get either of view1 and view2.
  NSSet* set1 = [NSSet setWithObjects:view1, view2, nil];
  NSSet* set2 = [NSSet setWithObjects:view3, view4, nil];
  XCTAssertEqualObjects(set1, set2);
  XCTAssertTrue(CGRectEqualToRect(view3.frame, newRect));
  XCTAssertTrue(CGRectEqualToRect(view4.frame, newRect));
}

- (void)testFlutterClippingMaskViewPoolAllocsNewMaskViewsAfterReachingCapacity {
  FlutterClippingMaskViewPool* pool = [[FlutterClippingMaskViewPool alloc] initWithCapacity:2];
  FlutterClippingMaskView* view1 = [pool getMaskViewWithFrame:CGRectZero
                                             devicePixelRatio:[UIScreen mainScreen].scale];
  FlutterClippingMaskView* view2 = [pool getMaskViewWithFrame:CGRectZero
                                             devicePixelRatio:[UIScreen mainScreen].scale];
  FlutterClippingMaskView* view3 = [pool getMaskViewWithFrame:CGRectZero
                                             devicePixelRatio:[UIScreen mainScreen].scale];
  XCTAssertNotEqual(view1, view3);
  XCTAssertNotEqual(view2, view3);
}

- (void)testMaskViewsReleasedWhenPoolIsReleased {
  __weak UIView* weakView;
  @autoreleasepool {
    FlutterClippingMaskViewPool* pool = [[FlutterClippingMaskViewPool alloc] initWithCapacity:2];
    FlutterClippingMaskView* view = [pool getMaskViewWithFrame:CGRectZero
                                              devicePixelRatio:[UIScreen mainScreen].scale];
    weakView = view;
    XCTAssertNotNil(weakView);
  }
  XCTAssertNil(weakView);
}

- (void)testClipMaskViewIsReused {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @1,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);
  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
  flutterPlatformViewsController.flutterView = flutterView;
  // Create embedded view params
  flutter::MutatorsStack stack1;
  // Layer tree always pushes a screen scale factor to the stack
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  flutter::DlMatrix screenScaleMatrix = flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
  stack1.PushTransform(screenScaleMatrix);
  // Push a clip rect
  flutter::DlRect rect = flutter::DlRect::MakeXYWH(2, 2, 3, 3);
  stack1.PushClipRect(rect);

  flutter::EmbeddedViewParams embeddedViewParams1(screenScaleMatrix, flutter::DlSize(10, 10),
                                                  stack1);

  CompositeView(flutterPlatformViewsController, 1, embeddedViewParams1);

  UIView* childClippingView1 = gMockPlatformView.superview.superview;
  UIView* maskView1 = childClippingView1.maskView;
  XCTAssertNotNil(maskView1);

  // Composite a new frame.
  flutter::MutatorsStack stack2;
  flutter::EmbeddedViewParams embeddedViewParams3(screenScaleMatrix, flutter::DlSize(10, 10),
                                                  stack2);
  CompositeView(flutterPlatformViewsController, 1, embeddedViewParams3);

  childClippingView1 = gMockPlatformView.superview.superview;

  // This overrides gMockPlatformView to point to the newly created platform view.
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  flutter::EmbeddedViewParams embeddedViewParams4(screenScaleMatrix, flutter::DlSize(10, 10),
                                                  stack1);
  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams4);

  UIView* childClippingView2 = gMockPlatformView.superview.superview;

  UIView* maskView2 = childClippingView2.maskView;
  XCTAssertEqual(maskView1, maskView2);
  XCTAssertNotNil(childClippingView2.maskView);
  XCTAssertNil(childClippingView1.maskView);
}

- (void)testDifferentClipMaskViewIsUsedForEachView {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };

  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @1,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];
  UIView* view1 = gMockPlatformView;

  // This overwrites `gMockPlatformView` to another view.
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];
  UIView* view2 = gMockPlatformView;

  XCTAssertNotNil(gMockPlatformView);
  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
  flutterPlatformViewsController.flutterView = flutterView;
  // Create embedded view params
  flutter::MutatorsStack stack1;
  // Layer tree always pushes a screen scale factor to the stack
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  flutter::DlMatrix screenScaleMatrix = flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
  stack1.PushTransform(screenScaleMatrix);
  // Push a clip rect
  flutter::DlRect rect = flutter::DlRect::MakeXYWH(2, 2, 3, 3);
  stack1.PushClipRect(rect);

  flutter::EmbeddedViewParams embeddedViewParams1(screenScaleMatrix, flutter::DlSize(10, 10),
                                                  stack1);

  flutter::MutatorsStack stack2;
  stack2.PushClipRect(rect);
  flutter::EmbeddedViewParams embeddedViewParams2(screenScaleMatrix, flutter::DlSize(10, 10),
                                                  stack2);

  CompositeView(flutterPlatformViewsController, 1, embeddedViewParams1);

  UIView* childClippingView1 = view1.superview.superview;

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams2);

  UIView* childClippingView2 = view2.superview.superview;
  UIView* maskView1 = childClippingView1.maskView;
  UIView* maskView2 = childClippingView2.maskView;
  XCTAssertNotEqual(maskView1, maskView2);
}

- (void)testMaskViewUsesCAShapeLayerAsTheBackingLayer {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };

  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @1,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);
  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
  flutterPlatformViewsController.flutterView = flutterView;
  // Create embedded view params
  flutter::MutatorsStack stack1;
  // Layer tree always pushes a screen scale factor to the stack
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  flutter::DlMatrix screenScaleMatrix = flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
  stack1.PushTransform(screenScaleMatrix);
  // Push a clip rect
  flutter::DlRect rect = flutter::DlRect::MakeXYWH(2, 2, 3, 3);
  stack1.PushClipRect(rect);

  flutter::EmbeddedViewParams embeddedViewParams1(screenScaleMatrix, flutter::DlSize(10, 10),
                                                  stack1);

  CompositeView(flutterPlatformViewsController, 1, embeddedViewParams1);

  UIView* childClippingView = gMockPlatformView.superview.superview;

  UIView* maskView = childClippingView.maskView;
  XCTAssert([maskView.layer isKindOfClass:[CAShapeLayer class]],
            @"Mask view must use CAShapeLayer as its backing layer.");
}

// Return true if a correct visual effect view is found. It also implies all the validation in this
// method passes.
//
// There are two fail states for this method. 1. One of the XCTAssert method failed; or 2. No
// correct visual effect view found.
- (BOOL)validateOneVisualEffectView:(UIView*)visualEffectView
                      expectedFrame:(CGRect)frame
                        inputRadius:(CGFloat)inputRadius {
  XCTAssertTrue(CGRectEqualToRect(visualEffectView.frame, frame));
  XCTAssertFalse(visualEffectView.userInteractionEnabled);
  for (UIView* view in visualEffectView.subviews) {
    if (![NSStringFromClass([view class]) hasSuffix:@"BackdropView"]) {
      continue;
    }
    XCTAssertEqual(view.layer.filters.count, 1u);
    NSObject* filter = view.layer.filters.firstObject;

    XCTAssertEqualObjects([filter valueForKey:@"name"], @"gaussianBlur");

    NSObject* inputRadiusInFilter = [filter valueForKey:@"inputRadius"];
    XCTAssertTrue([inputRadiusInFilter isKindOfClass:[NSNumber class]] &&
                  flutter::BlurRadiusEqualToBlurRadius(((NSNumber*)inputRadiusInFilter).floatValue,
                                                       inputRadius));
    return YES;
  }
  return NO;
}

- (void)testDisposingViewInCompositionOrderDoNotCrash {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  std::unique_ptr<flutter::ExternalViewEmbedder> embedder =
      CreateTestExternalViewEmbedder(flutterPlatformViewsController);
  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 500, 500)];
  flutterPlatformViewsController.flutterView = flutterView;

  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };

  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @0,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @1,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  {
    // **** First frame, view id 0, 1 in the composition_order_, disposing view 0 is called. **** //
    // No view should be disposed, or removed from the composition order.
    embedder->PrepareFlutterView(flutter::DlISize(300, 300), [UIScreen mainScreen].scale);
    flutter::MutatorsStack stack;
    flutter::DlMatrix finalMatrix;
    auto embeddedViewParams0 = std::make_unique<flutter::EmbeddedViewParams>(
        finalMatrix, flutter::DlSize(300, 300), stack);
    embedder->PrerollCompositeEmbeddedView(0, std::move(embeddedViewParams0));

    auto embeddedViewParams1 = std::make_unique<flutter::EmbeddedViewParams>(
        finalMatrix, flutter::DlSize(300, 300), stack);
    embedder->PrerollCompositeEmbeddedView(1, std::move(embeddedViewParams1));

    XCTestExpectation* expectation = [self expectationWithDescription:@"dispose call ended."];
    FlutterResult disposeResult = ^(id result) {
      [expectation fulfill];
    };

    [flutterPlatformViewsController
        onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"dispose" arguments:@0]
              result:disposeResult];
    [self waitForExpectationsWithTimeout:30 handler:nil];

    auto mock_surface = CreateTestSurfaceFrame();
    embedder->SubmitFlutterView(flutter::kFlutterImplicitViewId, nullptr, nullptr,
                                std::move(mock_surface));

    // Disposing won't remove embedded views until the view is removed from the composition_order_
    XCTAssertEqualObjects(flutterPlatformViewsController.previousCompositionOrder, (@[ @0, @1 ]));
    XCTAssertNotNil([flutterPlatformViewsController platformViewForId:0]);
    XCTAssertNotNil([flutterPlatformViewsController platformViewForId:1]);
  }

  {
    // **** Second frame, view id 1 in the composition_order_, no disposing view is called,  **** //
    // View 0 is removed from the composition order in this frame, hence also disposed.
    embedder->PrepareFlutterView(flutter::DlISize(300, 300), [UIScreen mainScreen].scale);
    flutter::MutatorsStack stack;
    flutter::DlMatrix finalMatrix;
    auto embeddedViewParams1 = std::make_unique<flutter::EmbeddedViewParams>(
        finalMatrix, flutter::DlSize(300, 300), stack);
    embedder->PrerollCompositeEmbeddedView(1, std::move(embeddedViewParams1));

    auto mock_surface = CreateTestSurfaceFrame();
    embedder->SubmitFlutterView(flutter::kFlutterImplicitViewId, nullptr, nullptr,
                                std::move(mock_surface));

    // View 0 is no longer in the composition order, so it was disposed.
    XCTAssertEqualObjects(flutterPlatformViewsController.previousCompositionOrder, (@[ @1 ]));
    XCTAssertNil([flutterPlatformViewsController platformViewForId:0]);
    XCTAssertNotNil([flutterPlatformViewsController platformViewForId:1]);
  }
}
// Prerolls `viewId` with a translation of `offset` points and submits a frame.
- (void)submitFrameWithEmbedder:(flutter::ExternalViewEmbedder*)embedder
                         viewId:(int64_t)viewId
                         offset:(flutter::DlScalar)offset
                 backdropFilter:(BOOL)backdropFilter {
  embedder->PrepareFlutterView(flutter::DlISize(300, 300), [UIScreen mainScreen].scale);
  flutter::MutatorsStack stack;
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  flutter::DlMatrix screenScaleMatrix = flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
  stack.PushTransform(screenScaleMatrix);
  flutter::DlMatrix translateMatrix = flutter::DlMatrix::MakeTranslation({offset, offset});
  stack.PushTransform(translateMatrix);
  auto params = std::make_unique<flutter::EmbeddedViewParams>(screenScaleMatrix * translateMatrix,
                                                              flutter::DlSize(100, 100), stack);
  embedder->PrerollCompositeEmbeddedView(viewId, std::move(params));
  if (backdropFilter) {
    embedder->PushVisitedPlatformView(viewId);
    embedder->PushFilterToVisitedPlatformViews(
        flutter::DlBlurImageFilter::Make(5, 5, flutter::DlTileMode::kClamp),
        flutter::DlRect::MakeLTRB(0, 0, 300, 300));
  }
  embedder->SubmitFlutterView(flutter::kFlutterImplicitViewId, nullptr, nullptr,
                              CreateTestSurfaceFrame());
}

- (void)testSubmitFrameRecompositesOnlyViewsWhoseParamsChanged {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  std::unique_ptr<flutter::ExternalViewEmbedder> embedder =
      CreateTestExternalViewEmbedder(flutterPlatformViewsController);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @0,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];
  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 500, 500)];
  flutterPlatformViewsController.flutterView = flutterView;

  // Verify the view is composited in its first frame.
  [self submitFrameWithEmbedder:embedder.get() viewId:0 offset:10 backdropFilter:NO];
  FlutterTouchInterceptingView* touchInterceptor = FindTouchInterceptingView(gMockPlatformView);
  XCTAssertNotNil(touchInterceptor);
  XCTAssertEqual(touchInterceptor.alpha, 1.0);

  // compositeLayer: resets the interceptor's alpha to 1.
  // Set it to a different value so we can detect whether the view was recomposited below.
  touchInterceptor.alpha = 0.5;

  // Verify an unchanged view is not recomposited.
  [self submitFrameWithEmbedder:embedder.get() viewId:0 offset:10 backdropFilter:NO];
  XCTAssertEqual(touchInterceptor.alpha, 0.5);

  // Verify a changed view is recomposited.
  [self submitFrameWithEmbedder:embedder.get() viewId:0 offset:20 backdropFilter:NO];
  XCTAssertEqual(touchInterceptor.alpha, 1.0);
  CGRect rectInFlutterView = [gMockPlatformView convertRect:gMockPlatformView.bounds
                                                     toView:flutterView];
  XCTAssertTrue(CGRectEqualToRect(rectInFlutterView, CGRectMake(20, 20, 100, 100)));
}

- (void)testSubmitFrameDoesNotRecompositeUnchangedViewUnderBackdropFilter {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  std::unique_ptr<flutter::ExternalViewEmbedder> embedder =
      CreateTestExternalViewEmbedder(flutterPlatformViewsController);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @0,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];
  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 500, 500)];
  flutterPlatformViewsController.flutterView = flutterView;

  // The backdrop filter is appended to the parameters after preroll.
  // Verify that if a view's filter has not changed, it is not recomposited.
  [self submitFrameWithEmbedder:embedder.get() viewId:0 offset:10 backdropFilter:YES];
  FlutterTouchInterceptingView* touchInterceptor = FindTouchInterceptingView(gMockPlatformView);
  ChildClippingView* clippingView = (ChildClippingView*)touchInterceptor.superview;
  XCTAssertEqual(clippingView.backdropFilterSubviews.count, 1u);
  touchInterceptor.alpha = 0.5;

  [self submitFrameWithEmbedder:embedder.get() viewId:0 offset:10 backdropFilter:YES];
  XCTAssertEqual(touchInterceptor.alpha, 0.5);
  XCTAssertEqual(clippingView.backdropFilterSubviews.count, 1u);

  // Verify removing the filter triggers a recomposite.
  [self submitFrameWithEmbedder:embedder.get() viewId:0 offset:10 backdropFilter:NO];
  XCTAssertEqual(touchInterceptor.alpha, 1.0);
  XCTAssertEqual(clippingView.backdropFilterSubviews.count, 0u);
}

- (void)testSubmitFrameRecompositesRecreatedViewWithSameId {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  std::unique_ptr<flutter::ExternalViewEmbedder> embedder =
      CreateTestExternalViewEmbedder(flutterPlatformViewsController);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  FlutterMethodCall* create =
      [FlutterMethodCall methodCallWithMethodName:@"create"
                                        arguments:@{
                                          @"id" : @0,
                                          @"viewType" : @"MockFlutterPlatformView",
                                          @"gestureBlockingPolicy" : @"eager"
                                        }];
  [flutterPlatformViewsController onMethodCall:create result:result];
  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 500, 500)];
  flutterPlatformViewsController.flutterView = flutterView;

  [self submitFrameWithEmbedder:embedder.get() viewId:0 offset:10 backdropFilter:NO];
  UIView* firstView = gMockPlatformView;

  // Dispose the view and submit a frame without it, then recreate it with the same ID.
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"dispose" arguments:@0]
            result:result];
  embedder->PrepareFlutterView(flutter::DlISize(300, 300), [UIScreen mainScreen].scale);
  embedder->SubmitFlutterView(flutter::kFlutterImplicitViewId, nullptr, nullptr,
                              CreateTestSurfaceFrame());

  // Verify the old view's clipping view was removed from the Flutter view.
  XCTAssertNil(firstView.superview.superview.superview);
  [flutterPlatformViewsController onMethodCall:create result:result];
  XCTAssertNotEqual(gMockPlatformView, firstView);

  // The new view has never been composited.
  // Verify it is composited, even when the params are identical.
  [self submitFrameWithEmbedder:embedder.get() viewId:0 offset:10 backdropFilter:NO];
  CGRect rectInFlutterView = [gMockPlatformView convertRect:gMockPlatformView.bounds
                                                     toView:flutterView];
  XCTAssertTrue(CGRectEqualToRect(rectInFlutterView, CGRectMake(10, 10, 100, 100)));
}

- (void)testSubmitFrameRecompositesViewAbsentFromPreviousFrame {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  std::unique_ptr<flutter::ExternalViewEmbedder> embedder =
      CreateTestExternalViewEmbedder(flutterPlatformViewsController);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @0,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];
  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 500, 500)];
  flutterPlatformViewsController.flutterView = flutterView;

  [self submitFrameWithEmbedder:embedder.get() viewId:0 offset:10 backdropFilter:NO];
  FlutterTouchInterceptingView* touchInterceptor = FindTouchInterceptingView(gMockPlatformView);
  XCTAssertNotNil(touchInterceptor);

  // compositeLayer: resets the interceptor's alpha to 1.
  // Set it to a different value so we can detect whether the view was recomposited below.
  touchInterceptor.alpha = 0.5;

  // Submit a frame without the view.
  embedder->PrepareFlutterView(flutter::DlISize(300, 300), [UIScreen mainScreen].scale);
  embedder->SubmitFlutterView(flutter::kFlutterImplicitViewId, nullptr, nullptr,
                              CreateTestSurfaceFrame());
  // Verify the view was removed from the Flutter view and was not recomposited.
  XCTAssertNil(touchInterceptor.superview.superview);
  XCTAssertEqual(touchInterceptor.alpha, 0.5);

  // Verify the view is recomposited when it is next in a frame, even when the params are identical.
  [self submitFrameWithEmbedder:embedder.get() viewId:0 offset:10 backdropFilter:NO];
  XCTAssertEqual(touchInterceptor.alpha, 1.0);
}

- (void)testSubmitFrameRecompositesViewsWhenFlutterViewChanges {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  std::unique_ptr<flutter::ExternalViewEmbedder> embedder =
      CreateTestExternalViewEmbedder(flutterPlatformViewsController);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @0,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];
  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 500, 500)];
  flutterPlatformViewsController.flutterView = flutterView;

  [self submitFrameWithEmbedder:embedder.get() viewId:0 offset:10 backdropFilter:NO];
  FlutterTouchInterceptingView* touchInterceptor = FindTouchInterceptingView(gMockPlatformView);
  XCTAssertNotNil(touchInterceptor);

  // compositeLayer: resets the interceptor's alpha to 1.
  // Set it to a different value so we can detect whether the view was recomposited below.
  touchInterceptor.alpha = 0.5;

  // Verify the view is recomposited after the Flutter view changes, even when the params are
  // identical.
  UIView* otherFlutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 500, 500)];
  flutterPlatformViewsController.flutterView = otherFlutterView;
  [self submitFrameWithEmbedder:embedder.get() viewId:0 offset:10 backdropFilter:NO];
  XCTAssertEqual(touchInterceptor.alpha, 1.0);
}

- (void)testSubmitFrameConvertsToPointsUsingDevicePixelRatioOfFrame {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  std::unique_ptr<flutter::ExternalViewEmbedder> embedder =
      CreateTestExternalViewEmbedder(flutterPlatformViewsController);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @0,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];
  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 500, 500)];
  flutterPlatformViewsController.flutterView = flutterView;

  // Use a device pixel ratio that differs from the scale of the main screen.
  flutter::DlScalar devicePixelRatio = [UIScreen mainScreen].scale + 1;
  embedder->PrepareFlutterView(flutter::DlISize(300, 300), devicePixelRatio);
  flutter::MutatorsStack stack;
  flutter::DlMatrix scaleMatrix =
      flutter::DlMatrix::MakeScale({devicePixelRatio, devicePixelRatio, 1});
  stack.PushTransform(scaleMatrix);
  flutter::DlMatrix translateMatrix = flutter::DlMatrix::MakeTranslation({10, 20});
  stack.PushTransform(translateMatrix);
  // Clip the view to its left half.
  stack.PushClipRect(flutter::DlRect::MakeXYWH(0, 0, 50, 100));
  auto params = std::make_unique<flutter::EmbeddedViewParams>(scaleMatrix * translateMatrix,
                                                              flutter::DlSize(100, 100), stack);
  embedder->PrerollCompositeEmbeddedView(0, std::move(params));
  embedder->SubmitFlutterView(flutter::kFlutterImplicitViewId, nullptr, nullptr,
                              CreateTestSurfaceFrame());
  gMockPlatformView.backgroundColor = UIColor.redColor;
  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  // Verify the view is positioned and sized in points.
  CGRect rectInFlutterView = [gMockPlatformView convertRect:gMockPlatformView.bounds
                                                     toView:flutterView];
  XCTAssertTrue(CGRectEqualToRect(rectInFlutterView, CGRectMake(10, 20, 100, 100)));
  // Verify the clip is positioned and sized in points.
  XCTAssertEqual([self alphaOfPoint:CGPointMake(35, 70) onView:flutterView], 255);
  XCTAssertEqual([self alphaOfPoint:CGPointMake(85, 70) onView:flutterView], 0);
}

- (void)testSubmitFrameResizesInsteadOfPresentingWithoutPlatformViews {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  std::unique_ptr<flutter::ExternalViewEmbedder> embedder =
      CreateTestExternalViewEmbedder(flutterPlatformViewsController);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id value) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @0,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];
  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 500, 500)];
  flutterPlatformViewsController.flutterView = flutterView;
  id mockController = OCMPartialMock(flutterPlatformViewsController);

  // A frame with a platform view is presented.
  OCMExpect([mockController presentFrame:[OCMArg any]]).andForwardToRealObject();
  [self submitFrameWithEmbedder:embedder.get() viewId:0 offset:10 backdropFilter:NO];
  OCMVerifyAll(mockController);

  // A frame without platform views is presented if the previous frame had platform views.
  OCMExpect([mockController presentFrame:[OCMArg any]]).andForwardToRealObject();
  embedder->PrepareFlutterView(flutter::DlISize(300, 300), [UIScreen mainScreen].scale);
  embedder->SubmitFlutterView(flutter::kFlutterImplicitViewId, nullptr, nullptr,
                              CreateTestSurfaceFrame());
  OCMVerifyAll(mockController);

  // A frame without platform views isn't presented if the previous frame had none.
  // The Flutter view is resized to the frame size instead.
  OCMReject([mockController presentFrame:[OCMArg any]]);
  OCMExpect([mockController performResize:CGSizeMake(300, 300)]);
  embedder->PrepareFlutterView(flutter::DlISize(300, 300), [UIScreen mainScreen].scale);
  embedder->SubmitFlutterView(flutter::kFlutterImplicitViewId, nullptr, nullptr,
                              CreateTestSurfaceFrame());
  OCMVerifyAll(mockController);
}

- (void)testOnlyPlatformViewsAreRemovedWhenReset {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  std::unique_ptr<flutter::ExternalViewEmbedder> embedder =
      CreateTestExternalViewEmbedder(flutterPlatformViewsController);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];
  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 500, 500)];
  flutterPlatformViewsController.flutterView = flutterView;
  embedder->PrepareFlutterView(flutter::DlISize(300, 300), [UIScreen mainScreen].scale);
  // Create embedded view params
  flutter::MutatorsStack stack;
  // Layer tree always pushes a screen scale factor to the stack
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  flutter::DlMatrix screenScaleMatrix = flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
  stack.PushTransform(screenScaleMatrix);
  // Push a translate matrix
  flutter::DlMatrix translateMatrix = flutter::DlMatrix::MakeTranslation({100, 100});
  stack.PushTransform(translateMatrix);
  flutter::DlMatrix finalMatrix = screenScaleMatrix * translateMatrix;

  auto embeddedViewParams =
      std::make_unique<flutter::EmbeddedViewParams>(finalMatrix, flutter::DlSize(300, 300), stack);

  embedder->PrerollCompositeEmbeddedView(2, std::move(embeddedViewParams));

  auto mock_surface = CreateTestSurfaceFrame();
  embedder->SubmitFlutterView(flutter::kFlutterImplicitViewId, nullptr, nullptr,
                              std::move(mock_surface));

  UIView* someView = [[UIView alloc] init];
  [flutterView addSubview:someView];

  [flutterPlatformViewsController reset];
  XCTAssertEqual(flutterView.subviews.count, 1u);
  XCTAssertEqual(flutterView.subviews.firstObject, someView);
}

- (void)testResetRemovesPlatformViewsNotInFrameBeingBuilt {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  std::unique_ptr<flutter::ExternalViewEmbedder> embedder =
      CreateTestExternalViewEmbedder(flutterPlatformViewsController);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id value) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @0,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];
  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 500, 500)];
  flutterPlatformViewsController.flutterView = flutterView;

  [self submitFrameWithEmbedder:embedder.get() viewId:0 offset:10 backdropFilter:NO];
  UIView* rootView = FindTouchInterceptingView(gMockPlatformView).superview;
  XCTAssertEqual(rootView.superview, flutterView);

  // Begin a frame that doesn't include the view.
  embedder->PrepareFlutterView(flutter::DlISize(300, 300), [UIScreen mainScreen].scale);

  // Verify that reset removes the view from the Flutter view, even though it isn't in the frame
  // being built.
  [flutterPlatformViewsController reset];
  XCTAssertNil(rootView.superview);
}

- (void)testResetClearsPreviousCompositionOrder {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  std::unique_ptr<flutter::ExternalViewEmbedder> embedder =
      CreateTestExternalViewEmbedder(flutterPlatformViewsController);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];
  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 500, 500)];
  flutterPlatformViewsController.flutterView = flutterView;
  embedder->PrepareFlutterView(flutter::DlISize(300, 300), [UIScreen mainScreen].scale);
  // Create embedded view params
  flutter::MutatorsStack stack;
  // Layer tree always pushes a screen scale factor to the stack
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  flutter::DlMatrix screenScaleMatrix = flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
  stack.PushTransform(screenScaleMatrix);
  // Push a translate matrix
  flutter::DlMatrix translateMatrix = flutter::DlMatrix::MakeTranslation({100, 100});
  stack.PushTransform(translateMatrix);
  flutter::DlMatrix finalMatrix = screenScaleMatrix * translateMatrix;

  auto embeddedViewParams =
      std::make_unique<flutter::EmbeddedViewParams>(finalMatrix, flutter::DlSize(300, 300), stack);

  embedder->PrerollCompositeEmbeddedView(2, std::move(embeddedViewParams));

  auto mock_surface = CreateTestSurfaceFrame();
  embedder->SubmitFlutterView(flutter::kFlutterImplicitViewId, nullptr, nullptr,
                              std::move(mock_surface));

  // The above code should result in previousCompositionOrder having one viewId in it
  XCTAssertEqual(flutterPlatformViewsController.previousCompositionOrder.count, 1ul);

  // reset should clear previousCompositionOrder
  [flutterPlatformViewsController reset];

  // previousCompositionOrder should now be empty
  XCTAssertEqual(flutterPlatformViewsController.previousCompositionOrder.count, 0ul);
}

- (void)testResetDiscardsPendingDisposals {
  // Create a platform views controller and register a platform view factory.
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  std::unique_ptr<flutter::ExternalViewEmbedder> embedder =
      CreateTestExternalViewEmbedder(flutterPlatformViewsController);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];

  // Create the platform view.
  FlutterResult result = ^(id value) {
  };
  FlutterMethodCall* create =
      [FlutterMethodCall methodCallWithMethodName:@"create"
                                        arguments:@{
                                          @"id" : @0,
                                          @"viewType" : @"MockFlutterPlatformView",
                                          @"gestureBlockingPolicy" : @"eager"
                                        }];
  [flutterPlatformViewsController onMethodCall:create result:result];

  // Set the Flutter view.
  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 500, 500)];
  flutterPlatformViewsController.flutterView = flutterView;

  // Submit a frame with the view, so that the frame without it below is presented.
  // `IOSExternalViewEmbedder::SubmitFlutterView` doesn't present a frame without platform views if
  // the previous frame had none.
  [self submitFrameWithEmbedder:embedder.get() viewId:0 offset:10 backdropFilter:NO];

  // Dispose the view, and reset while its disposal is still pending.
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"dispose" arguments:@0]
            result:result];
  [flutterPlatformViewsController reset];

  // Recreate the view with the same ID, and submit a frame without it.
  [flutterPlatformViewsController onMethodCall:create result:result];
  embedder->PrepareFlutterView(flutter::DlISize(300, 300), [UIScreen mainScreen].scale);
  embedder->SubmitFlutterView(flutter::kFlutterImplicitViewId, nullptr, nullptr,
                              CreateTestSurfaceFrame());

  // Verify the recreated view was not disposed.
  XCTAssertNotNil([flutterPlatformViewsController platformViewForId:0]);
}

- (void)testCreateFailsWhenFactoryReturnsNil {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  std::unique_ptr<flutter::ExternalViewEmbedder> embedder =
      CreateTestExternalViewEmbedder(flutterPlatformViewsController);
  FlutterPlatformViewsTestNilFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestNilFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  __block id createResult = nil;
  FlutterResult result = ^(id result) {
    createResult = result;
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  // Verify that `create` reports an error, and doesn't create a platform view.
  XCTAssertTrue([createResult isKindOfClass:[FlutterError class]]);
  XCTAssertEqualObjects(((FlutterError*)createResult).code, @"invalid_platform_view");
  XCTAssertNil([flutterPlatformViewsController flutterTouchInterceptingViewForId:2]);

  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 500, 500)];
  flutterPlatformViewsController.flutterView = flutterView;

  embedder->PrepareFlutterView(flutter::DlISize(300, 300), [UIScreen mainScreen].scale);
  // Create embedded view params
  flutter::MutatorsStack stack;
  // Layer tree always pushes a screen scale factor to the stack
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  flutter::DlMatrix screenScaleMatrix = flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
  stack.PushTransform(screenScaleMatrix);
  // Push a translate matrix
  flutter::DlMatrix translateMatrix = flutter::DlMatrix::MakeTranslation({100, 100});
  stack.PushTransform(translateMatrix);
  flutter::DlMatrix finalMatrix = screenScaleMatrix * translateMatrix;

  auto embeddedViewParams =
      std::make_unique<flutter::EmbeddedViewParams>(finalMatrix, flutter::DlSize(300, 300), stack);

  embedder->PrerollCompositeEmbeddedView(2, std::move(embeddedViewParams));

  // Verify that a frame that includes the view that failed to be created doesn't crash, and doesn't
  // add any views to the Flutter view.
  auto mock_surface = CreateTestSurfaceFrame();
  embedder->SubmitFlutterView(flutter::kFlutterImplicitViewId, nullptr, nullptr,
                              std::move(mock_surface));

  XCTAssertEqual(flutterView.subviews.count, 0u);
}

- (void)testCreateFailsWhenPlatformViewReturnsNilView {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestNilViewFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestNilViewFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  __block id createResult = nil;
  FlutterResult result = ^(id result) {
    createResult = result;
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  // Verify that `create` reports an error, and doesn't create a platform view.
  XCTAssertTrue([createResult isKindOfClass:[FlutterError class]]);
  XCTAssertEqualObjects(((FlutterError*)createResult).code, @"invalid_platform_view");
  XCTAssertNil([flutterPlatformViewsController flutterTouchInterceptingViewForId:2]);
}

- (void)testCreateDecodesCreationParams {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestCodecFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestCodecFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  __block id createResult = @"not called";
  FlutterResult result = ^(id result) {
    createResult = result;
  };
  NSData* encodedParams = [[FlutterStandardMessageCodec sharedInstance] encode:@{@"key" : @42}];
  FlutterStandardTypedData* params = [FlutterStandardTypedData typedDataWithBytes:encodedParams];
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager",
                                                       @"params" : params
                                                     }]
            result:result];

  // Verify that the factory receives the decoded creation params.
  XCTAssertNil(createResult);
  XCTAssertEqualObjects(factory.lastCreationParams, @{@"key" : @42});
  XCTAssertNotNil([flutterPlatformViewsController flutterTouchInterceptingViewForId:2]);
}

- (void)testCreateFailsWhenCreationParamsAreNotTypedData {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestCodecFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestCodecFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];

  // An explicit Dart null arrives as NSNull. Neither it nor a string can be decoded by the codec.
  NSArray* invalidParams = @[ [NSNull null], @"not typed data" ];
  int64_t viewId = 2;
  for (id params in invalidParams) {
    __block id createResult = nil;
    FlutterResult result = ^(id result) {
      createResult = result;
    };
    [flutterPlatformViewsController
        onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                       arguments:@{
                                                         @"id" : @(viewId),
                                                         @"viewType" : @"MockFlutterPlatformView",
                                                         @"gestureBlockingPolicy" : @"eager",
                                                         @"params" : params
                                                       }]
              result:result];

    // Verify that `create` reports an error, and doesn't create a platform view.
    XCTAssertTrue([createResult isKindOfClass:[FlutterError class]], @"params: %@", params);
    XCTAssertEqualObjects(((FlutterError*)createResult).code, @"invalid_creation_params");
    XCTAssertNil([flutterPlatformViewsController flutterTouchInterceptingViewForId:viewId]);
    viewId++;
  }
}

- (void)testFlutterTouchInterceptingViewLinksToAccessibilityContainer {
  FlutterPlatformViewsController* platformViewsController =
      [[FlutterPlatformViewsController alloc] init];
  FlutterTouchInterceptingView* touchInterceptorView = [[FlutterTouchInterceptingView alloc]
                  initWithEmbeddedView:[[UIView alloc] init]
               platformViewsController:platformViewsController
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  NSObject* container = [[NSObject alloc] init];
  [touchInterceptorView setFlutterAccessibilityContainer:container];
  XCTAssertEqualObjects([touchInterceptorView accessibilityContainer], container);
}

- (void)testLayerPool {
  // Create an IOSContext.
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar"];
  [engine run];
  XCTAssertTrue(engine.platformView != nullptr);
  auto ios_context = engine.platformView->GetIosContext();

  auto pool = flutter::OverlayLayerPool{};

  // Add layers to the pool.
  pool.CreateLayer(ios_context, /*contents_scale=*/2.0, MTLPixelFormatBGRA8Unorm);
  XCTAssertEqual(pool.size(), 1u);
  pool.CreateLayer(ios_context, /*contents_scale=*/2.0, MTLPixelFormatBGRA8Unorm);
  XCTAssertEqual(pool.size(), 2u);

  // Mark all layers as unused.
  pool.RecycleLayers();
  XCTAssertEqual(pool.size(), 2u);

  // Free the unused layers. One should remain.
  auto unused_layers = pool.RemoveUnusedLayers();
  XCTAssertEqual(unused_layers.size(), 2u);
  XCTAssertEqual(pool.size(), 1u);

  // Verify that `RemoveAllLayers` removes all layers, including the one that `RemoveUnusedLayers`
  // keeps.
  auto removed_layers = pool.RemoveAllLayers();
  XCTAssertEqual(removed_layers.size(), 1u);
  XCTAssertEqual(pool.size(), 0u);

  // Verify that the emptied pool accepts layers in a different pixel format.
  pool.CreateLayer(ios_context, /*contents_scale=*/2.0, MTLPixelFormatRGBA16Float);
  XCTAssertEqual(pool.size(), 1u);
  XCTAssertEqual(pool.pixel_format(), MTLPixelFormatRGBA16Float);
}

#pragma mark - Overlay views

// Returns the subview of `flutterView` whose accessibility identifier is `identifier`, or nil if
// there is none.
static UIView* FindSubviewWithIdentifier(UIView* flutterView, NSString* identifier) {
  for (UIView* subview in flutterView.subviews) {
    if ([subview.accessibilityIdentifier isEqualToString:identifier]) {
      return subview;
    }
  }
  return nil;
}

// Returns the overlay layer displayed by an overlay's clipping view.
//
// `FlutterPlatformViewsController` adds the layer as a sublayer of the overlay view, which is the
// only subview of the clipping view.
static CALayer* OverlayLayerForClippingView(UIView* clippingView) {
  return clippingView.subviews.firstObject.layer.sublayers.firstObject;
}

// Returns a 500x500 point `FlutterView`.
static FlutterView* CreateOverlayTestFlutterView(FlutterEngine* engine) {
  FlutterView* flutterView =
      [[FlutterView alloc] initWithDelegate:(id<FlutterViewEngineDelegate>)engine
                                     opaque:YES
                            enableWideGamut:NO];
  flutterView.frame = CGRectMake(0, 0, 500, 500);
  return flutterView;
}

// Returns a running engine, whose IOSContext the overlay tests use.
//
// Overlay layers need a Metal context to create their surfaces, so the overlay tests can't use
// `CreateTestExternalViewEmbedder`.
- (FlutterEngine*)createRunningEngine {
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar"];
  [engine run];
  XCTAssertTrue(engine.platformView != nullptr);
  return engine;
}

// Returns a platform views controller that displays platform view 0 in `flutterView`.
- (FlutterPlatformViewsController*)createOverlayTestControllerWithFlutterView:(UIView*)flutterView {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  [self configureOverlayTestController:flutterPlatformViewsController flutterView:flutterView];
  return flutterPlatformViewsController;
}

// Creates platform view 0 in `flutterPlatformViewsController` and displays it in `flutterView`.
- (void)configureOverlayTestController:
            (FlutterPlatformViewsController*)flutterPlatformViewsController
                           flutterView:(UIView*)flutterView {
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id value) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @0,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];
  flutterPlatformViewsController.flutterView = flutterView;
}

// Prerolls platform view 0 at (10, 10) points and submits a frame the size of `flutterView`.
//
// If `paintOverlay` is YES, the frame paints a rect above the platform view, so it needs an
// overlay.
- (void)submitOverlayFrameWithEmbedder:(flutter::ExternalViewEmbedder*)embedder
                           flutterView:(UIView*)flutterView
                      devicePixelRatio:(flutter::DlScalar)devicePixelRatio
                          paintOverlay:(BOOL)paintOverlay {
  CGSize size = flutterView.bounds.size;
  flutter::DlISize frameSize(size.width * devicePixelRatio, size.height * devicePixelRatio);
  flutter::DlMatrix scaleMatrix =
      flutter::DlMatrix::MakeScale({devicePixelRatio, devicePixelRatio, 1});
  flutter::DlMatrix translateMatrix = flutter::DlMatrix::MakeTranslation({10, 10});
  flutter::MutatorsStack stack;
  stack.PushTransform(scaleMatrix);
  stack.PushTransform(translateMatrix);

  embedder->PrepareFlutterView(frameSize, devicePixelRatio);
  embedder->PrerollCompositeEmbeddedView(
      0, std::make_unique<flutter::EmbeddedViewParams>(scaleMatrix * translateMatrix,
                                                       flutter::DlSize(100, 100), stack));
  if (paintOverlay) {
    flutter::DlCanvas* canvas = embedder->CompositeEmbeddedView(0);
    canvas->DrawRect(flutter::DlRect::MakeXYWH(20 * devicePixelRatio, 20 * devicePixelRatio,
                                               30 * devicePixelRatio, 30 * devicePixelRatio),
                     flutter::DlPaint(flutter::DlColor::kRed()));
  }
  embedder->SubmitFlutterView(flutter::kFlutterImplicitViewId, nullptr, nullptr,
                              CreateTestSurfaceFrame());
}

- (void)testSubmitFrameReusesOverlayViewsAcrossFrames {
  FlutterEngine* engine = [self createRunningEngine];
  FlutterView* flutterView = CreateOverlayTestFlutterView(engine);
  FlutterPlatformViewsController* flutterPlatformViewsController =
      [self createOverlayTestControllerWithFlutterView:flutterView];
  std::unique_ptr<flutter::ExternalViewEmbedder> embedder =
      std::make_unique<flutter::IOSExternalViewEmbedder>(
          flutterPlatformViewsController, engine.platformView->GetIosContext(),
          GetCurrentThreadTaskRunner(), GetCurrentThreadTaskRunner());

  [self submitOverlayFrameWithEmbedder:embedder.get()
                           flutterView:flutterView
                      devicePixelRatio:2.0
                          paintOverlay:YES];
  UIView* clippingView = FindSubviewWithIdentifier(flutterView, @"platform_view[0].overlay[0]");
  XCTAssertNotNil(clippingView);
  CALayer* overlayLayer = OverlayLayerForClippingView(clippingView);
  XCTAssertNotNil(overlayLayer);

  // Verify that the next frame displays the same overlay layer in the same views.
  [self submitOverlayFrameWithEmbedder:embedder.get()
                           flutterView:flutterView
                      devicePixelRatio:2.0
                          paintOverlay:YES];
  XCTAssertEqual(FindSubviewWithIdentifier(flutterView, @"platform_view[0].overlay[0]"),
                 clippingView);
  XCTAssertEqual(OverlayLayerForClippingView(clippingView), overlayLayer);
}

- (void)testSubmitFrameReplacesOverlayLayersWhenPixelFormatChanges {
  FlutterEngine* engine = [self createRunningEngine];
  FlutterView* flutterView = CreateOverlayTestFlutterView(engine);
  FlutterPlatformViewsController* flutterPlatformViewsController =
      [self createOverlayTestControllerWithFlutterView:flutterView];
  std::unique_ptr<flutter::IOSExternalViewEmbedder> embedder =
      std::make_unique<flutter::IOSExternalViewEmbedder>(
          flutterPlatformViewsController, engine.platformView->GetIosContext(),
          GetCurrentThreadTaskRunner(), GetCurrentThreadTaskRunner());

  // Submit a frame that needs an overlay.
  // Verify that the overlay layer is created in the Flutter view's pixel format.
  embedder->SetFlutterViewPixelFormat(MTLPixelFormatBGRA8Unorm);
  [self submitOverlayFrameWithEmbedder:embedder.get()
                           flutterView:flutterView
                      devicePixelRatio:2.0
                          paintOverlay:YES];
  UIView* oldClippingView = FindSubviewWithIdentifier(flutterView, @"platform_view[0].overlay[0]");
  CAMetalLayer* oldOverlayLayer = (CAMetalLayer*)OverlayLayerForClippingView(oldClippingView);
  XCTAssertNotNil(oldOverlayLayer);
  XCTAssertEqual(oldOverlayLayer.pixelFormat, MTLPixelFormatBGRA8Unorm);

  // Change the Flutter view's pixel format and submit another frame.
  // Verify that the frame displays a new overlay layer in the new format.
  // Verify that the views of the old overlay layer are removed.
  embedder->SetFlutterViewPixelFormat(MTLPixelFormatRGBA16Float);
  [self submitOverlayFrameWithEmbedder:embedder.get()
                           flutterView:flutterView
                      devicePixelRatio:2.0
                          paintOverlay:YES];
  UIView* newClippingView = FindSubviewWithIdentifier(flutterView, @"platform_view[0].overlay[0]");
  CAMetalLayer* newOverlayLayer = (CAMetalLayer*)OverlayLayerForClippingView(newClippingView);
  XCTAssertNotNil(newOverlayLayer);
  XCTAssertNotEqual(newOverlayLayer, oldOverlayLayer);
  XCTAssertEqual(newOverlayLayer.pixelFormat, MTLPixelFormatRGBA16Float);
  XCTAssertNil(oldClippingView.superview);
  XCTAssertNil(oldOverlayLayer.superlayer);
}

- (void)testSubmitFrameAddsAndRemovesOverlay {
  FlutterEngine* engine = [self createRunningEngine];
  FlutterView* flutterView = CreateOverlayTestFlutterView(engine);
  FlutterPlatformViewsController* flutterPlatformViewsController =
      [self createOverlayTestControllerWithFlutterView:flutterView];
  std::unique_ptr<flutter::ExternalViewEmbedder> embedder =
      std::make_unique<flutter::IOSExternalViewEmbedder>(
          flutterPlatformViewsController, engine.platformView->GetIosContext(),
          GetCurrentThreadTaskRunner(), GetCurrentThreadTaskRunner());

  // Submit a frame that paints a 30x30 point rect above the platform view.
  // Verify that an overlay that covers the rect is added above the platform view.
  [self submitOverlayFrameWithEmbedder:embedder.get()
                           flutterView:flutterView
                      devicePixelRatio:2.0
                          paintOverlay:YES];
  UIView* platformViewClippingView = FindTouchInterceptingView(gMockPlatformView).superview;
  UIView* clippingView = FindSubviewWithIdentifier(flutterView, @"platform_view[0].overlay[0]");
  XCTAssertNotNil(clippingView);
  XCTAssertEqualObjects(flutterView.subviews, (@[ platformViewClippingView, clippingView ]));
  XCTAssertTrue(CGRectEqualToRect(clippingView.frame, CGRectMake(20, 20, 30, 30)));
  CALayer* overlayLayer = OverlayLayerForClippingView(clippingView);
  XCTAssertNotNil(overlayLayer);

  // Submit a frame that paints nothing above the platform view.
  // Verify that the overlay's views are removed from the Flutter view, and its layer from its view.
  [self submitOverlayFrameWithEmbedder:embedder.get()
                           flutterView:flutterView
                      devicePixelRatio:2.0
                          paintOverlay:NO];
  XCTAssertNil(clippingView.superview);
  XCTAssertNil(overlayLayer.superlayer);
  XCTAssertEqualObjects(flutterView.subviews, @[ platformViewClippingView ]);

  // `OverlayLayerPool::RemoveUnusedLayers` keeps one layer in the pool, so the next frame that
  // needs an overlay reuses `overlayLayer`.
  // Verify that the reused layer is displayed in new views.
  [self submitOverlayFrameWithEmbedder:embedder.get()
                           flutterView:flutterView
                      devicePixelRatio:2.0
                          paintOverlay:YES];
  UIView* newClippingView = FindSubviewWithIdentifier(flutterView, @"platform_view[0].overlay[0]");
  XCTAssertNotNil(newClippingView);
  XCTAssertNotEqual(newClippingView, clippingView);
  XCTAssertEqual(OverlayLayerForClippingView(newClippingView), overlayLayer);
}

- (void)testOverlayLayerFillsFlutterViewWithoutAnimating {
  FlutterEngine* engine = [self createRunningEngine];
  FlutterView* flutterView = CreateOverlayTestFlutterView(engine);
  FlutterPlatformViewsController* flutterPlatformViewsController =
      [self createOverlayTestControllerWithFlutterView:flutterView];
  std::unique_ptr<flutter::ExternalViewEmbedder> embedder =
      std::make_unique<flutter::IOSExternalViewEmbedder>(
          flutterPlatformViewsController, engine.platformView->GetIosContext(),
          GetCurrentThreadTaskRunner(), GetCurrentThreadTaskRunner());

  // Verify that the overlay layer is the size of the Flutter view, and that setting its frame isn't
  // animated.
  [self submitOverlayFrameWithEmbedder:embedder.get()
                           flutterView:flutterView
                      devicePixelRatio:2.0
                          paintOverlay:YES];
  UIView* clippingView = FindSubviewWithIdentifier(flutterView, @"platform_view[0].overlay[0]");
  UIView* overlayView = clippingView.subviews.firstObject;
  CALayer* overlayLayer = OverlayLayerForClippingView(clippingView);
  XCTAssertTrue(CGRectEqualToRect(overlayView.bounds, flutterView.bounds));
  XCTAssertTrue(CGRectEqualToRect(overlayLayer.frame, overlayView.bounds));
  XCTAssertNil(overlayLayer.animationKeys);

  // Resize the Flutter view, as on rotation.
  // Verify that the overlay layer is resized with it, and that the resize isn't animated.
  flutterView.frame = CGRectMake(0, 0, 400, 600);
  [self submitOverlayFrameWithEmbedder:embedder.get()
                           flutterView:flutterView
                      devicePixelRatio:2.0
                          paintOverlay:YES];
  XCTAssertTrue(CGRectEqualToRect(overlayView.bounds, flutterView.bounds));
  XCTAssertTrue(CGRectEqualToRect(overlayLayer.frame, overlayView.bounds));
  XCTAssertNil(overlayLayer.animationKeys);
}

- (void)testOverlayLayerMatchesFlutterViewPixelFormat {
  FlutterEngine* engine = [self createRunningEngine];
  FlutterView* flutterView = CreateOverlayTestFlutterView(engine);
  FlutterPlatformViewsController* flutterPlatformViewsController =
      [self createOverlayTestControllerWithFlutterView:flutterView];
  std::unique_ptr<flutter::IOSExternalViewEmbedder> embedder =
      std::make_unique<flutter::IOSExternalViewEmbedder>(
          flutterPlatformViewsController, engine.platformView->GetIosContext(),
          GetCurrentThreadTaskRunner(), GetCurrentThreadTaskRunner());
  // `FlutterView` uses `MTLPixelFormatBGRA10_XR` for wide gamut, but the simulator doesn't support
  // IOSurface-backed XR10 textures, so the overlay can't render in that format here.
  // `MTLPixelFormatRGBA16Float` is also a wide gamut format.
  embedder->SetFlutterViewPixelFormat(MTLPixelFormatRGBA16Float);

  // Verify that the overlay layer has the Flutter view's wide gamut pixel format and colour space.
  [self submitOverlayFrameWithEmbedder:embedder.get()
                           flutterView:flutterView
                      devicePixelRatio:2.0
                          paintOverlay:YES];
  CAMetalLayer* overlayLayer = (CAMetalLayer*)OverlayLayerForClippingView(
      FindSubviewWithIdentifier(flutterView, @"platform_view[0].overlay[0]"));
  XCTAssertNotNil(overlayLayer);
  XCTAssertEqual(overlayLayer.pixelFormat, MTLPixelFormatRGBA16Float);
  XCTAssertNotNil((__bridge id)overlayLayer.colorspace);
}

- (void)testSurfacePixelFormatIsLayerPixelFormatWhenGPUSurfaceIsCreated {
  FlutterEngine* engine = [self createRunningEngine];
  CAMetalLayer* layer = [CAMetalLayer layer];
  layer.pixelFormat = MTLPixelFormatRGBA16Float;
  std::unique_ptr<flutter::IOSSurface> surface =
      flutter::IOSSurface::Create(engine.platformView->GetIosContext(), layer);

  // Verify that the surface takes the layer's pixel format when it creates its GPU surface.
  XCTAssertNotEqual(surface->CreateGPUSurface(), nullptr);
  XCTAssertEqual(surface->GetPixelFormat(), MTLPixelFormatRGBA16Float);

  // Verify that the surface keeps that pixel format until it creates its next GPU surface.
  layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
  XCTAssertEqual(surface->GetPixelFormat(), MTLPixelFormatRGBA16Float);
  XCTAssertNotEqual(surface->CreateGPUSurface(), nullptr);
  XCTAssertEqual(surface->GetPixelFormat(), MTLPixelFormatBGRA8Unorm);
}

- (void)testPlatformViewPassesFlutterViewPixelFormatToEmbedder {
  FlutterEngine* engine = [self createRunningEngine];
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:engine
                                                                                nibName:nil
                                                                                 bundle:nil];
  // Loading the view attaches it to the platform view.
  [viewController loadViewIfNeeded];
  FlutterView* flutterView = (FlutterView*)viewController.view;
  flutterView.frame = CGRectMake(0, 0, 500, 500);
  ((CAMetalLayer*)flutterView.layer).pixelFormat = MTLPixelFormatRGBA16Float;
  [self configureOverlayTestController:viewController.platformViewsController
                           flutterView:flutterView];
  flutter::PlatformViewIOS* platformView = engine.platformView;
  std::shared_ptr<flutter::ExternalViewEmbedder> embedder =
      platformView->CreateExternalViewEmbedder();

  // On the raster thread, create the Flutter view's surface, then submit a frame that needs an
  // overlay.
  XCTestExpectation* rasterTaskDone = [self expectationWithDescription:@"raster task done"];
  engine.shell.GetTaskRunners().GetRasterTaskRunner()->PostTask([&] {
    std::unique_ptr<flutter::Surface> surface = platformView->CreateRenderingSurface();
    XCTAssertTrue(surface != nullptr);
    [self submitOverlayFrameWithEmbedder:embedder.get()
                             flutterView:flutterView
                        devicePixelRatio:2.0
                            paintOverlay:YES];
    [rasterTaskDone fulfill];
  });
  [self waitForExpectations:@[ rasterTaskDone ] timeout:30];
  [self waitForPlatformThreadTasks];

  // Verify that the overlay layer has the pixel format of the Flutter view's surface.
  CAMetalLayer* overlayLayer = (CAMetalLayer*)OverlayLayerForClippingView(
      FindSubviewWithIdentifier(flutterView, @"platform_view[0].overlay[0]"));
  XCTAssertNotNil(overlayLayer);
  XCTAssertEqual(overlayLayer.pixelFormat, MTLPixelFormatRGBA16Float);
}

- (void)testOverlayLayerContentsScaleIsDevicePixelRatio {
  FlutterEngine* engine = [self createRunningEngine];
  FlutterView* flutterView = CreateOverlayTestFlutterView(engine);
  FlutterPlatformViewsController* flutterPlatformViewsController =
      [self createOverlayTestControllerWithFlutterView:flutterView];
  std::unique_ptr<flutter::ExternalViewEmbedder> embedder =
      std::make_unique<flutter::IOSExternalViewEmbedder>(
          flutterPlatformViewsController, engine.platformView->GetIosContext(),
          GetCurrentThreadTaskRunner(), GetCurrentThreadTaskRunner());

  // Verify that the overlay layer's scale is the frame's device pixel ratio, not the screen's.
  [self submitOverlayFrameWithEmbedder:embedder.get()
                           flutterView:flutterView
                      devicePixelRatio:3.0
                          paintOverlay:YES];
  CALayer* overlayLayer = OverlayLayerForClippingView(
      FindSubviewWithIdentifier(flutterView, @"platform_view[0].overlay[0]"));
  XCTAssertNotNil(overlayLayer);
  XCTAssertEqual(overlayLayer.contentsScale, 3.0);
  XCTAssertEqual(overlayLayer.rasterizationScale, 3.0);
}

// The raster thread must not wait on the platform thread to create overlay layers. The platform
// thread can itself be blocked waiting on the raster thread, for example in
// `Shell::OnPlatformViewDestroyed`, or in `SyncSwitch::SetSwitch` while the raster thread is
// drawing, in which case the two threads deadlock.
- (void)testSubmitFrameDoesNotWaitOnPlatformThreadToCreateOverlays {
  // Create an IOSContext.
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar"];
  [engine run];
  XCTAssertTrue(engine.platformView != nullptr);
  auto ios_context = engine.platformView->GetIosContext();

  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id value) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @0,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];
  // The overlay is created with the pixel format of the Flutter view, so this needs to be a
  // FlutterView.
  FlutterView* flutterView =
      [[FlutterView alloc] initWithDelegate:(id<FlutterViewEngineDelegate>)engine
                                     opaque:YES
                            enableWideGamut:NO];
  flutterView.frame = CGRectMake(0, 0, 500, 500);
  flutterPlatformViewsController.flutterView = flutterView;

  // From a separate raster thread, submit a frame that paints a rect above the platform view.
  // The layer pool is empty, so the frame needs a new overlay layer.
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  dispatch_semaphore_t submitted = dispatch_semaphore_create(0);
  XCTestExpectation* rasterTaskDone = [self expectationWithDescription:@"raster task done"];
  fml::Thread rasterThread("raster");
  std::unique_ptr<flutter::ExternalViewEmbedder> embedder =
      std::make_unique<flutter::IOSExternalViewEmbedder>(flutterPlatformViewsController,
                                                         ios_context, GetCurrentThreadTaskRunner(),
                                                         rasterThread.GetTaskRunner());
  rasterThread.GetTaskRunner()->PostTask([&] {
    flutter::DlISize frameSize(500 * screenScale, 500 * screenScale);
    flutter::DlMatrix screenScaleMatrix =
        flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
    flutter::DlMatrix translateMatrix = flutter::DlMatrix::MakeTranslation({10, 10});
    flutter::MutatorsStack stack;
    stack.PushTransform(screenScaleMatrix);
    stack.PushTransform(translateMatrix);

    embedder->PrepareFlutterView(frameSize, screenScale);
    embedder->PrerollCompositeEmbeddedView(
        0, std::make_unique<flutter::EmbeddedViewParams>(screenScaleMatrix * translateMatrix,
                                                         flutter::DlSize(100, 100), stack));
    flutter::DlCanvas* canvas = embedder->CompositeEmbeddedView(0);
    canvas->DrawRect(flutter::DlRect::MakeXYWH(20 * screenScale, 20 * screenScale, 30 * screenScale,
                                               30 * screenScale),
                     flutter::DlPaint(flutter::DlColor::kRed()));
    embedder->SubmitFlutterView(flutter::kFlutterImplicitViewId, nullptr, nullptr,
                                CreateTestSurfaceFrame());
    dispatch_semaphore_signal(submitted);
    [rasterTaskDone fulfill];
  });

  // Block the platform thread without running its run loop, as it would be while waiting on the
  // raster thread. The raster thread must still finish submitting the frame.
  long timedOut =
      dispatch_semaphore_wait(submitted, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
  XCTAssertEqual(timedOut, 0, @"SubmitFlutterView waited on the platform thread.");

  // Let the platform thread run its tasks, which presents the frame.
  [self waitForExpectations:@[ rasterTaskDone ] timeout:30];
  rasterThread.Join();
  [self waitForPlatformThreadTasks];

  // Verify the frame was presented with an overlay above the platform view.
  NSPredicate* isOverlay =
      [NSPredicate predicateWithBlock:^BOOL(UIView* view, NSDictionary* bindings) {
        return [view.accessibilityIdentifier isEqualToString:@"platform_view[0].overlay[0]"];
      }];
  XCTAssertEqual([flutterView.subviews filteredArrayUsingPredicate:isOverlay].count, 1u);
}

// Runs the platform thread's run loop until the tasks posted to it so far have run.
- (void)waitForPlatformThreadTasks {
  XCTestExpectation* drained = [self expectationWithDescription:@"platform thread tasks run"];
  [GetDefaultTaskRunner() postTask:^{
    [drained fulfill];
  }];
  [self waitForExpectations:@[ drained ] timeout:30];
}

- (void)testOverlayContentsScaleFollowsDevicePixelRatio {
  FlutterEngine* engine = [self createRunningEngine];
  FlutterView* flutterView = CreateOverlayTestFlutterView(engine);
  FlutterPlatformViewsController* flutterPlatformViewsController =
      [self createOverlayTestControllerWithFlutterView:flutterView];
  std::unique_ptr<flutter::ExternalViewEmbedder> embedder =
      std::make_unique<flutter::IOSExternalViewEmbedder>(
          flutterPlatformViewsController, engine.platformView->GetIosContext(),
          GetCurrentThreadTaskRunner(), GetCurrentThreadTaskRunner());

  [self submitOverlayFrameWithEmbedder:embedder.get()
                           flutterView:flutterView
                      devicePixelRatio:2.0
                          paintOverlay:YES];
  CALayer* overlayLayer = OverlayLayerForClippingView(
      FindSubviewWithIdentifier(flutterView, @"platform_view[0].overlay[0]"));
  XCTAssertNotNil(overlayLayer);
  XCTAssertEqual(overlayLayer.contentsScale, 2.0);

  // Verify that when the device pixel ratio changes, the same overlay layer is displayed at the new
  // scale, without animating.
  [self submitOverlayFrameWithEmbedder:embedder.get()
                           flutterView:flutterView
                      devicePixelRatio:3.0
                          paintOverlay:YES];
  XCTAssertEqual(OverlayLayerForClippingView(
                     FindSubviewWithIdentifier(flutterView, @"platform_view[0].overlay[0]")),
                 overlayLayer);
  XCTAssertEqual(overlayLayer.contentsScale, 3.0);
  XCTAssertEqual(overlayLayer.rasterizationScale, 3.0);
  XCTAssertNil(overlayLayer.animationKeys);
}

- (void)testSubmitFrameWithoutFlutterViewCompositesOnceFlutterViewIsSet {
  FlutterEngine* engine = [self createRunningEngine];
  FlutterView* flutterView = CreateOverlayTestFlutterView(engine);
  FlutterPlatformViewsController* flutterPlatformViewsController =
      [self createOverlayTestControllerWithFlutterView:nil];
  std::unique_ptr<flutter::ExternalViewEmbedder> embedder =
      std::make_unique<flutter::IOSExternalViewEmbedder>(
          flutterPlatformViewsController, engine.platformView->GetIosContext(),
          GetCurrentThreadTaskRunner(), GetCurrentThreadTaskRunner());

  // Submit a frame that needs an overlay while there is no Flutter view.
  // Verify that neither the platform view nor the overlay is added to `flutterView`.
  [self submitOverlayFrameWithEmbedder:embedder.get()
                           flutterView:flutterView
                      devicePixelRatio:2.0
                          paintOverlay:YES];
  FlutterTouchInterceptingView* touchInterceptor = FindTouchInterceptingView(gMockPlatformView);
  XCTAssertNotNil(touchInterceptor);
  XCTAssertFalse([touchInterceptor isDescendantOfView:flutterView]);
  XCTAssertNil(FindSubviewWithIdentifier(flutterView, @"platform_view[0].overlay[0]"));

  // compositeLayer: resets the interceptor's alpha to 1.
  // Set it to a different value so we can detect whether the view was recomposited below.
  touchInterceptor.alpha = 0.5;

  // Verify that once the Flutter view is set, the next frame composites the platform view, even
  // when its params are identical, and adds it and the overlay to the Flutter view.
  flutterPlatformViewsController.flutterView = flutterView;
  [self submitOverlayFrameWithEmbedder:embedder.get()
                           flutterView:flutterView
                      devicePixelRatio:2.0
                          paintOverlay:YES];
  XCTAssertEqual(touchInterceptor.alpha, 1.0);
  XCTAssertTrue([touchInterceptor isDescendantOfView:flutterView]);
  XCTAssertNotNil(FindSubviewWithIdentifier(flutterView, @"platform_view[0].overlay[0]"));
}

- (void)testFlutterPlatformViewControllerSubmitFramePreservingFrameDamage {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  std::unique_ptr<flutter::ExternalViewEmbedder> embedder =
      CreateTestExternalViewEmbedder(flutterPlatformViewsController);
  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 500, 500)];
  flutterPlatformViewsController.flutterView = flutterView;

  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @0,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  // This overwrites `gMockPlatformView` to another view.
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @1,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  embedder->PrepareFlutterView(flutter::DlISize(300, 300), [UIScreen mainScreen].scale);
  flutter::MutatorsStack stack;
  flutter::DlMatrix finalMatrix;
  auto embeddedViewParams1 =
      std::make_unique<flutter::EmbeddedViewParams>(finalMatrix, flutter::DlSize(300, 300), stack);
  embedder->PrerollCompositeEmbeddedView(0, std::move(embeddedViewParams1));

  auto embeddedViewParams2 =
      std::make_unique<flutter::EmbeddedViewParams>(finalMatrix, flutter::DlSize(500, 500), stack);
  embedder->PrerollCompositeEmbeddedView(1, std::move(embeddedViewParams2));

  std::optional<flutter::SurfaceFrame::SubmitInfo> submit_info;
  auto mock_surface = CreateTestSurfaceFrame(
      [](const flutter::SurfaceFrame& surface_frame, flutter::DlCanvas* canvas) { return true; },
      [&](const flutter::SurfaceFrame& surface_frame) {
        submit_info = surface_frame.submit_info();
        return true;
      });
  mock_surface->set_submit_info({
      .frame_damage = flutter::DlIRect::MakeWH(800, 600),
      .buffer_damage = flutter::DlIRect::MakeWH(400, 600),
  });

  embedder->SubmitFlutterView(flutter::kFlutterImplicitViewId, nullptr, nullptr,
                              std::move(mock_surface));

  XCTAssertTrue(submit_info.has_value());
  XCTAssertEqual(*submit_info->frame_damage, flutter::DlIRect::MakeWH(800, 600));
  XCTAssertEqual(*submit_info->buffer_damage, flutter::DlIRect::MakeWH(400, 600));
}

- (void)testClipSuperellipse {
  FlutterPlatformViewsController* flutterPlatformViewsController =
      CreateTestPlatformViewsController(self.name);
  FlutterPlatformViewsTestMockFlutterPlatformFactory* factory =
      [[FlutterPlatformViewsTestMockFlutterPlatformFactory alloc] init];
  [flutterPlatformViewsController
                   registerViewFactory:factory
                                withId:@"MockFlutterPlatformView"
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  FlutterResult result = ^(id result) {
  };
  [flutterPlatformViewsController
      onMethodCall:[FlutterMethodCall methodCallWithMethodName:@"create"
                                                     arguments:@{
                                                       @"id" : @2,
                                                       @"viewType" : @"MockFlutterPlatformView",
                                                       @"gestureBlockingPolicy" : @"eager"
                                                     }]
            result:result];

  XCTAssertNotNil(gMockPlatformView);

  UIView* flutterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
  flutterPlatformViewsController.flutterView = flutterView;
  // Create embedded view params
  flutter::MutatorsStack stack;
  // Layer tree always pushes a screen scale factor to the stack
  flutter::DlScalar screenScale = [UIScreen mainScreen].scale;
  flutter::DlMatrix screenScaleMatrix = flutter::DlMatrix::MakeScale({screenScale, screenScale, 1});
  stack.PushTransform(screenScaleMatrix);
  // Push a clip superellipse
  flutter::DlRect rect = flutter::DlRect::MakeXYWH(3, 3, 5, 5);
  stack.PushClipRSE(flutter::DlRoundSuperellipse::MakeOval(rect));

  flutter::EmbeddedViewParams embeddedViewParams(screenScaleMatrix, flutter::DlSize(10, 10), stack);

  CompositeView(flutterPlatformViewsController, 2, embeddedViewParams);

  gMockPlatformView.backgroundColor = UIColor.redColor;
  XCTAssertTrue([gMockPlatformView.superview.superview isKindOfClass:ChildClippingView.class]);
  ChildClippingView* childClippingView = (ChildClippingView*)gMockPlatformView.superview.superview;
  [flutterView addSubview:childClippingView];

  [flutterView setNeedsLayout];
  [flutterView layoutIfNeeded];

  CGPoint corners[] = {CGPointMake(rect.GetLeft(), rect.GetTop()),
                       CGPointMake(rect.GetRight(), rect.GetTop()),
                       CGPointMake(rect.GetLeft(), rect.GetBottom()),
                       CGPointMake(rect.GetRight(), rect.GetBottom())};
  for (auto point : corners) {
    int alpha = [self alphaOfPoint:point onView:flutterView];
    XCTAssertNotEqual(alpha, 255);
  }
  CGPoint center =
      CGPointMake(rect.GetLeft() + rect.GetWidth() / 2, rect.GetTop() + rect.GetHeight() / 2);
  int alpha = [self alphaOfPoint:center onView:flutterView];
  XCTAssertEqual(alpha, 255);
}

@end
