// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#import <OCMock/OCMock.h>
#import <XCTest/XCTest.h>

#include "flutter/fml/platform/darwin/message_loop_darwin.h"
#import "flutter/lib/ui/window/platform_configuration.h"
#include "flutter/lib/ui/window/pointer_data.h"
#include "flutter/lib/ui/window/pointer_data_packet.h"
#import "flutter/lib/ui/window/viewport_metrics.h"
#import "flutter/shell/platform/darwin/common/framework/Headers/FlutterBinaryMessenger.h"
#import "flutter/shell/platform/darwin/common/framework/Headers/FlutterHourFormat.h"
#import "flutter/shell/platform/darwin/common/framework/Headers/FlutterMacros.h"
#import "flutter/shell/platform/darwin/ios/InternalFlutterSwift/InternalFlutterSwift.h"
#import "flutter/shell/platform/darwin/ios/framework/Headers/FlutterViewController.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterAppDelegate_Internal.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterEmbedderKeyResponder.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterEngine+TaskRunners.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterEngine+Test.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterEngine_Internal.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterFMLTaskRunner+FML.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterFakeKeyEvents.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterIOSPointerEvent.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterPluginAppLifeCycleDelegate_internal.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterSharedApplication.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterTextInputPlugin.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterView.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterViewController_Internal.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/UIViewController+FlutterScreenAndSceneIfLoaded.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/vsync_waiter_ios.h"
#import "flutter/shell/platform/embedder/embedder.h"
#import "flutter/testing/ios/IosUnitTests/App/AppDelegate.h"
#import "flutter/third_party/spring_animation/spring_animation.h"

FLUTTER_ASSERT_ARC

using namespace flutter::testing;

typedef void (^FlutterKeyboardAnimationCallback)(NSTimeInterval targetTime);

@interface FlutterKeyboardInsetManager (Test)
- (void)setUpKeyboardAnimationVsyncClient:
    (FlutterKeyboardAnimationCallback)keyboardAnimationCallback;
@property(nonatomic, assign, readwrite) CGFloat targetViewInsetBottom;
@property(nonatomic, assign) BOOL keyboardAnimationIsShowing;
@property(nonatomic, weak) id<FlutterKeyboardInsetManagerDelegate> delegate;
@property(nonatomic, strong) FlutterVSyncClient* keyboardAnimationVSyncClient;
@property(nonatomic, assign) BOOL isKeyboardInOrTransitioningFromBackground;
- (void)handleKeyboardNotification:(NSNotification*)notification;
- (BOOL)isKeyboardNotificationForDifferentView:(NSNotification*)notification;
- (CGFloat)calculateKeyboardInset:(CGRect)keyboardFrame
                     keyboardMode:(FlutterKeyboardMode)keyboardMode;
- (BOOL)shouldIgnoreKeyboardNotification:(NSNotification*)notification;
- (FlutterKeyboardMode)calculateKeyboardAttachMode:(NSNotification*)notification;
- (CGFloat)calculateMultitaskingAdjustment:(CGRect)screenRect keyboardFrame:(CGRect)keyboardFrame;
- (void)startKeyBoardAnimation:(NSTimeInterval)duration;
- (void)hideKeyboardImmediately;
- (UIView*)keyboardAnimationView;
- (SpringAnimation*)keyboardSpringAnimation;
- (void)setUpKeyboardSpringAnimationIfNeeded:(CAAnimation*)keyboardAnimation;
- (void)ensureViewportMetricsIsCorrect;
- (void)invalidateKeyboardAnimationVSyncClient;
@end

// A fake keyboard inset manager.
//
// Used to verify that FlutterViewController drives the manager through the
// FlutterKeyboardInsetManagerProtocol (e.g. on viewDidDisappear), while
// avoiding the need to set up and perform real animations.
@interface FakeFlutterKeyboardInsetManager : NSObject <FlutterKeyboardInsetManagerProtocol>
@property(nonatomic, assign) CGFloat targetViewInsetBottom;
@property(nonatomic, assign) BOOL isKeyboardInOrTransitioningFromBackground;
@property(nonatomic, strong) FlutterVSyncClient* keyboardAnimationVSyncClient;
@property(nonatomic, assign) BOOL didCallEnsureViewportMetricsIsCorrect;
@property(nonatomic, assign) BOOL didCallInvalidateKeyboardAnimationVSyncClient;

- (instancetype)initWithDelegate:(id<FlutterKeyboardInsetManagerDelegate>)delegate;
@end

@implementation FakeFlutterKeyboardInsetManager {
  __weak id<FlutterKeyboardInsetManagerDelegate> _delegate;
}

- (instancetype)initWithDelegate:(id<FlutterKeyboardInsetManagerDelegate>)delegate {
  self = [super init];
  if (self) {
    _delegate = delegate;
  }
  return self;
}

- (void)setDelegate:(id<FlutterKeyboardInsetManagerDelegate>)delegate {
  _delegate = delegate;
}

- (id<FlutterKeyboardInsetManagerDelegate>)delegate {
  return _delegate;
}

- (void)startKeyBoardAnimation:(NSTimeInterval)duration {
}

- (void)handleKeyboardNotification:(NSNotification*)notification {
}

- (void)setUpKeyboardAnimationVsyncClient:(FlutterKeyboardAnimationCallback)animationCallback {
  self.keyboardAnimationVSyncClient = nil;
}

- (void)invalidate {
}

- (void)setUpKeyboardSpringAnimationIfNeeded:(CAAnimation*)keyboardAnimation {
}

- (BOOL)shouldIgnoreKeyboardNotification:(NSNotification*)notification {
  return NO;
}

- (FlutterKeyboardMode)calculateKeyboardAttachMode:(NSNotification*)notification {
  return FlutterKeyboardModeHidden;
}

- (void)ensureViewportMetricsIsCorrect {
  self.didCallEnsureViewportMetricsIsCorrect = YES;
}

- (void)invalidateKeyboardAnimationVSyncClient {
  self.didCallInvalidateKeyboardAnimationVSyncClient = YES;
}

- (void)hideKeyboardImmediately {
  [self ensureViewportMetricsIsCorrect];
  [self invalidateKeyboardAnimationVSyncClient];
}

- (SpringAnimation*)keyboardSpringAnimation {
  return nullptr;
}

- (UIView*)keyboardAnimationView {
  return nullptr;
}

@end

@interface TestKeyboardInsetDelegate : NSObject <FlutterKeyboardInsetManagerDelegate>
@property(nonatomic, strong) UIScreen* mockScreen;
@property(nonatomic, strong) UIView* mockView;
@property(nonatomic, strong) FlutterEngine* mockEngine;
@property(nonatomic, assign) CGFloat currentInset;
@property(nonatomic, copy) void (^updateViewportMetricsBlock)(CGFloat inset);
@property(nonatomic, assign) BOOL isViewLoaded;
@property(nonatomic, assign) BOOL mockIsPadInSlideOverOrStageManagerMode;
@property(nonatomic, assign) CGRect mockConvertedViewRect;
@property(nonatomic, strong) FlutterFMLTaskRunner* mockTaskRunner;
@end

@implementation TestKeyboardInsetDelegate

- (instancetype)init {
  if (self = [super init]) {
    fml::MessageLoop::EnsureInitializedForCurrentThread();
    _mockTaskRunner = [[FlutterFMLTaskRunner alloc]
        initWithTaskRunner:fml::MessageLoop::GetCurrent().GetTaskRunner()];
  }
  return self;
}

- (FlutterFMLTaskRunner*)uiTaskRunner {
  return self.mockTaskRunner;
}

- (void)updateViewportMetricsWithInset:(CGFloat)inset {
  self.currentInset = inset;
  if (self.updateViewportMetricsBlock) {
    self.updateViewportMetricsBlock(inset);
  }
}

- (CGFloat)physicalViewInsetBottom {
  return self.currentInset;
}

- (UIView*)view {
  return self.mockView;
}

- (FlutterEngine*)engine {
  return self.mockEngine;
}

- (UIScreen*)flutterScreenIfViewLoaded {
  return self.mockScreen;
}

- (BOOL)isPadInSlideOverOrStageManagerMode {
  return self.mockIsPadInSlideOverOrStageManagerMode;
}

- (CGRect)convertViewRectToScreen:(CGRect)rect {
  return self.mockConvertedViewRect;
}

@end

/// A view controller that allows headless execution in the engine it creates.
@interface FlutterHeadlessAllowedViewController : FlutterViewController
@end

@implementation FlutterHeadlessAllowedViewController
- (BOOL)engineAllowHeadlessExecution {
  return YES;
}
@end

/// Sometimes we have to use a custom mock to avoid retain cycles in OCMock.
/// Used for testing low memory notification.
@interface FlutterEnginePartialMock : FlutterEngine

@property(nonatomic, strong) FlutterBasicMessageChannel* lifecycleChannel;
@property(nonatomic, strong) FlutterBasicMessageChannel* keyEventChannel;
@property(nonatomic, weak) FlutterViewController* viewController;
@property(nonatomic, strong) FlutterTextInputPlugin* textInputPlugin;
@property(nonatomic, assign) BOOL didCallNotifyLowMemory;
@property(nonatomic, strong) FlutterFMLTaskRunner* uiTaskRunner;

- (FlutterTextInputPlugin*)textInputPlugin;

- (void)sendKeyEvent:(const FlutterKeyEvent&)event
            callback:(nullable FlutterKeyEventCallback)callback
            userData:(nullable void*)userData;

- (nullable FlutterFMLTaskRunner*)uiTaskRunner;
- (BOOL)runWithEntrypoint:(nullable NSString*)entrypoint;
- (void)attachView;
@end

@implementation FlutterEnginePartialMock

// Synthesize properties declared readonly in FlutterEngine.
@synthesize lifecycleChannel;
@synthesize keyEventChannel;
@synthesize viewController;
@synthesize textInputPlugin;

- (void)notifyLowMemory {
  _didCallNotifyLowMemory = YES;
}

- (instancetype)init {
  if (self = [super init]) {
    fml::MessageLoop::EnsureInitializedForCurrentThread();
    _uiTaskRunner = [[FlutterFMLTaskRunner alloc]
        initWithTaskRunner:fml::MessageLoop::GetCurrent().GetTaskRunner()];
  }
  return self;
}

- (nullable FlutterFMLTaskRunner*)uiTaskRunner {
  return _uiTaskRunner;
}

- (BOOL)runWithEntrypoint:(nullable NSString*)entrypoint {
  return YES;
}

- (void)attachView {
  // Do nothing to avoid crash when platformView is nil on bots.
}

- (void)sendKeyEvent:(const FlutterKeyEvent&)event
            callback:(FlutterKeyEventCallback)callback
            userData:(void*)userData API_AVAILABLE(ios(9.0)) {
  if (callback == nil) {
    return;
  }
  // NSAssert(callback != nullptr, @"Invalid callback");
  // Response is async, so we have to post it to the run loop instead of calling
  // it directly.
  CFRunLoopPerformBlock(CFRunLoopGetCurrent(), fml::MessageLoopDarwin::kMessageLoopCFRunLoopMode,
                        ^() {
                          callback(true, userData);
                        });
}
@end

// Mutable status bar state read live by the OCMock stubs in the iOS 26+ safe area
// correction tests, so that a single test can change status bar visibility or height
// partway through.
@interface FlutterFakeStatusBarState : NSObject
@property(nonatomic, assign) BOOL hidden;
@property(nonatomic, assign) CGFloat height;
@end

@implementation FlutterFakeStatusBarState
@end

@interface FlutterEngineForPaddingTest : FlutterEnginePartialMock
@property(nonatomic, assign) double capturedPhysicalPaddingTop;
@property(nonatomic, assign) BOOL didCallUpdateViewportMetrics;
@end

@implementation FlutterEngineForPaddingTest
- (void)updateViewportMetrics:(flutter::ViewportMetrics)metrics {
  _capturedPhysicalPaddingTop = metrics.physical_padding_top;
  _didCallUpdateViewportMetrics = YES;
}
@end

@interface FlutterEngine ()
- (BOOL)createShell:(NSString*)entrypoint
         libraryURI:(NSString*)libraryURI
       initialRoute:(NSString*)initialRoute;
- (void)dispatchPointerDataPacket:(std::unique_ptr<flutter::PointerDataPacket>)packet;
- (void)updateViewportMetrics:(flutter::ViewportMetrics)viewportMetrics;
- (void)attachView;
@end

@interface FlutterEngine (TestLowMemory)
- (void)notifyLowMemory;
@end

extern NSNotificationName const FlutterViewControllerWillDealloc;

/// A simple mock class for FlutterEngine.
///
/// OCMClassMock can't be used for FlutterEngine sometimes because OCMock retains arguments to
/// invocations and since the init for FlutterViewController calls a method on the
/// FlutterEngine it creates a retain cycle that stops us from testing behaviors related to
/// deleting FlutterViewControllers.
///
/// Used for testing deallocation.
@interface MockEngine : NSObject
@property(nonatomic, strong) FlutterDartProject* project;
@end

@implementation MockEngine
- (FlutterViewController*)viewController {
  return nil;
}
- (void)setViewController:(FlutterViewController*)viewController {
  // noop
}
@end

@interface FlutterKeyboardManager (Tests)
@property(nonatomic, retain, readonly)
    NSMutableArray<id<FlutterKeyPrimaryResponder>>* primaryResponders;
@end

@interface FlutterEmbedderKeyResponder (Tests)
@property(nonatomic, copy, readonly) FlutterSendKeyEvent sendEvent;
@end

@interface NSObject (Tests)
@property(nonatomic, strong) FlutterEngine* mockLaunchEngine;
@end

@interface FlutterViewController (Tests) <FlutterKeyboardInsetManagerDelegate>

@property(nonatomic, assign) double targetViewInsetBottom;
@property(nonatomic, assign) BOOL keyboardAnimationIsShowing;
@property(nonatomic, strong) FlutterVSyncClient* keyboardAnimationVSyncClient;
@property(nonatomic, strong) FlutterVSyncClient* touchRateCorrectionVSyncClient;
@property(nonatomic, assign) BOOL awokenFromNib;
@property(nonatomic, strong) UIScrollView* scrollView;
@property(nonatomic, assign) BOOL flutterPrefersStatusBarHidden;
@property(nonatomic, strong) NSMutableSet<NSNumber*>* ongoingTouches;
@property(nonatomic, assign) NSTimeInterval scrollInertiaEventStartline;
@property(nonatomic, assign) NSTimeInterval scrollInertiaEventAppKitDeadline;
@property(nonatomic, strong) UIHoverGestureRecognizer* hoverGestureRecognizer;
@property(nonatomic, strong) UIPanGestureRecognizer* continuousScrollingPanGestureRecognizer;
@property(nonatomic, strong) UIRotationGestureRecognizer* rotationGestureRecognizer;

- (void)setViewportMetricsPaddings;
- (void)surfaceUpdated:(BOOL)appeared;
- (void)performOrientationUpdate:(UIInterfaceOrientationMask)new_preferences;
- (void)handlePressEvent:(FlutterUIPressProxy*)press
              nextAction:(void (^)())next API_AVAILABLE(ios(13.4));
- (void)flushOngoingTouches;
- (void)forceTouchesCancelled:(NSSet*)touches;
- (BOOL)gestureRecognizer:(UIGestureRecognizer*)gestureRecognizer
       shouldReceiveEvent:(UIEvent*)event API_AVAILABLE(ios(13.4));
- (void)hoverEvent:(UIHoverGestureRecognizer*)recognizer API_AVAILABLE(ios(13.4));
- (void)discreteScrollEvent:(UIPanGestureRecognizer*)recognizer;
- (void)continuousScrollEvent:(UIPanGestureRecognizer*)recognizer API_AVAILABLE(ios(13.4));
- (void)pinchEvent:(UIPinchGestureRecognizer*)recognizer API_AVAILABLE(ios(13.4));
- (void)updateViewportMetricsIfNeeded;
- (void)updateAutoResizeConstraints;
- (void)checkAndUpdateAutoResizeConstraints;
- (void)onUserSettingsChanged:(NSNotification*)notification;
- (void)applicationWillTerminate:(NSNotification*)notification;
- (void)goToApplicationLifecycle:(nonnull NSString*)state;

- (void)addInternalPlugins;
- (FlutterIOSPointerEvent)generatePointerEventForFake;
- (void)dispatchTouches:(NSSet*)touches
    pointerPhaseOverride:(FlutterPointerPhase*)phaseOverride
                   event:(UIEvent*)event;
- (void)sharedSetupWithProject:(nullable FlutterDartProject*)project
                  initialRoute:(nullable NSString*)initialRoute;
- (void)applicationBecameActive:(NSNotification*)notification;
- (void)applicationWillResignActive:(NSNotification*)notification;
- (void)applicationWillTerminate:(NSNotification*)notification;
- (void)applicationDidEnterBackground:(NSNotification*)notification;
- (void)applicationWillEnterForeground:(NSNotification*)notification;
- (void)sceneBecameActive:(NSNotification*)notification API_AVAILABLE(ios(13.0));
- (void)sceneWillResignActive:(NSNotification*)notification API_AVAILABLE(ios(13.0));
- (void)sceneWillDisconnect:(NSNotification*)notification API_AVAILABLE(ios(13.0));
- (void)sceneDidEnterBackground:(NSNotification*)notification API_AVAILABLE(ios(13.0));
- (void)sceneWillEnterForeground:(NSNotification*)notification API_AVAILABLE(ios(13.0));
- (void)onAccessibilityStatusChanged:(NSNotification*)notification;
@end

@interface FlutterViewControllerTest : XCTestCase
@property(nonatomic, strong) id mockEngine;
@property(nonatomic, strong) id mockTextInputPlugin;
@property(nonatomic, strong) id messageSent;
- (void)sendMessage:(id _Nullable)message reply:(FlutterReply _Nullable)callback;
@end

@interface UITouch ()

@property(nonatomic, readwrite) UITouchPhase phase;

@end

/// A `FlutterEngine` that saves received `PointerData`s instead of forwarding to the shell.
@interface PointerDataCapturingEngine : FlutterEngine
- (const std::vector<flutter::PointerData>&)capturedPointerData;
@end

@implementation PointerDataCapturingEngine {
  std::vector<flutter::PointerData> _capturedPointerData;
}

- (void)dispatchPointerDataPacket:(std::unique_ptr<flutter::PointerDataPacket>)packet {
  for (size_t i = 0; i < packet->GetLength(); i++) {
    _capturedPointerData.push_back(packet->GetPointerData(i));
  }
}

- (const std::vector<flutter::PointerData>&)capturedPointerData {
  return _capturedPointerData;
}

@end

@implementation FlutterViewControllerTest

- (void)setUp {
  self.mockEngine = OCMClassMock([FlutterEngine class]);
  self.mockTextInputPlugin = OCMClassMock([FlutterTextInputPlugin class]);
  OCMStub([self.mockEngine textInputPlugin]).andReturn(self.mockTextInputPlugin);
  self.messageSent = nil;
}

- (void)tearDown {
  // We stop mocking here to avoid retain cycles that stop
  // FlutterViewControllers from deallocing.
  [self.mockEngine stopMocking];
  self.mockEngine = nil;
  self.mockTextInputPlugin = nil;
  self.messageSent = nil;
}

- (id)setUpMockScreen {
  UIScreen* mockScreen = OCMClassMock([UIScreen class]);
  // iPhone 14 pixels
  CGRect screenBounds = CGRectMake(0, 0, 1170, 2532);
  OCMStub([mockScreen bounds]).andReturn(screenBounds);
  CGFloat screenScale = 1;
  OCMStub([mockScreen scale]).andReturn(screenScale);

  return mockScreen;
}

- (id)setUpMockView:(FlutterViewController*)viewControllerMock
             screen:(UIScreen*)screen
          viewFrame:(CGRect)viewFrame
     convertedFrame:(CGRect)convertedFrame {
  OCMStub([viewControllerMock flutterScreenIfViewLoaded]).andReturn(screen);
  UIView* view = [[UIView alloc] initWithFrame:viewFrame];
  UIWindow* window = [[UIWindow alloc] initWithFrame:viewFrame];
  [window addSubview:view];

  OCMStub([viewControllerMock viewIfLoaded]).andReturn(view);
  OCMStub([viewControllerMock view]).andReturn(view);

  return view;
}

// Verifies that `engineAllowHeadlessExecution` can be set through key-value coding.
// The property is readonly and has no setter, so Interface Builder's User Defined Runtime
// Attributes set the synthesized instance variable directly via KVC. If we ever declared a getter
// or marked the poperty @dynamic, it would break.
//
// Interface Builder applies runtime attributes during nib loading, before `awakeFromNib` creates
// the engine. Only the value in place at that point reaches the engine.
- (void)testEngineAllowHeadlessExecutionIsSettableViaKeyValueCoding {
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithProject:nil
                                                                                 nibName:nil
                                                                                  bundle:nil];
  XCTAssertFalse(viewController.engineAllowHeadlessExecution);

  // Verify set via key-value coding.
  [viewController setValue:@YES forKey:@"engineAllowHeadlessExecution"];
  XCTAssertTrue(viewController.engineAllowHeadlessExecution);
}

// Verifies that an implicitly created engine sets `allowHeadlessExecution` based on the view
// controller's `engineAllowHeadlessExecution`.
- (void)testImplicitEngineTakesAllowHeadlessExecutionFromViewController {
  // Verify allowHeadlessExecution is NO by default.
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithProject:nil
                                                                                 nibName:nil
                                                                                  bundle:nil];
  XCTAssertFalse(viewController.engine.allowHeadlessExecution);

  // Verify allowHeadlessExecution is YES when the VC allows it.
  FlutterViewController* headlessViewController =
      [[FlutterHeadlessAllowedViewController alloc] initWithProject:nil nibName:nil bundle:nil];
  XCTAssertTrue(headlessViewController.engine.allowHeadlessExecution);
}

- (void)testStartKeyboardAnimationWillInvokeSetupKeyboardSpringAnimationIfNeeded {
  FlutterEnginePartialMock* engine = [[FlutterEnginePartialMock alloc] init];
  [engine runWithEntrypoint:nil];
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:engine
                                                                                nibName:nil
                                                                                 bundle:nil];
  FlutterViewController* viewControllerMock = OCMPartialMock(viewController);
  OCMStub([viewControllerMock isViewLoaded]).andReturn(YES);
  __unused UIView* dummyView = [viewControllerMock view];
  viewController.keyboardInsetManager.delegate =
      (id<FlutterKeyboardInsetManagerDelegate>)viewControllerMock;

  engine.viewController = viewControllerMock;

  FlutterKeyboardInsetManager* manager =
      (FlutterKeyboardInsetManager*)viewController.keyboardInsetManager;

  // Pre-seed a spring animation. startKeyBoardAnimation: must call
  // setUpKeyboardSpringAnimationIfNeeded:, which clears it back to nil since the UIView animation
  // produces no "position" CASpringAnimation to derive one from.
  manager.targetViewInsetBottom = 320;
  manager.keyboardSpringAnimation = [[SpringAnimation alloc] initWithStiffness:100
                                                                       damping:10
                                                                          mass:1
                                                               initialVelocity:0
                                                                     fromValue:0
                                                                       toValue:320];
  XCTAssertNotNil(manager.keyboardSpringAnimation);
  [manager startKeyBoardAnimation:0.25];
  XCTAssertNil(manager.keyboardSpringAnimation);
}

- (void)testSetupKeyboardSpringAnimationIfNeeded {
  FlutterViewController* viewController =
      [[FlutterViewController alloc] initWithEngine:self.mockEngine nibName:nil bundle:nil];
  FlutterViewController* viewControllerMock = OCMPartialMock(viewController);
  viewController.keyboardInsetManager.delegate =
      (id<FlutterKeyboardInsetManagerDelegate>)viewControllerMock;
  UIScreen* screen = [self setUpMockScreen];
  CGRect viewFrame = screen.bounds;
  [self setUpMockView:viewControllerMock
               screen:screen
            viewFrame:viewFrame
       convertedFrame:viewFrame];

  // Null check.
  [viewController.keyboardInsetManager setUpKeyboardSpringAnimationIfNeeded:nil];
  SpringAnimation* keyboardSpringAnimation =
      viewController.keyboardInsetManager.keyboardSpringAnimation;
  XCTAssertTrue(keyboardSpringAnimation == nil);

  // CAAnimation that is not a CASpringAnimation.
  CABasicAnimation* nonSpringAnimation = [CABasicAnimation animation];
  nonSpringAnimation.duration = 1.0;
  nonSpringAnimation.fromValue = [NSNumber numberWithFloat:0.0];
  nonSpringAnimation.toValue = [NSNumber numberWithFloat:1.0];
  nonSpringAnimation.keyPath = @"position";
  [viewController.keyboardInsetManager setUpKeyboardSpringAnimationIfNeeded:nonSpringAnimation];
  keyboardSpringAnimation = viewController.keyboardInsetManager.keyboardSpringAnimation;

  XCTAssertTrue(keyboardSpringAnimation == nil);

  // CASpringAnimation.
  CASpringAnimation* springAnimation = [CASpringAnimation animation];
  springAnimation.mass = 1.0;
  springAnimation.stiffness = 100.0;
  springAnimation.damping = 10.0;
  springAnimation.keyPath = @"position";
  springAnimation.fromValue = [NSValue valueWithCGPoint:CGPointMake(0, 0)];
  springAnimation.toValue = [NSValue valueWithCGPoint:CGPointMake(100, 100)];
  [viewController.keyboardInsetManager setUpKeyboardSpringAnimationIfNeeded:springAnimation];
  keyboardSpringAnimation = viewController.keyboardInsetManager.keyboardSpringAnimation;
  XCTAssertTrue(keyboardSpringAnimation != nil);
}

/**
 * @brief Verifies that simultaneous compounding animation calls are handled correctly.
 *
 * This captures animation calls made while the keyboard animation is currently animating.
 * If the new animation is in the same direction as the current animation, the current
 * animation should continue with an updated targetViewInsetBottom instead of starting a new one.
 */
- (void)testKeyboardAnimationIsShowingAndCompounding {
  UIScreen* screen = [self setUpMockScreen];
  CGFloat screenWidth = screen.bounds.size.width;
  CGFloat screenHeight = screen.bounds.size.height;
  CGRect viewFrame = screen.bounds;

  TestKeyboardInsetDelegate* delegate = [[TestKeyboardInsetDelegate alloc] init];
  delegate.isViewLoaded = YES;
  delegate.mockScreen = screen;
  delegate.mockView = [[UIView alloc] init];
  delegate.mockConvertedViewRect = viewFrame;

  FlutterEnginePartialMock* engine = [[FlutterEnginePartialMock alloc] init];
  delegate.mockEngine = engine;

  // Set the delegate as the engine's current view controller so the notifications are not
  // treated as coming from a different view (i.e. shouldIgnoreKeyboardNotification: returns NO).
  engine.viewController = (FlutterViewController*)delegate;

  FlutterKeyboardInsetManager* manager =
      [[FlutterKeyboardInsetManager alloc] initWithDelegate:delegate
                                         displayLinkManager:FlutterDisplayLinkManager.shared];

  BOOL isLocal = YES;

  // Start show keyboard animation.
  CGRect initialShowKeyboardBeginFrame = CGRectMake(0, screenHeight, screenWidth, 250);
  CGRect initialShowKeyboardEndFrame = CGRectMake(0, screenHeight - 250, screenWidth, 500);
  NSNotification* fakeNotification = [NSNotification
      notificationWithName:UIKeyboardWillChangeFrameNotification
                    object:nil
                  userInfo:@{
                    @"UIKeyboardFrameBeginUserInfoKey" : @(initialShowKeyboardBeginFrame),
                    @"UIKeyboardFrameEndUserInfoKey" : @(initialShowKeyboardEndFrame),
                    @"UIKeyboardAnimationDurationUserInfoKey" : @(0.25),
                    @"UIKeyboardIsLocalUserInfoKey" : @(isLocal)
                  }];
  manager.targetViewInsetBottom = 0;
  [manager handleKeyboardNotification:fakeNotification];
  BOOL isShowingAnimation1 = manager.keyboardAnimationIsShowing;
  XCTAssertTrue(isShowingAnimation1);

  // Start compounding show keyboard animation.
  CGRect compoundingShowKeyboardBeginFrame = CGRectMake(0, screenHeight - 250, screenWidth, 250);
  CGRect compoundingShowKeyboardEndFrame = CGRectMake(0, screenHeight - 500, screenWidth, 500);
  fakeNotification = [NSNotification
      notificationWithName:UIKeyboardWillChangeFrameNotification
                    object:nil
                  userInfo:@{
                    @"UIKeyboardFrameBeginUserInfoKey" : @(compoundingShowKeyboardBeginFrame),
                    @"UIKeyboardFrameEndUserInfoKey" : @(compoundingShowKeyboardEndFrame),
                    @"UIKeyboardAnimationDurationUserInfoKey" : @(0.25),
                    @"UIKeyboardIsLocalUserInfoKey" : @(isLocal)
                  }];

  [manager handleKeyboardNotification:fakeNotification];
  BOOL isShowingAnimation2 = manager.keyboardAnimationIsShowing;
  XCTAssertTrue(isShowingAnimation2);
  XCTAssertTrue(isShowingAnimation1 == isShowingAnimation2);

  // Start hide keyboard animation.
  CGRect initialHideKeyboardBeginFrame = CGRectMake(0, screenHeight - 500, screenWidth, 250);
  CGRect initialHideKeyboardEndFrame = CGRectMake(0, screenHeight - 250, screenWidth, 500);
  fakeNotification = [NSNotification
      notificationWithName:UIKeyboardWillChangeFrameNotification
                    object:nil
                  userInfo:@{
                    @"UIKeyboardFrameBeginUserInfoKey" : @(initialHideKeyboardBeginFrame),
                    @"UIKeyboardFrameEndUserInfoKey" : @(initialHideKeyboardEndFrame),
                    @"UIKeyboardAnimationDurationUserInfoKey" : @(0.25),
                    @"UIKeyboardIsLocalUserInfoKey" : @(isLocal)
                  }];

  [manager handleKeyboardNotification:fakeNotification];
  BOOL isShowingAnimation3 = manager.keyboardAnimationIsShowing;
  XCTAssertFalse(isShowingAnimation3);
  XCTAssertTrue(isShowingAnimation2 != isShowingAnimation3);

  // Start compounding hide keyboard animation.
  CGRect compoundingHideKeyboardBeginFrame = CGRectMake(0, screenHeight - 250, screenWidth, 250);
  CGRect compoundingHideKeyboardEndFrame = CGRectMake(0, screenHeight, screenWidth, 500);
  fakeNotification = [NSNotification
      notificationWithName:UIKeyboardWillChangeFrameNotification
                    object:nil
                  userInfo:@{
                    @"UIKeyboardFrameBeginUserInfoKey" : @(compoundingHideKeyboardBeginFrame),
                    @"UIKeyboardFrameEndUserInfoKey" : @(compoundingHideKeyboardEndFrame),
                    @"UIKeyboardAnimationDurationUserInfoKey" : @(0.25),
                    @"UIKeyboardIsLocalUserInfoKey" : @(isLocal)
                  }];

  [manager handleKeyboardNotification:fakeNotification];
  BOOL isShowingAnimation4 = manager.keyboardAnimationIsShowing;
  XCTAssertFalse(isShowingAnimation4);
  XCTAssertTrue(isShowingAnimation3 == isShowingAnimation4);

  [manager invalidate];
}

- (void)testShouldIgnoreKeyboardNotification {
  FlutterViewController* viewController =
      [[FlutterViewController alloc] initWithEngine:self.mockEngine nibName:nil bundle:nil];
  FlutterViewController* viewControllerMock = OCMPartialMock(viewController);
  // Stub the mock engine to return the mock view controller to pass
  // isKeyboardNotificationForDifferentView
  OCMStub([self.mockEngine viewController]).andReturn(viewControllerMock);

  // Exercise the real shouldIgnoreKeyboardNotification: implementation.
  FlutterKeyboardInsetManager* managerMock = [[FlutterKeyboardInsetManager alloc]
        initWithDelegate:(id<FlutterKeyboardInsetManagerDelegate>)viewControllerMock
      displayLinkManager:FlutterDisplayLinkManager.shared];
  viewController.keyboardInsetManager = managerMock;

  UIScreen* screen = [self setUpMockScreen];
  CGRect viewFrame = screen.bounds;
  [self setUpMockView:viewControllerMock
               screen:screen
            viewFrame:viewFrame
       convertedFrame:viewFrame];

  CGFloat screenWidth = screen.bounds.size.width;
  CGFloat screenHeight = screen.bounds.size.height;
  CGRect emptyKeyboard = CGRectZero;
  CGRect zeroHeightKeyboard = CGRectMake(0, 0, screenWidth, 0);
  CGRect validKeyboardEndFrame = CGRectMake(0, screenHeight - 320, screenWidth, 320);
  BOOL isLocal = NO;

  // Hide notification, valid keyboard
  NSNotification* notification =
      [NSNotification notificationWithName:UIKeyboardWillHideNotification
                                    object:nil
                                  userInfo:@{
                                    @"UIKeyboardFrameEndUserInfoKey" : @(validKeyboardEndFrame),
                                    @"UIKeyboardAnimationDurationUserInfoKey" : @0.25,
                                    @"UIKeyboardIsLocalUserInfoKey" : @(isLocal)
                                  }];

  BOOL shouldIgnore = [managerMock shouldIgnoreKeyboardNotification:notification];
  XCTAssertTrue(shouldIgnore == NO);

  // All zero keyboard
  isLocal = YES;
  notification = [NSNotification notificationWithName:UIKeyboardWillChangeFrameNotification
                                               object:nil
                                             userInfo:@{
                                               @"UIKeyboardFrameEndUserInfoKey" : @(emptyKeyboard),
                                               @"UIKeyboardAnimationDurationUserInfoKey" : @0.25,
                                               @"UIKeyboardIsLocalUserInfoKey" : @(isLocal)
                                             }];
  shouldIgnore = [managerMock shouldIgnoreKeyboardNotification:notification];
  XCTAssertTrue(shouldIgnore == YES);

  // Zero height keyboard
  isLocal = NO;
  notification =
      [NSNotification notificationWithName:UIKeyboardWillChangeFrameNotification
                                    object:nil
                                  userInfo:@{
                                    @"UIKeyboardFrameEndUserInfoKey" : @(zeroHeightKeyboard),
                                    @"UIKeyboardAnimationDurationUserInfoKey" : @0.25,
                                    @"UIKeyboardIsLocalUserInfoKey" : @(isLocal)
                                  }];
  shouldIgnore = [managerMock shouldIgnoreKeyboardNotification:notification];
  XCTAssertTrue(shouldIgnore == NO);

  // Valid keyboard, triggered from another app
  isLocal = NO;
  notification =
      [NSNotification notificationWithName:UIKeyboardWillChangeFrameNotification
                                    object:nil
                                  userInfo:@{
                                    @"UIKeyboardFrameEndUserInfoKey" : @(validKeyboardEndFrame),
                                    @"UIKeyboardAnimationDurationUserInfoKey" : @0.25,
                                    @"UIKeyboardIsLocalUserInfoKey" : @(isLocal)
                                  }];
  shouldIgnore = [managerMock shouldIgnoreKeyboardNotification:notification];
  XCTAssertTrue(shouldIgnore == YES);

  // Valid keyboard
  isLocal = YES;
  notification =
      [NSNotification notificationWithName:UIKeyboardWillChangeFrameNotification
                                    object:nil
                                  userInfo:@{
                                    @"UIKeyboardFrameEndUserInfoKey" : @(validKeyboardEndFrame),
                                    @"UIKeyboardAnimationDurationUserInfoKey" : @0.25,
                                    @"UIKeyboardIsLocalUserInfoKey" : @(isLocal)
                                  }];
  shouldIgnore = [managerMock shouldIgnoreKeyboardNotification:notification];
  XCTAssertTrue(shouldIgnore == NO);

  [(id)viewControllerMock stopMocking];
}

- (void)testKeyboardAnimationWillNotCrashWhenEngineDestroyed {
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  [engine runWithEntrypoint:nil];
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:engine
                                                                                nibName:nil
                                                                                 bundle:nil];
  [viewController.keyboardInsetManager
      setUpKeyboardAnimationVsyncClient:^(NSTimeInterval targetTime){
      }];
  [engine destroyContext];
}

- (void)testKeyboardAnimationFirstVsyncCallbackCalculatesSafeInset {
  FlutterEnginePartialMock* engine = [[FlutterEnginePartialMock alloc] init];
  [engine runWithEntrypoint:nil];
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:engine
                                                                                nibName:nil
                                                                                 bundle:nil];
  FlutterViewController* viewControllerMock = OCMPartialMock(viewController);
  OCMStub([viewControllerMock isViewLoaded]).andReturn(YES);
  __unused UIView* dummyView = [viewControllerMock view];
  viewController.keyboardInsetManager.delegate =
      (id<FlutterKeyboardInsetManagerDelegate>)viewControllerMock;

  engine.viewController = viewControllerMock;

  XCTestExpectation* expectation = [self expectationWithDescription:@"metrics updated"];
  // Stub updateViewportMetricsWithInset: to capture the inset value passed.
  __block CGFloat capturedInset = -1.0;
  __block BOOL fulfilled = NO;
  OCMStub([viewControllerMock updateViewportMetricsWithInset:0])
      .ignoringNonObjectArgs()
      .andDo(^(NSInvocation* invocation) {
        [invocation getArgument:&capturedInset atIndex:2];
        if (!fulfilled) {
          fulfilled = YES;
          // Prevent the instant UIView animation completion block from overriding the captured
          // vsync inset.
          [viewController.keyboardInsetManager invalidateKeyboardAnimationVSyncClient];
          [expectation fulfill];
        }
      });

  // Configure keyboard spring animation.
  CASpringAnimation* springAnimation = [CASpringAnimation animation];
  springAnimation.mass = 1.0;
  springAnimation.stiffness = 100.0;
  springAnimation.damping = 10.0;
  springAnimation.keyPath = @"position";

  viewController.keyboardInsetManager.targetViewInsetBottom = 300.0;

  // Start the keyboard animation.
  [viewController.keyboardInsetManager startKeyBoardAnimation:0.25];
  [viewController.keyboardInsetManager setUpKeyboardSpringAnimationIfNeeded:springAnimation];

  // Simulate the first vsync callback passing the initial CADisplayLink directly.
  FlutterVSyncClient* client = viewController.keyboardInsetManager.keyboardAnimationVSyncClient;
  [client onDisplayLink:client.displayLink];

  // Wait for task runner to execute callback on main queue.
  [self waitForExpectationsWithTimeout:5.0 handler:nil];

  // The captured inset must be a finite, non-NaN, non-negative value (close to start of animation).
  XCTAssertFalse(isnan(capturedInset));
  XCTAssertFalse(isinf(capturedInset));
  XCTAssertGreaterThanOrEqual(capturedInset, 0.0);
  XCTAssertLessThan(capturedInset, 300.0);
}

- (void)testKeyboardAnimationCallbackIsDeliveredAsynchronously {
  // FlutterEnginePartialMock.uiTaskRunner runs on the current (test) message loop, so the vsync
  // client's display-link registration and invalidation happen deterministically on this thread.
  FlutterEnginePartialMock* engine = [[FlutterEnginePartialMock alloc] init];
  [engine runWithEntrypoint:nil];
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:engine
                                                                                nibName:nil
                                                                                 bundle:nil];

  id mockCADisplayLink = OCMClassMock([CADisplayLink class]);
  OCMStub(
      ClassMethod([mockCADisplayLink displayLinkWithTarget:[OCMArg any]
                                                  selector:sel_registerName("onDisplayLink:")]));

  XCTestExpectation* expectation = [self expectationWithDescription:@"keyboard animation callback"];
  __block BOOL callbackExecuted = NO;
  [viewController.keyboardInsetManager
      setUpKeyboardAnimationVsyncClient:^(NSTimeInterval targetTime) {
        callbackExecuted = YES;
        [expectation fulfill];
      }];

  FlutterVSyncClient* client = viewController.keyboardInsetManager.keyboardAnimationVSyncClient;
  [client onDisplayLink:client.displayLink];

  // The callback is dispatched to the main queue, so it must not have run synchronously within
  // -onDisplayLink:.
  XCTAssertFalse(callbackExecuted);

  // Spinning the run loop drains the main queue, at which point the callback runs.
  [self waitForExpectationsWithTimeout:5.0 handler:nil];
  XCTAssertTrue(callbackExecuted);
  [mockCADisplayLink stopMocking];
}

- (void)testCalculateKeyboardAttachMode {
  FlutterViewController* viewController =
      [[FlutterViewController alloc] initWithEngine:self.mockEngine nibName:nil bundle:nil];

  FlutterViewController* viewControllerMock = OCMPartialMock(viewController);
  viewController.keyboardInsetManager.delegate =
      (id<FlutterKeyboardInsetManagerDelegate>)viewControllerMock;
  UIScreen* screen = [self setUpMockScreen];
  CGRect viewFrame = screen.bounds;
  [self setUpMockView:viewControllerMock
               screen:screen
            viewFrame:viewFrame
       convertedFrame:viewFrame];

  CGFloat screenWidth = screen.bounds.size.width;
  CGFloat screenHeight = screen.bounds.size.height;

  // hide notification
  CGRect keyboardFrame = CGRectZero;
  NSNotification* notification =
      [NSNotification notificationWithName:UIKeyboardWillHideNotification
                                    object:nil
                                  userInfo:@{
                                    @"UIKeyboardFrameEndUserInfoKey" : @(keyboardFrame),
                                    @"UIKeyboardAnimationDurationUserInfoKey" : @0.25,
                                    @"UIKeyboardIsLocalUserInfoKey" : @(YES)
                                  }];
  FlutterKeyboardMode keyboardMode =
      [viewController.keyboardInsetManager calculateKeyboardAttachMode:notification];
  XCTAssertTrue(keyboardMode == FlutterKeyboardModeHidden);

  // all zeros
  keyboardFrame = CGRectZero;
  notification = [NSNotification notificationWithName:UIKeyboardWillChangeFrameNotification
                                               object:nil
                                             userInfo:@{
                                               @"UIKeyboardFrameEndUserInfoKey" : @(keyboardFrame),
                                               @"UIKeyboardAnimationDurationUserInfoKey" : @0.25,
                                               @"UIKeyboardIsLocalUserInfoKey" : @(YES)
                                             }];
  keyboardMode = [viewController.keyboardInsetManager calculateKeyboardAttachMode:notification];
  XCTAssertTrue(keyboardMode == FlutterKeyboardModeFloating);

  // 0 height
  keyboardFrame = CGRectMake(0, 0, screenWidth, 0);
  notification = [NSNotification notificationWithName:UIKeyboardWillChangeFrameNotification
                                               object:nil
                                             userInfo:@{
                                               @"UIKeyboardFrameEndUserInfoKey" : @(keyboardFrame),
                                               @"UIKeyboardAnimationDurationUserInfoKey" : @0.25,
                                               @"UIKeyboardIsLocalUserInfoKey" : @(YES)
                                             }];
  keyboardMode = [viewController.keyboardInsetManager calculateKeyboardAttachMode:notification];
  XCTAssertTrue(keyboardMode == FlutterKeyboardModeHidden);

  // floating
  keyboardFrame = CGRectMake(0, 0, 320, 320);
  notification = [NSNotification notificationWithName:UIKeyboardWillChangeFrameNotification
                                               object:nil
                                             userInfo:@{
                                               @"UIKeyboardFrameEndUserInfoKey" : @(keyboardFrame),
                                               @"UIKeyboardAnimationDurationUserInfoKey" : @0.25,
                                               @"UIKeyboardIsLocalUserInfoKey" : @(YES)
                                             }];
  keyboardMode = [viewController.keyboardInsetManager calculateKeyboardAttachMode:notification];
  XCTAssertTrue(keyboardMode == FlutterKeyboardModeFloating);

  // undocked
  keyboardFrame = CGRectMake(0, 0, screenWidth, 320);
  notification = [NSNotification notificationWithName:UIKeyboardWillChangeFrameNotification
                                               object:nil
                                             userInfo:@{
                                               @"UIKeyboardFrameEndUserInfoKey" : @(keyboardFrame),
                                               @"UIKeyboardAnimationDurationUserInfoKey" : @0.25,
                                               @"UIKeyboardIsLocalUserInfoKey" : @(YES)
                                             }];
  keyboardMode = [viewController.keyboardInsetManager calculateKeyboardAttachMode:notification];
  XCTAssertTrue(keyboardMode == FlutterKeyboardModeFloating);

  // docked
  keyboardFrame = CGRectMake(0, screenHeight - 320, screenWidth, 320);
  notification = [NSNotification notificationWithName:UIKeyboardWillChangeFrameNotification
                                               object:nil
                                             userInfo:@{
                                               @"UIKeyboardFrameEndUserInfoKey" : @(keyboardFrame),
                                               @"UIKeyboardAnimationDurationUserInfoKey" : @0.25,
                                               @"UIKeyboardIsLocalUserInfoKey" : @(YES)
                                             }];
  keyboardMode = [viewController.keyboardInsetManager calculateKeyboardAttachMode:notification];
  XCTAssertTrue(keyboardMode == FlutterKeyboardModeDocked);

  // docked - rounded values
  CGFloat longDecimalHeight = 320.666666666666666;
  keyboardFrame = CGRectMake(0, screenHeight - longDecimalHeight, screenWidth, longDecimalHeight);
  notification = [NSNotification notificationWithName:UIKeyboardWillChangeFrameNotification
                                               object:nil
                                             userInfo:@{
                                               @"UIKeyboardFrameEndUserInfoKey" : @(keyboardFrame),
                                               @"UIKeyboardAnimationDurationUserInfoKey" : @0.25,
                                               @"UIKeyboardIsLocalUserInfoKey" : @(YES)
                                             }];
  keyboardMode = [viewController.keyboardInsetManager calculateKeyboardAttachMode:notification];
  XCTAssertTrue(keyboardMode == FlutterKeyboardModeDocked);

  // hidden - rounded values
  keyboardFrame = CGRectMake(0, screenHeight - .0000001, screenWidth, longDecimalHeight);
  notification = [NSNotification notificationWithName:UIKeyboardWillChangeFrameNotification
                                               object:nil
                                             userInfo:@{
                                               @"UIKeyboardFrameEndUserInfoKey" : @(keyboardFrame),
                                               @"UIKeyboardAnimationDurationUserInfoKey" : @0.25,
                                               @"UIKeyboardIsLocalUserInfoKey" : @(YES)
                                             }];
  keyboardMode = [viewController.keyboardInsetManager calculateKeyboardAttachMode:notification];
  XCTAssertTrue(keyboardMode == FlutterKeyboardModeHidden);

  // hidden
  keyboardFrame = CGRectMake(0, screenHeight, screenWidth, 320);
  notification = [NSNotification notificationWithName:UIKeyboardWillChangeFrameNotification
                                               object:nil
                                             userInfo:@{
                                               @"UIKeyboardFrameEndUserInfoKey" : @(keyboardFrame),
                                               @"UIKeyboardAnimationDurationUserInfoKey" : @0.25,
                                               @"UIKeyboardIsLocalUserInfoKey" : @(YES)
                                             }];
  keyboardMode = [viewController.keyboardInsetManager calculateKeyboardAttachMode:notification];
  XCTAssertTrue(keyboardMode == FlutterKeyboardModeHidden);
}

- (void)testCalculateMultitaskingAdjustment {
  UIScreen* screen = [UIScreen mainScreen];
  CGFloat screenWidth = screen.bounds.size.width;
  CGFloat screenHeight = screen.bounds.size.height;
  CGRect screenRect = screen.bounds;
  CGRect convertedViewFrame = CGRectMake(0, 0, 320, screenHeight - 20);
  CGRect keyboardFrame = CGRectMake(20, screenHeight - 320, screenWidth, 300);

  TestKeyboardInsetDelegate* delegate = [[TestKeyboardInsetDelegate alloc] init];
  delegate.mockScreen = screen;
  delegate.isViewLoaded = YES;

  delegate.mockIsPadInSlideOverOrStageManagerMode = YES;
  delegate.mockConvertedViewRect = convertedViewFrame;

  FlutterKeyboardInsetManager* manager =
      [[FlutterKeyboardInsetManager alloc] initWithDelegate:delegate
                                         displayLinkManager:FlutterDisplayLinkManager.shared];

  CGFloat adjustment = [manager calculateMultitaskingAdjustment:screenRect
                                                  keyboardFrame:keyboardFrame];
  XCTAssertTrue(adjustment == 20);
}

- (void)testCalculateKeyboardInset {
  UIScreen* screen = [UIScreen mainScreen];
  CGFloat screenWidth = screen.bounds.size.width;
  CGFloat screenHeight = screen.bounds.size.height;
  CGRect convertedViewFrame = CGRectMake(0, 0, 320, screenHeight - 20);
  CGRect keyboardFrame = CGRectMake(20, screenHeight - 320, screenWidth, 300);

  TestKeyboardInsetDelegate* delegate = [[TestKeyboardInsetDelegate alloc] init];
  delegate.isViewLoaded = YES;
  delegate.mockScreen = screen;

  delegate.mockConvertedViewRect = convertedViewFrame;

  FlutterKeyboardInsetManager* manager =
      [[FlutterKeyboardInsetManager alloc] initWithDelegate:delegate
                                         displayLinkManager:FlutterDisplayLinkManager.shared];

  CGFloat inset = [manager calculateKeyboardInset:keyboardFrame
                                     keyboardMode:FlutterKeyboardModeDocked];
  XCTAssertTrue(inset == 300 * screen.scale);
}

- (void)testHandleKeyboardNotification {
  UIScreen* screen = [self setUpMockScreen];
  CGFloat screenWidth = screen.bounds.size.width;
  CGFloat screenHeight = screen.bounds.size.height;
  CGRect keyboardFrame = CGRectMake(0, screenHeight - 320, screenWidth, 320);
  CGRect viewFrame = screen.bounds;
  BOOL isLocal = YES;
  NSNotification* notification = [NSNotification
      notificationWithName:UIKeyboardWillShowNotification
                    object:nil
                  userInfo:@{
                    @"UIKeyboardFrameEndUserInfoKey" : [NSValue valueWithCGRect:keyboardFrame],
                    @"UIKeyboardAnimationDurationUserInfoKey" : @0.25,
                    @"UIKeyboardIsLocalUserInfoKey" : @(isLocal)
                  }];

  TestKeyboardInsetDelegate* delegate = [[TestKeyboardInsetDelegate alloc] init];
  delegate.isViewLoaded = YES;
  delegate.mockScreen = screen;

  // view() is non-optional in the delegate protocol; provide a real view so the real
  // startKeyBoardAnimation: can add its animation view to the hierarchy.
  delegate.mockView = [[UIView alloc] init];
  delegate.mockConvertedViewRect = viewFrame;

  FlutterEnginePartialMock* engine = [[FlutterEnginePartialMock alloc] init];
  delegate.mockEngine = engine;
  engine.viewController = (FlutterViewController*)delegate;

  FlutterKeyboardInsetManager* manager =
      [[FlutterKeyboardInsetManager alloc] initWithDelegate:delegate
                                         displayLinkManager:FlutterDisplayLinkManager.shared];
  manager.targetViewInsetBottom = 0;

  [manager handleKeyboardNotification:notification];

  // Verify the docked keyboard produces an inset.
  XCTAssertTrue(manager.targetViewInsetBottom == 320 * screen.scale);

  // Verify handleKeyboardNotification: kicks off the animation, which sets up the vsync client.
  XCTAssertNotNil(manager.keyboardAnimationVSyncClient);

  [manager invalidate];
}

- (void)testEnsureBottomInsetIsZeroWhenKeyboardDismissed {
  FlutterEnginePartialMock* engine = [[FlutterEnginePartialMock alloc] init];
  [engine runWithEntrypoint:nil];
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:engine
                                                                                nibName:nil
                                                                                 bundle:nil];

  FlutterViewController* viewControllerMock = OCMPartialMock(viewController);
  viewController.keyboardInsetManager.delegate =
      (id<FlutterKeyboardInsetManagerDelegate>)viewControllerMock;

  engine.viewController = viewControllerMock;

  CGRect keyboardFrame = CGRectZero;
  BOOL isLocal = YES;
  NSNotification* fakeNotification =
      [NSNotification notificationWithName:UIKeyboardWillHideNotification
                                    object:nil
                                  userInfo:@{
                                    @"UIKeyboardFrameEndUserInfoKey" : @(keyboardFrame),
                                    @"UIKeyboardAnimationDurationUserInfoKey" : @(0.25),
                                    @"UIKeyboardIsLocalUserInfoKey" : @(isLocal)
                                  }];

  viewController.keyboardInsetManager.targetViewInsetBottom = 10;
  [viewController.keyboardInsetManager handleKeyboardNotification:fakeNotification];
  XCTAssertTrue(viewController.keyboardInsetManager.targetViewInsetBottom == 0);
}

- (void)testStopKeyBoardAnimationWhenReceivedWillHideNotificationAfterWillShowNotification {
  // see: https://github.com/flutter/flutter/issues/112281

  FlutterEnginePartialMock* engine = [[FlutterEnginePartialMock alloc] init];
  [engine runWithEntrypoint:nil];
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:engine
                                                                                nibName:nil
                                                                                 bundle:nil];
  FlutterViewController* viewControllerMock = OCMPartialMock(viewController);
  viewController.keyboardInsetManager.delegate =
      (id<FlutterKeyboardInsetManagerDelegate>)viewControllerMock;

  engine.viewController = viewControllerMock;
  OCMStub([viewControllerMock isViewLoaded]).andReturn(YES);
  __unused UIView* dummyView2 = [viewControllerMock view];

  UIScreen* screen = [self setUpMockScreen];
  OCMStub([screen scale]).andReturn(1.0);
  OCMStub([viewControllerMock flutterScreenIfViewLoaded]).andReturn(screen);
  CGRect viewFrame = screen.bounds;
  [self setUpMockView:viewControllerMock
               screen:screen
            viewFrame:viewFrame
       convertedFrame:viewFrame];
  viewController.keyboardInsetManager.targetViewInsetBottom = 0;

  CGFloat screenWidth = screen.bounds.size.width;
  CGFloat screenHeight = screen.bounds.size.height;
  CGRect keyboardFrame = CGRectMake(0, screenHeight - 320, screenWidth, 320);
  BOOL isLocal = YES;

  // Receive will show notification
  NSNotification* fakeShowNotification =
      [NSNotification notificationWithName:UIKeyboardWillShowNotification
                                    object:nil
                                  userInfo:@{
                                    UIKeyboardFrameEndUserInfoKey : @(keyboardFrame),
                                    UIKeyboardAnimationDurationUserInfoKey : @0.25,
                                    UIKeyboardIsLocalUserInfoKey : @(isLocal)
                                  }];
  [viewController.keyboardInsetManager handleKeyboardNotification:fakeShowNotification];
  XCTAssertEqual(viewController.keyboardInsetManager.targetViewInsetBottom, 320 * screen.scale);

  // Receive will hide notification
  NSNotification* fakeHideNotification =
      [NSNotification notificationWithName:UIKeyboardWillHideNotification
                                    object:nil
                                  userInfo:@{
                                    @"UIKeyboardFrameEndUserInfoKey" : @(keyboardFrame),
                                    @"UIKeyboardAnimationDurationUserInfoKey" : @(0.0),
                                    @"UIKeyboardIsLocalUserInfoKey" : @(isLocal)
                                  }];
  [viewController.keyboardInsetManager handleKeyboardNotification:fakeHideNotification];
  XCTAssertEqual(viewController.keyboardInsetManager.targetViewInsetBottom, 0);

  // Check if the keyboard animation is stopped.
  XCTAssertNil([viewController.keyboardInsetManager keyboardAnimationView]);
  XCTAssertNil([viewController.keyboardInsetManager keyboardSpringAnimation]);
}

- (void)testEnsureViewportMetricsWillInvokeAndDisplayLinkWillInvalidateInViewDidDisappear {
  FlutterEnginePartialMock* engine = [[FlutterEnginePartialMock alloc] init];
  [engine runWithEntrypoint:nil];
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:engine
                                                                                nibName:nil
                                                                                 bundle:nil];
  id viewControllerMock = OCMPartialMock(viewController);
  viewController.keyboardInsetManager.delegate =
      (id<FlutterKeyboardInsetManagerDelegate>)viewControllerMock;

  FakeFlutterKeyboardInsetManager* managerMock = [[FakeFlutterKeyboardInsetManager alloc]
      initWithDelegate:(id<FlutterKeyboardInsetManagerDelegate>)viewControllerMock];
  viewController.keyboardInsetManager = managerMock;

  [viewControllerMock viewDidDisappear:YES];

  XCTAssertTrue(managerMock.didCallEnsureViewportMetricsIsCorrect);
  XCTAssertTrue(managerMock.didCallInvalidateKeyboardAnimationVSyncClient);
}

- (void)testViewDidDisappearDoesntPauseEngineWhenNotTheViewController {
  id lifecycleChannel = OCMClassMock([FlutterBasicMessageChannel class]);
  FlutterEnginePartialMock* mockEngine = [[FlutterEnginePartialMock alloc] init];
  mockEngine.lifecycleChannel = lifecycleChannel;
  FlutterViewController* viewControllerA =
      [[FlutterViewController alloc] initWithEngine:self.mockEngine nibName:nil bundle:nil];
  FlutterViewController* viewControllerB =
      [[FlutterViewController alloc] initWithEngine:self.mockEngine nibName:nil bundle:nil];
  id viewControllerMock = OCMPartialMock(viewControllerA);
  OCMStub([viewControllerMock surfaceUpdated:NO]);
  mockEngine.viewController = viewControllerB;
  [viewControllerA viewDidDisappear:NO];
  OCMReject([lifecycleChannel sendMessage:@"AppLifecycleState.paused"]);
  OCMReject([viewControllerMock surfaceUpdated:[OCMArg any]]);
}

- (void)testAppWillTerminateViewDidDestroyTheEngine {
  FlutterEngine* mockEngine = OCMPartialMock([[FlutterEngine alloc] init]);
  [mockEngine createShell:@"" libraryURI:@"" initialRoute:nil];
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                                nibName:nil
                                                                                 bundle:nil];
  id viewControllerMock = OCMPartialMock(viewController);
  OCMStub([viewControllerMock goToApplicationLifecycle:@"AppLifecycleState.detached"]);
  OCMStub([mockEngine destroyContext]);
  [viewController applicationWillTerminate:nil];
  OCMVerify([viewControllerMock goToApplicationLifecycle:@"AppLifecycleState.detached"]);
  OCMVerify([mockEngine destroyContext]);
}

- (void)testViewDidDisappearDoesPauseEngineWhenIsTheViewController {
  id lifecycleChannel = OCMClassMock([FlutterBasicMessageChannel class]);
  FlutterEnginePartialMock* mockEngine = [[FlutterEnginePartialMock alloc] init];
  mockEngine.lifecycleChannel = lifecycleChannel;
  __weak FlutterViewController* weakViewController;
  @autoreleasepool {
    FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                                  nibName:nil
                                                                                   bundle:nil];
    weakViewController = viewController;
    id viewControllerMock = OCMPartialMock(viewController);
    OCMStub([viewControllerMock surfaceUpdated:NO]);
    [viewController viewDidDisappear:NO];
    OCMVerify([lifecycleChannel sendMessage:@"AppLifecycleState.paused"]);
    OCMVerify([viewControllerMock surfaceUpdated:NO]);
  }
  XCTAssertNil(weakViewController);
}

- (void)
    testEngineConfigSyncMethodWillExecuteWhenViewControllerInEngineIsCurrentViewControllerInViewWillAppear {
  FlutterEngine* mockEngine = OCMPartialMock([[FlutterEngine alloc] init]);
  [mockEngine createShell:@"" libraryURI:@"" initialRoute:nil];
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                                nibName:nil
                                                                                 bundle:nil];
  [viewController viewWillAppear:YES];
  OCMVerify([viewController onUserSettingsChanged:nil]);
}

- (void)
    testEngineConfigSyncMethodWillNotExecuteWhenViewControllerInEngineIsNotCurrentViewControllerInViewWillAppear {
  FlutterEngine* mockEngine = OCMPartialMock([[FlutterEngine alloc] init]);
  [mockEngine createShell:@"" libraryURI:@"" initialRoute:nil];
  FlutterViewController* viewControllerA = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                                 nibName:nil
                                                                                  bundle:nil];
  mockEngine.viewController = nil;
  FlutterViewController* viewControllerB = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                                 nibName:nil
                                                                                  bundle:nil];
  mockEngine.viewController = nil;
  mockEngine.viewController = viewControllerB;
  [viewControllerA viewWillAppear:YES];
  OCMVerify(never(), [viewControllerA onUserSettingsChanged:nil]);
}

- (void)
    testEngineConfigSyncMethodWillExecuteWhenViewControllerInEngineIsCurrentViewControllerInViewDidAppear {
  FlutterEngine* mockEngine = OCMPartialMock([[FlutterEngine alloc] init]);
  [mockEngine createShell:@"" libraryURI:@"" initialRoute:nil];
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                                nibName:nil
                                                                                 bundle:nil];
  [viewController viewDidAppear:YES];
  OCMVerify([viewController onUserSettingsChanged:nil]);
}

- (void)
    testEngineConfigSyncMethodWillNotExecuteWhenViewControllerInEngineIsNotCurrentViewControllerInViewDidAppear {
  FlutterEngine* mockEngine = OCMPartialMock([[FlutterEngine alloc] init]);
  [mockEngine createShell:@"" libraryURI:@"" initialRoute:nil];
  FlutterViewController* viewControllerA = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                                 nibName:nil
                                                                                  bundle:nil];
  mockEngine.viewController = nil;
  FlutterViewController* viewControllerB = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                                 nibName:nil
                                                                                  bundle:nil];
  mockEngine.viewController = nil;
  mockEngine.viewController = viewControllerB;
  [viewControllerA viewDidAppear:YES];
  OCMVerify(never(), [viewControllerA onUserSettingsChanged:nil]);
}

- (void)
    testEngineConfigSyncMethodWillExecuteWhenViewControllerInEngineIsCurrentViewControllerInViewWillDisappear {
  id lifecycleChannel = OCMClassMock([FlutterBasicMessageChannel class]);
  FlutterEnginePartialMock* mockEngine = [[FlutterEnginePartialMock alloc] init];
  mockEngine.lifecycleChannel = lifecycleChannel;
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                                nibName:nil
                                                                                 bundle:nil];
  mockEngine.viewController = viewController;
  [viewController viewWillDisappear:NO];
  OCMVerify([lifecycleChannel sendMessage:@"AppLifecycleState.inactive"]);
}

- (void)
    testEngineConfigSyncMethodWillNotExecuteWhenViewControllerInEngineIsNotCurrentViewControllerInViewWillDisappear {
  id lifecycleChannel = OCMClassMock([FlutterBasicMessageChannel class]);
  FlutterEnginePartialMock* mockEngine = [[FlutterEnginePartialMock alloc] init];
  mockEngine.lifecycleChannel = lifecycleChannel;
  FlutterViewController* viewControllerA = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                                 nibName:nil
                                                                                  bundle:nil];
  FlutterViewController* viewControllerB = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                                 nibName:nil
                                                                                  bundle:nil];
  mockEngine.viewController = viewControllerB;
  [viewControllerA viewDidDisappear:NO];
  OCMReject([lifecycleChannel sendMessage:@"AppLifecycleState.inactive"]);
}

- (void)testUpdateViewportMetricsIfNeeded_DoesntInvokeEngineWhenNotTheViewController {
  FlutterEngine* mockEngine = OCMPartialMock([[FlutterEngine alloc] init]);
  [mockEngine createShell:@"" libraryURI:@"" initialRoute:nil];
  FlutterViewController* viewControllerA = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                                 nibName:nil
                                                                                  bundle:nil];
  mockEngine.viewController = nil;
  FlutterViewController* viewControllerB = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                                 nibName:nil
                                                                                  bundle:nil];
  mockEngine.viewController = viewControllerB;
  [viewControllerA updateViewportMetricsIfNeeded];
  flutter::ViewportMetrics viewportMetrics;
  OCMVerify(never(), [mockEngine updateViewportMetrics:viewportMetrics]);
}

- (void)testUpdateViewportMetricsIfNeeded_DoesInvokeEngineWhenIsTheViewController {
  FlutterEngine* mockEngine = OCMPartialMock([[FlutterEngine alloc] init]);
  [mockEngine createShell:@"" libraryURI:@"" initialRoute:nil];
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                                nibName:nil
                                                                                 bundle:nil];
  mockEngine.viewController = viewController;
  flutter::ViewportMetrics viewportMetrics;
  OCMExpect([mockEngine updateViewportMetrics:viewportMetrics]).ignoringNonObjectArgs();
  [viewController updateViewportMetricsIfNeeded];
  OCMVerifyAll(mockEngine);
}

#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 270100
// Returns the vertical bar edge that the view controller sends to the engine when its view
// reports `edge` and `viewLayoutDirection` in an app whose layout direction is
// `appLayoutDirection`.
- (int)verticalBarEdgeSentForEdge:(UIVerticalBarEdge)edge
               appLayoutDirection:(UIUserInterfaceLayoutDirection)appLayoutDirection
              viewLayoutDirection:(UITraitEnvironmentLayoutDirection)viewLayoutDirection
    API_AVAILABLE(ios(27.1)) {
  // A fresh engine mock per call, so stubs from earlier calls can't capture the metrics.
  id engineMock = OCMClassMock([FlutterEngine class]);
  OCMStub([engineMock textInputPlugin]).andReturn(self.mockTextInputPlugin);
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:engineMock
                                                                                nibName:nil
                                                                                 bundle:nil];
  FlutterViewController* viewControllerMock = OCMPartialMock(viewController);
  UIView* view = [self setUpMockView:viewControllerMock
                              screen:[self setUpMockScreen]
                           viewFrame:CGRectMake(0, 0, 400, 800)
                      convertedFrame:CGRectZero];
  id traitCollectionMock = OCMClassMock([UITraitCollection class]);
  OCMStub([traitCollectionMock verticalBarEdge]).andReturn(edge);
  OCMStub([traitCollectionMock layoutDirection]).andReturn(viewLayoutDirection);
  id viewMock = OCMPartialMock(view);
  OCMStub([viewMock traitCollection]).andReturn(traitCollectionMock);
  OCMStub([engineMock viewController]).andReturn(viewController);

  id viewClassMock = OCMClassMock([UIView class]);
  OCMStub(ClassMethod([viewClassMock userInterfaceLayoutDirectionForSemanticContentAttribute:
                                         UISemanticContentAttributeUnspecified]))
      .andReturn(appLayoutDirection);

  __block int sentEdge = -2;
  flutter::ViewportMetrics viewportMetrics;
  OCMStub([engineMock updateViewportMetrics:viewportMetrics])
      .ignoringNonObjectArgs()
      .andDo(^(NSInvocation* invocation) {
        flutter::ViewportMetrics sentMetrics;
        [invocation getArgument:&sentMetrics atIndex:2];
        sentEdge = sentMetrics.vertical_bar_edge;
      });

  [viewControllerMock viewSafeAreaInsetsDidChange];

  [viewClassMock stopMocking];
  [viewMock stopMocking];
  [(id)viewControllerMock stopMocking];
  [engineMock stopMocking];
  return sentEdge;
}
#endif  // __IPHONE_OS_VERSION_MAX_ALLOWED >= 270100

- (void)testViewportMetricsReportVerticalBarEdgeAsPhysicalSide {
#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 270100
  if (@available(iOS 27.1, *)) {
    // The logical edge follows the layout direction of the app, so the result must be the same for
    // every layout direction of the view, including an unspecified one.
    for (NSNumber* viewLayoutDirection in @[
           @(UITraitEnvironmentLayoutDirectionUnspecified),
           @(UITraitEnvironmentLayoutDirectionLeftToRight),
           @(UITraitEnvironmentLayoutDirectionRightToLeft)
         ]) {
      UITraitEnvironmentLayoutDirection direction =
          static_cast<UITraitEnvironmentLayoutDirection>(viewLayoutDirection.integerValue);
      XCTAssertEqual([self verticalBarEdgeSentForEdge:UIVerticalBarEdgeLeading
                                   appLayoutDirection:UIUserInterfaceLayoutDirectionLeftToRight
                                  viewLayoutDirection:direction],
                     1,  // VerticalBarEdge.left
                     @"view layout direction: %@", viewLayoutDirection);
      XCTAssertEqual([self verticalBarEdgeSentForEdge:UIVerticalBarEdgeTrailing
                                   appLayoutDirection:UIUserInterfaceLayoutDirectionLeftToRight
                                  viewLayoutDirection:direction],
                     2,  // VerticalBarEdge.right
                     @"view layout direction: %@", viewLayoutDirection);
      XCTAssertEqual([self verticalBarEdgeSentForEdge:UIVerticalBarEdgeLeading
                                   appLayoutDirection:UIUserInterfaceLayoutDirectionRightToLeft
                                  viewLayoutDirection:direction],
                     2,  // VerticalBarEdge.right
                     @"view layout direction: %@", viewLayoutDirection);
      XCTAssertEqual([self verticalBarEdgeSentForEdge:UIVerticalBarEdgeTrailing
                                   appLayoutDirection:UIUserInterfaceLayoutDirectionRightToLeft
                                  viewLayoutDirection:direction],
                     1,  // VerticalBarEdge.left
                     @"view layout direction: %@", viewLayoutDirection);
    }
    return;
  }
#endif
  XCTSkip(@"UITraitCollection.verticalBarEdge requires iOS 27.1.");
}

- (void)testViewportMetricsReportUnspecifiedVerticalBarEdgeAsNone {
#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 270100
  if (@available(iOS 27.1, *)) {
    XCTAssertEqual([self verticalBarEdgeSentForEdge:UIVerticalBarEdgeUnspecified
                                 appLayoutDirection:UIUserInterfaceLayoutDirectionLeftToRight
                                viewLayoutDirection:UITraitEnvironmentLayoutDirectionLeftToRight],
                   0);  // VerticalBarEdge.none
    return;
  }
#endif
  XCTSkip(@"UITraitCollection.verticalBarEdge requires iOS 27.1.");
}

- (void)testUpdatedViewportMetricsDoesResizeFlutterViewWhenAutoResizable {
  FlutterEngine* mockEngine = OCMPartialMock([[FlutterEngine alloc] init]);
  [mockEngine createShell:@"" libraryURI:@"" initialRoute:nil];

  FlutterViewController* realVC = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                        nibName:nil
                                                                         bundle:nil];
  id mockVC = OCMPartialMock(realVC);
  mockEngine.viewController = mockVC;

  OCMExpect([mockVC updateAutoResizeConstraints]);

  [mockVC setAutoResizable:YES];

  [mockVC viewDidLayoutSubviews];

  OCMVerifyAll(mockVC);
}

- (void)testUpdatedViewportMetricsDoesNotResizeFlutterViewWhenNotAutoResizable {
  FlutterEngine* mockEngine = OCMPartialMock([[FlutterEngine alloc] init]);
  [mockEngine createShell:@"" libraryURI:@"" initialRoute:nil];

  FlutterViewController* realVC = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                        nibName:nil
                                                                         bundle:nil];
  id mockVC = OCMPartialMock(realVC);
  mockEngine.viewController = mockVC;

  OCMReject([mockVC updateAutoResizeConstraints]);

  [mockVC setAutoResizable:NO];

  [mockVC viewDidLayoutSubviews];

  OCMVerifyAll(mockVC);
}

- (void)testViewDidLayoutSubviewsUpdatesEngineDisplays {
  FlutterEngine* mockEngine = OCMPartialMock([[FlutterEngine alloc] init]);
  [mockEngine createShell:@"" libraryURI:@"" initialRoute:nil];
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                                nibName:nil
                                                                                 bundle:nil];

  // Layout is when the view may have moved to a different screen (e.g. between the inner and outer
  // displays of a device with multiple built-in displays).
  OCMExpect([mockEngine updateDisplays]);
  [viewController viewDidLayoutSubviews];
  OCMVerifyAll((id)mockEngine);
}

- (void)testViewDidLayoutSubviewsDoesNotUpdateEngineDisplaysWhenNotEngineViewController {
  FlutterEngine* mockEngine = OCMPartialMock([[FlutterEngine alloc] init]);
  [mockEngine createShell:@"" libraryURI:@"" initialRoute:nil];
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                                nibName:nil
                                                                                 bundle:nil];
  mockEngine.viewController = nil;

  OCMReject([mockEngine updateDisplays]);
  [viewController viewDidLayoutSubviews];
  OCMVerifyAll((id)mockEngine);
}

- (void)testUpdateViewportMetricsIfNeeded_DoesNotInvokeEngineWhenShouldBeIgnoredDuringRotation {
  FlutterEngine* mockEngine = OCMPartialMock([[FlutterEngine alloc] init]);
  [mockEngine createShell:@"" libraryURI:@"" initialRoute:nil];
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                                nibName:nil
                                                                                 bundle:nil];
  FlutterViewController* viewControllerMock = OCMPartialMock(viewController);
  UIScreen* screen = [self setUpMockScreen];
  OCMStub([viewControllerMock flutterScreenIfViewLoaded]).andReturn(screen);
  mockEngine.viewController = viewController;

  id mockCoordinator = OCMProtocolMock(@protocol(UIViewControllerTransitionCoordinator));
  OCMStub([mockCoordinator transitionDuration]).andReturn(0.5);

  // Mimic the device rotation.
  [viewController viewWillTransitionToSize:CGSizeZero withTransitionCoordinator:mockCoordinator];
  // Should not trigger the engine call when during rotation.
  [viewController updateViewportMetricsIfNeeded];

  OCMVerify(never(), [mockEngine updateViewportMetrics:flutter::ViewportMetrics()]);
}

- (void)testViewWillTransitionToSize_DoesDelayEngineCallIfNonZeroDuration {
  FlutterEngine* mockEngine = OCMPartialMock([[FlutterEngine alloc] init]);
  [mockEngine createShell:@"" libraryURI:@"" initialRoute:nil];
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                                nibName:nil
                                                                                 bundle:nil];
  FlutterViewController* viewControllerMock = OCMPartialMock(viewController);
  UIScreen* screen = [self setUpMockScreen];
  OCMStub([viewControllerMock flutterScreenIfViewLoaded]).andReturn(screen);
  mockEngine.viewController = viewController;

  // Mimic the device rotation with non-zero transition duration.
  NSTimeInterval transitionDuration = 0.5;
  id mockCoordinator = OCMProtocolMock(@protocol(UIViewControllerTransitionCoordinator));
  OCMStub([mockCoordinator transitionDuration]).andReturn(transitionDuration);

  flutter::ViewportMetrics viewportMetrics;
  OCMExpect([mockEngine updateViewportMetrics:viewportMetrics]).ignoringNonObjectArgs();

  [viewController viewWillTransitionToSize:CGSizeZero withTransitionCoordinator:mockCoordinator];
  // Should not immediately call the engine (this request should be ignored).
  [viewController updateViewportMetricsIfNeeded];
  OCMVerify(never(), [mockEngine updateViewportMetrics:flutter::ViewportMetrics()]);

  // Should delay the engine call for half of the transition duration.
  // Wait for additional transitionDuration to allow updateViewportMetrics calls if any.
  XCTWaiterResult result = [XCTWaiter
      waitForExpectations:@[ [self expectationWithDescription:@"Waiting for rotation duration"] ]
                  timeout:transitionDuration];
  XCTAssertEqual(result, XCTWaiterResultTimedOut);

  OCMVerifyAll(mockEngine);
}

- (void)testViewWillTransitionToSize_DoesNotDelayEngineCallIfZeroDuration {
  FlutterEngine* mockEngine = OCMPartialMock([[FlutterEngine alloc] init]);
  [mockEngine createShell:@"" libraryURI:@"" initialRoute:nil];
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                                nibName:nil
                                                                                 bundle:nil];
  FlutterViewController* viewControllerMock = OCMPartialMock(viewController);
  UIScreen* screen = [self setUpMockScreen];
  OCMStub([viewControllerMock flutterScreenIfViewLoaded]).andReturn(screen);
  mockEngine.viewController = viewController;

  // Mimic the device rotation with zero transition duration.
  id mockCoordinator = OCMProtocolMock(@protocol(UIViewControllerTransitionCoordinator));
  OCMStub([mockCoordinator transitionDuration]).andReturn(0);

  flutter::ViewportMetrics viewportMetrics;
  OCMExpect([mockEngine updateViewportMetrics:viewportMetrics]).ignoringNonObjectArgs();

  // Should immediately trigger the engine call, without delay.
  [viewController viewWillTransitionToSize:CGSizeZero withTransitionCoordinator:mockCoordinator];
  [viewController updateViewportMetricsIfNeeded];

  OCMVerifyAll(mockEngine);
}

- (void)testViewDidLoadDoesntInvokeEngineWhenNotTheViewController {
  FlutterEngine* mockEngine = OCMPartialMock([[FlutterEngine alloc] init]);
  [mockEngine createShell:@"" libraryURI:@"" initialRoute:nil];
  FlutterViewController* viewControllerA = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                                 nibName:nil
                                                                                  bundle:nil];
  mockEngine.viewController = nil;
  FlutterViewController* viewControllerB = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                                 nibName:nil
                                                                                  bundle:nil];
  mockEngine.viewController = viewControllerB;
  UIView* view = viewControllerA.view;
  XCTAssertNotNil(view);
  OCMVerify(never(), [mockEngine attachView]);
}

- (void)testViewDidLoadDoesInvokeEngineWhenIsTheViewController {
  FlutterEngine* mockEngine = OCMPartialMock([[FlutterEngine alloc] init]);
  [mockEngine createShell:@"" libraryURI:@"" initialRoute:nil];
  mockEngine.viewController = nil;
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                                nibName:nil
                                                                                 bundle:nil];
  mockEngine.viewController = viewController;
  UIView* view = viewController.view;
  XCTAssertNotNil(view);
  OCMVerify(times(1), [mockEngine attachView]);
}

- (void)testViewDidLoadDoesntInvokeEngineAttachViewWhenEngineNeedsLaunch {
  FlutterEngine* mockEngine = OCMPartialMock([[FlutterEngine alloc] init]);
  [mockEngine createShell:@"" libraryURI:@"" initialRoute:nil];
  mockEngine.viewController = nil;
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                                nibName:nil
                                                                                 bundle:nil];
  // sharedSetupWithProject sets the engine needs to be launched.
  [viewController sharedSetupWithProject:nil initialRoute:nil];
  mockEngine.viewController = viewController;
  UIView* view = viewController.view;
  XCTAssertNotNil(view);
  OCMVerify(never(), [mockEngine attachView]);
}

- (void)testSplashScreenViewRemoveNotCrash {
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"engine" project:nil];
  [engine runWithEntrypoint:nil];
  FlutterViewController* flutterViewController =
      [[FlutterViewController alloc] initWithEngine:engine nibName:nil bundle:nil];
  [flutterViewController setSplashScreenView:[[UIView alloc] init]];
  [flutterViewController setSplashScreenView:nil];
}

- (void)testInternalPluginsWeakPtrNotCrash {
  FlutterSendKeyEvent sendEvent;
  @autoreleasepool {
    FlutterViewController* vc = [[FlutterViewController alloc] initWithProject:nil
                                                                       nibName:nil
                                                                        bundle:nil];
    [vc addInternalPlugins];
    FlutterKeyboardManager* keyboardManager = vc.keyboardManager;
    FlutterEmbedderKeyResponder* keyPrimaryResponder = (FlutterEmbedderKeyResponder*)
        [(NSArray<id<FlutterKeyPrimaryResponder>>*)keyboardManager.primaryResponders firstObject];
    sendEvent = [keyPrimaryResponder sendEvent];
  }

  if (sendEvent) {
    sendEvent({}, nil, nil);
  }
}

// Regression test for https://github.com/flutter/engine/pull/32098.
- (void)testInternalPluginsInvokeInViewDidLoad {
  FlutterEngine* mockEngine = OCMPartialMock([[FlutterEngine alloc] init]);
  [mockEngine createShell:@"" libraryURI:@"" initialRoute:nil];
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                                nibName:nil
                                                                                 bundle:nil];
  UIView* view = viewController.view;
  // The implementation in viewDidLoad requires the viewControllers.viewLoaded is true.
  // Accessing the view to make sure the view loads in the memory,
  // which makes viewControllers.viewLoaded true.
  XCTAssertNotNil(view);
  [viewController viewDidLoad];
  OCMVerify([viewController addInternalPlugins]);
}

- (void)testBinaryMessenger {
  FlutterViewController* vc = [[FlutterViewController alloc] initWithEngine:self.mockEngine
                                                                    nibName:nil
                                                                     bundle:nil];
  XCTAssertNotNil(vc);
  id messenger = OCMProtocolMock(@protocol(FlutterBinaryMessenger));
  OCMStub([self.mockEngine binaryMessenger]).andReturn(messenger);
  XCTAssertEqual(vc.binaryMessenger, messenger);
  OCMVerify([self.mockEngine binaryMessenger]);
}

- (void)testViewControllerIsReleased {
  __weak FlutterViewController* weakViewController;
  __weak UIView* weakView;
  @autoreleasepool {
    FlutterEngine* engine = [[FlutterEngine alloc] init];

    [engine runWithEntrypoint:nil];
    FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:engine
                                                                                  nibName:nil
                                                                                   bundle:nil];
    weakViewController = viewController;
    [viewController loadView];
    [viewController viewDidLoad];
    weakView = viewController.view;
    XCTAssertTrue([viewController.view isKindOfClass:[FlutterView class]]);
  }
  XCTAssertNil(weakViewController);
  XCTAssertNil(weakView);
}

- (void)testLoadViewHidesScrollEdgeEffectsOnScrollToTopHelper {
  if (@available(iOS 26.0, *)) {
    FlutterViewController* viewController =
        [[FlutterViewController alloc] initWithEngine:self.mockEngine nibName:nil bundle:nil];
    [viewController loadView];
    XCTAssertTrue(viewController.scrollView.topEdgeEffect.hidden);
    XCTAssertTrue(viewController.scrollView.bottomEdgeEffect.hidden);
    XCTAssertTrue(viewController.scrollView.leftEdgeEffect.hidden);
    XCTAssertTrue(viewController.scrollView.rightEdgeEffect.hidden);
  }
}

#pragma mark - Platform Brightness

- (void)testItReportsLightPlatformBrightnessByDefault {
  // Setup test.
  id settingsChannel = OCMClassMock([FlutterBasicMessageChannel class]);
  OCMStub([self.mockEngine settingsChannel]).andReturn(settingsChannel);

  FlutterViewController* vc = [[FlutterViewController alloc] initWithEngine:self.mockEngine
                                                                    nibName:nil
                                                                     bundle:nil];

  // Exercise behavior under test.
  [vc traitCollectionDidChange:nil];

  // Verify behavior.
  OCMVerify([settingsChannel sendMessage:[OCMArg checkWithBlock:^BOOL(id message) {
                               return [message[@"platformBrightness"] isEqualToString:@"light"];
                             }]]);

  // Clean up mocks
  [settingsChannel stopMocking];
}

- (void)testItReportsPlatformBrightnessWhenViewWillAppear {
  // Setup test.
  id settingsChannel = OCMClassMock([FlutterBasicMessageChannel class]);
  FlutterEngine* mockEngine = OCMPartialMock([[FlutterEngine alloc] init]);
  [mockEngine createShell:@"" libraryURI:@"" initialRoute:nil];
  OCMStub([mockEngine settingsChannel]).andReturn(settingsChannel);
  FlutterViewController* vc = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                    nibName:nil
                                                                     bundle:nil];

  // Exercise behavior under test.
  [vc viewWillAppear:false];

  // Verify behavior.
  OCMVerify([settingsChannel sendMessage:[OCMArg checkWithBlock:^BOOL(id message) {
                               return [message[@"platformBrightness"] isEqualToString:@"light"];
                             }]]);

  // Clean up mocks
  [settingsChannel stopMocking];
}

- (void)testItReportsDarkPlatformBrightnessWhenTraitCollectionRequestsIt {
  // Setup test.
  id settingsChannel = OCMClassMock([FlutterBasicMessageChannel class]);
  OCMStub([self.mockEngine settingsChannel]).andReturn(settingsChannel);
  id mockTraitCollection =
      [self fakeTraitCollectionWithUserInterfaceStyle:UIUserInterfaceStyleDark];

  // We partially mock the real FlutterViewController to act as the OS and report
  // the UITraitCollection of our choice. Mocking the object under test is not
  // desirable, but given that the OS does not offer a DI approach to providing
  // our own UITraitCollection, this seems to be the least bad option.
  id partialMockVC = OCMPartialMock([[FlutterViewController alloc] initWithEngine:self.mockEngine
                                                                          nibName:nil
                                                                           bundle:nil]);
  OCMStub([partialMockVC traitCollection]).andReturn(mockTraitCollection);

  // Exercise behavior under test.
  [partialMockVC traitCollectionDidChange:nil];

  // Verify behavior.
  OCMVerify([settingsChannel sendMessage:[OCMArg checkWithBlock:^BOOL(id message) {
                               return [message[@"platformBrightness"] isEqualToString:@"dark"];
                             }]]);

  // Clean up mocks
  [partialMockVC stopMocking];
  [settingsChannel stopMocking];
  [mockTraitCollection stopMocking];
}

// Creates a mocked UITraitCollection with nil values for everything except userInterfaceStyle,
// which is set to the given "style".
- (UITraitCollection*)fakeTraitCollectionWithUserInterfaceStyle:(UIUserInterfaceStyle)style {
  id mockTraitCollection = OCMClassMock([UITraitCollection class]);
  OCMStub([mockTraitCollection userInterfaceStyle]).andReturn(style);
  return mockTraitCollection;
}

- (void)testTraitCollectionDidChangeCallsResetIntrinsicContentSizeWhenAutoResizable {
  // Setup test.
  id mockEngine = OCMPartialMock([[FlutterEngine alloc] init]);
  [mockEngine createShell:@"" libraryURI:@"" initialRoute:nil];

  FlutterViewController* realVC = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                        nibName:nil
                                                                         bundle:nil];
  id partialMockVC = OCMPartialMock(realVC);

  id mockFlutterView = OCMClassMock([FlutterView class]);
  OCMStub([partialMockVC flutterView]).andReturn(mockFlutterView);

  // Ensure isAutoResizable is YES
  OCMStub([partialMockVC isAutoResizable]).andReturn(YES);

  // Expect resetIntrinsicContentSize to be called on mockFlutterView
  OCMExpect([mockFlutterView resetIntrinsicContentSize]);

  // Exercise behavior under test.
  [partialMockVC traitCollectionDidChange:nil];

  // Verify behavior.
  OCMVerifyAll(mockFlutterView);

  // Clean up mocks
  [partialMockVC stopMocking];
  [mockFlutterView stopMocking];
}

#pragma mark - Platform Contrast

- (void)testItReportsNormalPlatformContrastByDefault {
  // Setup test.
  id settingsChannel = OCMClassMock([FlutterBasicMessageChannel class]);
  OCMStub([self.mockEngine settingsChannel]).andReturn(settingsChannel);

  FlutterViewController* vc = [[FlutterViewController alloc] initWithEngine:self.mockEngine
                                                                    nibName:nil
                                                                     bundle:nil];

  // Exercise behavior under test.
  [vc traitCollectionDidChange:nil];

  // Verify behavior.
  OCMVerify([settingsChannel sendMessage:[OCMArg checkWithBlock:^BOOL(id message) {
                               return [message[@"platformContrast"] isEqualToString:@"normal"];
                             }]]);

  // Clean up mocks
  [settingsChannel stopMocking];
}

- (void)testItReportsPlatformContrastWhenViewWillAppear {
  FlutterEngine* mockEngine = OCMPartialMock([[FlutterEngine alloc] init]);
  [mockEngine createShell:@"" libraryURI:@"" initialRoute:nil];

  // Setup test.
  id settingsChannel = OCMClassMock([FlutterBasicMessageChannel class]);
  OCMStub([mockEngine settingsChannel]).andReturn(settingsChannel);
  FlutterViewController* vc = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                    nibName:nil
                                                                     bundle:nil];

  // Exercise behavior under test.
  [vc viewWillAppear:false];

  // Verify behavior.
  OCMVerify([settingsChannel sendMessage:[OCMArg checkWithBlock:^BOOL(id message) {
                               return [message[@"platformContrast"] isEqualToString:@"normal"];
                             }]]);

  // Clean up mocks
  [settingsChannel stopMocking];
}

- (void)testItReportsHighContrastWhenTraitCollectionRequestsIt {
  // Setup test.
  id settingsChannel = OCMClassMock([FlutterBasicMessageChannel class]);
  OCMStub([self.mockEngine settingsChannel]).andReturn(settingsChannel);

  id mockTraitCollection = [self fakeTraitCollectionWithContrast:UIAccessibilityContrastHigh];

  // We partially mock the real FlutterViewController to act as the OS and report
  // the UITraitCollection of our choice. Mocking the object under test is not
  // desirable, but given that the OS does not offer a DI approach to providing
  // our own UITraitCollection, this seems to be the least bad option.
  id partialMockVC = OCMPartialMock([[FlutterViewController alloc] initWithEngine:self.mockEngine
                                                                          nibName:nil
                                                                           bundle:nil]);
  OCMStub([partialMockVC traitCollection]).andReturn(mockTraitCollection);

  // Exercise behavior under test.
  [partialMockVC traitCollectionDidChange:mockTraitCollection];

  // Verify behavior.
  OCMVerify([settingsChannel sendMessage:[OCMArg checkWithBlock:^BOOL(id message) {
                               return [message[@"platformContrast"] isEqualToString:@"high"];
                             }]]);

  // Clean up mocks
  [partialMockVC stopMocking];
  [settingsChannel stopMocking];
  [mockTraitCollection stopMocking];
}

- (void)testItReportsAlwaysUsed24HourFormat {
  // Setup test.
  id settingsChannel = OCMStrictClassMock([FlutterBasicMessageChannel class]);
  OCMStub([self.mockEngine settingsChannel]).andReturn(settingsChannel);
  FlutterViewController* vc = [[FlutterViewController alloc] initWithEngine:self.mockEngine
                                                                    nibName:nil
                                                                     bundle:nil];
  // Test the YES case.
  id mockHourFormat = OCMClassMock([FlutterHourFormat class]);
  OCMStub([mockHourFormat isAlwaysUse24HourFormat]).andReturn(YES);
  OCMExpect([settingsChannel sendMessage:[OCMArg checkWithBlock:^BOOL(id message) {
                               return [message[@"alwaysUse24HourFormat"] isEqual:@(YES)];
                             }]]);
  [vc onUserSettingsChanged:nil];
  [mockHourFormat stopMocking];

  // Test the NO case.
  mockHourFormat = OCMClassMock([FlutterHourFormat class]);
  OCMStub([mockHourFormat isAlwaysUse24HourFormat]).andReturn(NO);
  OCMExpect([settingsChannel sendMessage:[OCMArg checkWithBlock:^BOOL(id message) {
                               return [message[@"alwaysUse24HourFormat"] isEqual:@(NO)];
                             }]]);
  [vc onUserSettingsChanged:nil];
  [mockHourFormat stopMocking];

  // Clean up mocks.
  [settingsChannel stopMocking];
}

- (void)testOnAccessibilityStatusChangedCallsEnableSemanticsWithFlags {
  FlutterViewController* viewController =
      [[FlutterViewController alloc] initWithEngine:self.mockEngine nibName:nil bundle:nil];
  id mockAccessibilityFeatures = OCMClassMock([FlutterAccessibilityFeatures class]);
  OCMStub([mockAccessibilityFeatures flags]).andReturn(333);
  id mockViewController = OCMPartialMock(viewController);
  OCMStub([mockViewController accessibilityFeatures]).andReturn(mockAccessibilityFeatures);

  [mockViewController onAccessibilityStatusChanged:nil];
  OCMVerify([self.mockEngine enableSemantics:[OCMArg any] withFlags:333]);
}

- (void)testHandleAccessibilityNotifications {
  FlutterViewController* viewController =
      [[FlutterViewController alloc] initWithEngine:self.mockEngine nibName:nil bundle:nil];
  id mockViewController = OCMPartialMock(viewController);
  __block NSUInteger callsCount = 0;
  OCMStub([mockViewController onAccessibilityStatusChanged:[OCMArg isNotNil]])
      .andDo(^(NSInvocation* invocation) {
        callsCount++;
      });

  FlutterAccessibilityFeatures* accessibilityFeatures = [[FlutterAccessibilityFeatures alloc] init];
  NSArray<NSString*>* accessibilityNotification = [accessibilityFeatures observedNotificationNames];

  for (NSUInteger i = 0; i < [accessibilityNotification count]; i++) {
    NSString* notificationName = [accessibilityNotification objectAtIndex:i];
    [[NSNotificationCenter defaultCenter] postNotificationName:notificationName object:nil];
    XCTAssertEqual(callsCount, i + 1);
  }
}

- (void)testAccessibilityPerformEscapePopsRoute {
  FlutterEngine* mockEngine = OCMPartialMock([[FlutterEngine alloc] init]);
  [mockEngine createShell:@"" libraryURI:@"" initialRoute:nil];
  id mockNavigationChannel = OCMClassMock([FlutterMethodChannel class]);
  OCMStub([mockEngine navigationChannel]).andReturn(mockNavigationChannel);

  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                                nibName:nil
                                                                                 bundle:nil];
  XCTAssertTrue([viewController accessibilityPerformEscape]);

  OCMVerify([mockNavigationChannel invokeMethod:@"popRoute" arguments:nil]);

  [mockNavigationChannel stopMocking];
}

- (void)testPerformOrientationUpdateForcesOrientationChange {
  [self orientationTestWithOrientationUpdate:UIInterfaceOrientationMaskPortrait
                          currentOrientation:UIInterfaceOrientationLandscapeLeft
                        didChangeOrientation:YES
                        resultingOrientation:UIInterfaceOrientationPortrait];

  [self orientationTestWithOrientationUpdate:UIInterfaceOrientationMaskPortrait
                          currentOrientation:UIInterfaceOrientationLandscapeRight
                        didChangeOrientation:YES
                        resultingOrientation:UIInterfaceOrientationPortrait];

  [self orientationTestWithOrientationUpdate:UIInterfaceOrientationMaskPortrait
                          currentOrientation:UIInterfaceOrientationPortraitUpsideDown
                        didChangeOrientation:YES
                        resultingOrientation:UIInterfaceOrientationPortrait];

  [self orientationTestWithOrientationUpdate:UIInterfaceOrientationMaskPortraitUpsideDown
                          currentOrientation:UIInterfaceOrientationLandscapeLeft
                        didChangeOrientation:YES
                        resultingOrientation:UIInterfaceOrientationPortraitUpsideDown];

  [self orientationTestWithOrientationUpdate:UIInterfaceOrientationMaskPortraitUpsideDown
                          currentOrientation:UIInterfaceOrientationLandscapeRight
                        didChangeOrientation:YES
                        resultingOrientation:UIInterfaceOrientationPortraitUpsideDown];

  [self orientationTestWithOrientationUpdate:UIInterfaceOrientationMaskPortraitUpsideDown
                          currentOrientation:UIInterfaceOrientationPortrait
                        didChangeOrientation:YES
                        resultingOrientation:UIInterfaceOrientationPortraitUpsideDown];

  [self orientationTestWithOrientationUpdate:UIInterfaceOrientationMaskLandscape
                          currentOrientation:UIInterfaceOrientationPortrait
                        didChangeOrientation:YES
                        resultingOrientation:UIInterfaceOrientationLandscapeLeft];

  [self orientationTestWithOrientationUpdate:UIInterfaceOrientationMaskLandscape
                          currentOrientation:UIInterfaceOrientationPortraitUpsideDown
                        didChangeOrientation:YES
                        resultingOrientation:UIInterfaceOrientationLandscapeLeft];

  [self orientationTestWithOrientationUpdate:UIInterfaceOrientationMaskLandscapeLeft
                          currentOrientation:UIInterfaceOrientationPortrait
                        didChangeOrientation:YES
                        resultingOrientation:UIInterfaceOrientationLandscapeLeft];

  [self orientationTestWithOrientationUpdate:UIInterfaceOrientationMaskLandscapeLeft
                          currentOrientation:UIInterfaceOrientationLandscapeRight
                        didChangeOrientation:YES
                        resultingOrientation:UIInterfaceOrientationLandscapeLeft];

  [self orientationTestWithOrientationUpdate:UIInterfaceOrientationMaskLandscapeLeft
                          currentOrientation:UIInterfaceOrientationPortraitUpsideDown
                        didChangeOrientation:YES
                        resultingOrientation:UIInterfaceOrientationLandscapeLeft];

  [self orientationTestWithOrientationUpdate:UIInterfaceOrientationMaskLandscapeRight
                          currentOrientation:UIInterfaceOrientationPortrait
                        didChangeOrientation:YES
                        resultingOrientation:UIInterfaceOrientationLandscapeRight];

  [self orientationTestWithOrientationUpdate:UIInterfaceOrientationMaskLandscapeRight
                          currentOrientation:UIInterfaceOrientationLandscapeLeft
                        didChangeOrientation:YES
                        resultingOrientation:UIInterfaceOrientationLandscapeRight];

  [self orientationTestWithOrientationUpdate:UIInterfaceOrientationMaskLandscapeRight
                          currentOrientation:UIInterfaceOrientationPortraitUpsideDown
                        didChangeOrientation:YES
                        resultingOrientation:UIInterfaceOrientationLandscapeRight];

  [self orientationTestWithOrientationUpdate:UIInterfaceOrientationMaskAllButUpsideDown
                          currentOrientation:UIInterfaceOrientationPortraitUpsideDown
                        didChangeOrientation:YES
                        resultingOrientation:UIInterfaceOrientationPortrait];
}

- (void)testPerformOrientationUpdateDoesNotForceOrientationChange {
  [self orientationTestWithOrientationUpdate:UIInterfaceOrientationMaskAll
                          currentOrientation:UIInterfaceOrientationPortrait
                        didChangeOrientation:NO
                        resultingOrientation:static_cast<UIInterfaceOrientation>(0)];

  [self orientationTestWithOrientationUpdate:UIInterfaceOrientationMaskAll
                          currentOrientation:UIInterfaceOrientationPortraitUpsideDown
                        didChangeOrientation:NO
                        resultingOrientation:static_cast<UIInterfaceOrientation>(0)];

  [self orientationTestWithOrientationUpdate:UIInterfaceOrientationMaskAll
                          currentOrientation:UIInterfaceOrientationLandscapeLeft
                        didChangeOrientation:NO
                        resultingOrientation:static_cast<UIInterfaceOrientation>(0)];

  [self orientationTestWithOrientationUpdate:UIInterfaceOrientationMaskAll
                          currentOrientation:UIInterfaceOrientationLandscapeRight
                        didChangeOrientation:NO
                        resultingOrientation:static_cast<UIInterfaceOrientation>(0)];

  [self orientationTestWithOrientationUpdate:UIInterfaceOrientationMaskAllButUpsideDown
                          currentOrientation:UIInterfaceOrientationPortrait
                        didChangeOrientation:NO
                        resultingOrientation:static_cast<UIInterfaceOrientation>(0)];

  [self orientationTestWithOrientationUpdate:UIInterfaceOrientationMaskAllButUpsideDown
                          currentOrientation:UIInterfaceOrientationLandscapeLeft
                        didChangeOrientation:NO
                        resultingOrientation:static_cast<UIInterfaceOrientation>(0)];

  [self orientationTestWithOrientationUpdate:UIInterfaceOrientationMaskAllButUpsideDown
                          currentOrientation:UIInterfaceOrientationLandscapeRight
                        didChangeOrientation:NO
                        resultingOrientation:static_cast<UIInterfaceOrientation>(0)];

  [self orientationTestWithOrientationUpdate:UIInterfaceOrientationMaskPortrait
                          currentOrientation:UIInterfaceOrientationPortrait
                        didChangeOrientation:NO
                        resultingOrientation:static_cast<UIInterfaceOrientation>(0)];

  [self orientationTestWithOrientationUpdate:UIInterfaceOrientationMaskPortraitUpsideDown
                          currentOrientation:UIInterfaceOrientationPortraitUpsideDown
                        didChangeOrientation:NO
                        resultingOrientation:static_cast<UIInterfaceOrientation>(0)];

  [self orientationTestWithOrientationUpdate:UIInterfaceOrientationMaskLandscape
                          currentOrientation:UIInterfaceOrientationLandscapeLeft
                        didChangeOrientation:NO
                        resultingOrientation:static_cast<UIInterfaceOrientation>(0)];

  [self orientationTestWithOrientationUpdate:UIInterfaceOrientationMaskLandscape
                          currentOrientation:UIInterfaceOrientationLandscapeRight
                        didChangeOrientation:NO
                        resultingOrientation:static_cast<UIInterfaceOrientation>(0)];

  [self orientationTestWithOrientationUpdate:UIInterfaceOrientationMaskLandscapeLeft
                          currentOrientation:UIInterfaceOrientationLandscapeLeft
                        didChangeOrientation:NO
                        resultingOrientation:static_cast<UIInterfaceOrientation>(0)];

  [self orientationTestWithOrientationUpdate:UIInterfaceOrientationMaskLandscapeRight
                          currentOrientation:UIInterfaceOrientationLandscapeRight
                        didChangeOrientation:NO
                        resultingOrientation:static_cast<UIInterfaceOrientation>(0)];
}

// Perform an orientation update test that fails when the expected outcome
// for an orientation update is not met
- (void)orientationTestWithOrientationUpdate:(UIInterfaceOrientationMask)mask
                          currentOrientation:(UIInterfaceOrientation)currentOrientation
                        didChangeOrientation:(BOOL)didChange
                        resultingOrientation:(UIInterfaceOrientation)resultingOrientation {
  id mockApplication = OCMClassMock([UIApplication class]);
  id mockWindowScene;
  id deviceMock;
  id mockVC;
  __block __weak id weakPreferences;
  @autoreleasepool {
    FlutterViewController* realVC = [[FlutterViewController alloc] initWithEngine:self.mockEngine
                                                                          nibName:nil
                                                                           bundle:nil];

    if (@available(iOS 16.0, *)) {
      mockWindowScene = OCMClassMock([UIWindowScene class]);
      mockVC = OCMPartialMock(realVC);
      OCMStub([mockVC flutterWindowSceneIfViewLoaded]).andReturn(mockWindowScene);
      if (realVC.supportedInterfaceOrientations == mask) {
        OCMReject([mockWindowScene requestGeometryUpdateWithPreferences:[OCMArg any]
                                                           errorHandler:[OCMArg any]]);
      } else {
        // iOS 16 will decide whether to rotate based on the new preference, so always set it
        // when it changes.
        OCMExpect([mockWindowScene
            requestGeometryUpdateWithPreferences:[OCMArg checkWithBlock:^BOOL(
                                                             UIWindowSceneGeometryPreferencesIOS*
                                                                 preferences) {
              weakPreferences = preferences;
              return preferences.interfaceOrientations == mask;
            }]
                                    errorHandler:[OCMArg any]]);
      }
      OCMStub([mockApplication sharedApplication]).andReturn(mockApplication);
      OCMStub([mockApplication connectedScenes]).andReturn([NSSet setWithObject:mockWindowScene]);
    } else {
      deviceMock = OCMPartialMock([UIDevice currentDevice]);
      if (!didChange) {
        OCMReject([deviceMock setValue:[OCMArg any] forKey:@"orientation"]);
      } else {
        OCMExpect([deviceMock setValue:@(resultingOrientation) forKey:@"orientation"]);
      }
      mockWindowScene = OCMClassMock([UIWindowScene class]);
      mockVC = OCMPartialMock(realVC);
      OCMStub([mockVC flutterWindowSceneIfViewLoaded]).andReturn(mockWindowScene);
      OCMStub(((UIWindowScene*)mockWindowScene).interfaceOrientation).andReturn(currentOrientation);
    }

    [realVC performOrientationUpdate:mask];
    if (@available(iOS 16.0, *)) {
      OCMVerifyAll(mockWindowScene);
    } else {
      OCMVerifyAll(deviceMock);
    }
  }
  [mockWindowScene stopMocking];
  [deviceMock stopMocking];
  [mockApplication stopMocking];
  XCTAssertNil(weakPreferences);
}

// Creates a mocked UITraitCollection with nil values for everything except accessibilityContrast,
// which is set to the given "contrast".
- (UITraitCollection*)fakeTraitCollectionWithContrast:(UIAccessibilityContrast)contrast {
  id mockTraitCollection = OCMClassMock([UITraitCollection class]);
  OCMStub([mockTraitCollection accessibilityContrast]).andReturn(contrast);
  return mockTraitCollection;
}

- (void)testWillDeallocNotification {
  XCTestExpectation* expectation =
      [[XCTestExpectation alloc] initWithDescription:@"notification called"];
  id engine = [[MockEngine alloc] init];
  @autoreleasepool {
    // NOLINTNEXTLINE(clang-analyzer-deadcode.DeadStores)
    FlutterViewController* realVC = [[FlutterViewController alloc] initWithEngine:engine
                                                                          nibName:nil
                                                                           bundle:nil];
    [NSNotificationCenter.defaultCenter addObserverForName:FlutterViewControllerWillDealloc
                                                    object:nil
                                                     queue:[NSOperationQueue mainQueue]
                                                usingBlock:^(NSNotification* _Nonnull note) {
                                                  [expectation fulfill];
                                                }];
    XCTAssertNotNil(realVC);
    realVC = nil;
  }
  [self waitForExpectations:@[ expectation ] timeout:1.0];
}

- (void)testReleasesKeyboardManagerOnDealloc {
  __weak FlutterKeyboardManager* weakKeyboardManager = nil;
  @autoreleasepool {
    FlutterViewController* viewController = [[FlutterViewController alloc] init];

    [viewController addInternalPlugins];
    weakKeyboardManager = viewController.keyboardManager;
    XCTAssertNotNil(weakKeyboardManager);
    [viewController deregisterNotifications];
    viewController = nil;
  }
  // View controller has released the keyboard manager.
  XCTAssertNil(weakKeyboardManager);
}

- (void)testDoesntLoadViewInInit {
  FlutterDartProject* project = [[FlutterDartProject alloc] init];
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar" project:project];
  [engine createShell:@"" libraryURI:@"" initialRoute:nil];
  FlutterViewController* realVC = [[FlutterViewController alloc] initWithEngine:engine
                                                                        nibName:nil
                                                                         bundle:nil];
  XCTAssertFalse([realVC isViewLoaded], @"shouldn't have loaded since it hasn't been shown");
  engine.viewController = nil;
}

- (void)testHideOverlay {
  FlutterDartProject* project = [[FlutterDartProject alloc] init];
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar" project:project];
  [engine createShell:@"" libraryURI:@"" initialRoute:nil];
  FlutterViewController* realVC = [[FlutterViewController alloc] initWithEngine:engine
                                                                        nibName:nil
                                                                         bundle:nil];
  XCTAssertFalse(realVC.prefersHomeIndicatorAutoHidden, @"");
  [NSNotificationCenter.defaultCenter postNotificationName:FlutterViewControllerHideHomeIndicator
                                                    object:nil];
  XCTAssertTrue(realVC.prefersHomeIndicatorAutoHidden, @"");
  engine.viewController = nil;
}

- (void)testNotifyLowMemory {
  FlutterEnginePartialMock* mockEngine = [[FlutterEnginePartialMock alloc] init];
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                                nibName:nil
                                                                                 bundle:nil];
  id viewControllerMock = OCMPartialMock(viewController);
  OCMStub([viewControllerMock surfaceUpdated:NO]);
  [viewController beginAppearanceTransition:NO animated:NO];
  [viewController endAppearanceTransition];
  XCTAssertTrue(mockEngine.didCallNotifyLowMemory);
}

- (void)sendMessage:(id _Nullable)message reply:(FlutterReply _Nullable)callback {
  NSMutableDictionary* replyMessage = [@{
    @"handled" : @YES,
  } mutableCopy];
  // Response is async, so we have to post it to the run loop instead of calling
  // it directly.
  self.messageSent = message;
  CFRunLoopPerformBlock(CFRunLoopGetCurrent(), fml::MessageLoopDarwin::kMessageLoopCFRunLoopMode,
                        ^() {
                          callback(replyMessage);
                        });
}

- (void)testValidKeyUpEvent API_AVAILABLE(ios(13.4)) {
  if (@available(iOS 13.4, *)) {
    // noop
  } else {
    return;
  }
  FlutterEnginePartialMock* mockEngine = [[FlutterEnginePartialMock alloc] init];
  mockEngine.keyEventChannel = OCMClassMock([FlutterBasicMessageChannel class]);
  OCMStub([mockEngine.keyEventChannel sendMessage:[OCMArg any] reply:[OCMArg any]])
      .andCall(self, @selector(sendMessage:reply:));
  OCMStub([self.mockTextInputPlugin handlePress:[OCMArg any]]).andReturn(YES);
  mockEngine.textInputPlugin = self.mockTextInputPlugin;

  FlutterViewController* vc = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                    nibName:nil
                                                                     bundle:nil];

  // Allocate the keyboard manager in the view controller by adding the internal
  // plugins.
  [vc addInternalPlugins];

  [vc handlePressEvent:keyUpEvent(UIKeyboardHIDUsageKeyboardA, UIKeyModifierShift, 123.0)
            nextAction:^(){
            }];

  XCTAssert(self.messageSent != nil);
  XCTAssert([self.messageSent[@"keymap"] isEqualToString:@"ios"]);
  XCTAssert([self.messageSent[@"type"] isEqualToString:@"keyup"]);
  XCTAssert([self.messageSent[@"keyCode"] isEqualToNumber:[NSNumber numberWithInt:4]]);
  XCTAssert([self.messageSent[@"modifiers"] isEqualToNumber:[NSNumber numberWithInt:0]]);
  XCTAssert([self.messageSent[@"characters"] isEqualToString:@""]);
  XCTAssert([self.messageSent[@"charactersIgnoringModifiers"] isEqualToString:@""]);
  [vc deregisterNotifications];
}

- (void)testValidKeyDownEvent API_AVAILABLE(ios(13.4)) {
  if (@available(iOS 13.4, *)) {
    // noop
  } else {
    return;
  }

  FlutterEnginePartialMock* mockEngine = [[FlutterEnginePartialMock alloc] init];
  mockEngine.keyEventChannel = OCMClassMock([FlutterBasicMessageChannel class]);
  OCMStub([mockEngine.keyEventChannel sendMessage:[OCMArg any] reply:[OCMArg any]])
      .andCall(self, @selector(sendMessage:reply:));
  OCMStub([self.mockTextInputPlugin handlePress:[OCMArg any]]).andReturn(YES);
  mockEngine.textInputPlugin = self.mockTextInputPlugin;

  __strong FlutterViewController* vc = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                             nibName:nil
                                                                              bundle:nil];
  // Allocate the keyboard manager in the view controller by adding the internal
  // plugins.
  [vc addInternalPlugins];

  [vc handlePressEvent:keyDownEvent(UIKeyboardHIDUsageKeyboardA, UIKeyModifierShift, 123.0f, "A",
                                    "a")
            nextAction:^(){
            }];

  XCTAssert(self.messageSent != nil);
  XCTAssert([self.messageSent[@"keymap"] isEqualToString:@"ios"]);
  XCTAssert([self.messageSent[@"type"] isEqualToString:@"keydown"]);
  XCTAssert([self.messageSent[@"keyCode"] isEqualToNumber:[NSNumber numberWithInt:4]]);
  XCTAssert([self.messageSent[@"modifiers"] isEqualToNumber:[NSNumber numberWithInt:0]]);
  XCTAssert([self.messageSent[@"characters"] isEqualToString:@"A"]);
  XCTAssert([self.messageSent[@"charactersIgnoringModifiers"] isEqualToString:@"a"]);
  [vc deregisterNotifications];
  vc = nil;
}

- (void)testIgnoredKeyEvents API_AVAILABLE(ios(13.4)) {
  if (@available(iOS 13.4, *)) {
    // noop
  } else {
    return;
  }
  id keyEventChannel = OCMClassMock([FlutterBasicMessageChannel class]);
  OCMStub([keyEventChannel sendMessage:[OCMArg any] reply:[OCMArg any]])
      .andCall(self, @selector(sendMessage:reply:));
  OCMStub([self.mockTextInputPlugin handlePress:[OCMArg any]]).andReturn(YES);
  OCMStub([self.mockEngine keyEventChannel]).andReturn(keyEventChannel);

  FlutterViewController* vc = [[FlutterViewController alloc] initWithEngine:self.mockEngine
                                                                    nibName:nil
                                                                     bundle:nil];

  // Allocate the keyboard manager in the view controller by adding the internal
  // plugins.
  [vc addInternalPlugins];

  [vc handlePressEvent:keyEventWithPhase(UIPressPhaseStationary, UIKeyboardHIDUsageKeyboardA,
                                         UIKeyModifierShift, 123.0)
            nextAction:^(){
            }];
  [vc handlePressEvent:keyEventWithPhase(UIPressPhaseCancelled, UIKeyboardHIDUsageKeyboardA,
                                         UIKeyModifierShift, 123.0)
            nextAction:^(){
            }];
  [vc handlePressEvent:keyEventWithPhase(UIPressPhaseChanged, UIKeyboardHIDUsageKeyboardA,
                                         UIKeyModifierShift, 123.0)
            nextAction:^(){
            }];

  XCTAssert(self.messageSent == nil);
  OCMVerify(never(), [keyEventChannel sendMessage:[OCMArg any]]);
  [vc deregisterNotifications];
}

- (void)testPanGestureRecognizer API_AVAILABLE(ios(13.4)) {
  if (@available(iOS 13.4, *)) {
    // noop
  } else {
    return;
  }

  FlutterViewController* vc = [[FlutterViewController alloc] initWithEngine:self.mockEngine
                                                                    nibName:nil
                                                                     bundle:nil];
  XCTAssertNotNil(vc);
  UIView* view = vc.view;
  XCTAssertNotNil(view);
  NSArray* gestureRecognizers = view.gestureRecognizers;
  XCTAssertNotNil(gestureRecognizers);

  BOOL found = NO;
  for (id gesture in gestureRecognizers) {
    if ([gesture isKindOfClass:[UIPanGestureRecognizer class]]) {
      found = YES;
      break;
    }
  }
  XCTAssertTrue(found);
}

- (void)testMouseSupport API_AVAILABLE(ios(13.4)) {
  if (@available(iOS 13.4, *)) {
    // noop
  } else {
    return;
  }

  FlutterViewController* vc = [[FlutterViewController alloc] initWithEngine:self.mockEngine
                                                                    nibName:nil
                                                                     bundle:nil];
  XCTAssertNotNil(vc);

  id mockPanGestureRecognizer = OCMClassMock([UIPanGestureRecognizer class]);
  XCTAssertNotNil(mockPanGestureRecognizer);

  [vc discreteScrollEvent:mockPanGestureRecognizer];

  // The mouse position within panGestureRecognizer should be checked
  [[mockPanGestureRecognizer verify] locationInView:[OCMArg any]];
  FlutterIOSPointerEvent dummyEvent{};
  [[[self.mockEngine verify] ignoringNonObjectArgs] dispatchPointerEvents:&dummyEvent count:1];
}

// Verify stylus and touch-geometry fields.
//
// Ensure `tilt` and `orientation` are correctly renormalized. iOS reports angles relative to the
// surface plane with 0 representing horizontal. The engine expects them relative to the surface
// normal with zero representing vertical.
- (void)testStylusTouchFieldsSurviveConversion {
  PointerDataCapturingEngine* engine = [[PointerDataCapturingEngine alloc] initWithName:@"foobar"
                                                                                project:nil];
  // `-[FlutterEngine setViewController:]` requires PlatformViewIOS, which only exists after
  // the shell has been created.
  [engine run];
  FlutterViewController* vc = [[FlutterViewController alloc] initWithEngine:engine
                                                                    nibName:nil
                                                                     bundle:nil];
  XCTAssertNotNil(vc);

  // A stylus held at 30 degrees off the surface, swung 45 degrees clockwise from the +x axis.
  const CGFloat altitudeAngle = M_PI / 6;  // 30 degrees from the surface plane.
  const CGFloat azimuthAngle = M_PI / 4;   // 45 degrees clockwise from +x.
  const CGFloat force = 0.75;
  const CGFloat maximumPossibleForce = 4.0;
  const CGFloat majorRadius = 20.0;
  const CGFloat majorRadiusTolerance = 3.0;

  id fakeTouch = OCMPartialMock([[UITouch alloc] init]);
  [fakeTouch setPhase:UITouchPhaseBegan];
  OCMStub([fakeTouch force]).andReturn(force);
  OCMStub([fakeTouch maximumPossibleForce]).andReturn(maximumPossibleForce);
  OCMStub([fakeTouch majorRadius]).andReturn(majorRadius);
  OCMStub([fakeTouch majorRadiusTolerance]).andReturn(majorRadiusTolerance);
  OCMStub([fakeTouch altitudeAngle]).andReturn(altitudeAngle);
  OCMStub([fakeTouch azimuthAngleInView:[OCMArg any]]).andReturn(azimuthAngle);

  [vc dispatchTouches:[NSSet setWithObject:fakeTouch] pointerPhaseOverride:nullptr event:nil];

  const std::vector<flutter::PointerData>& captured = [engine capturedPointerData];
  XCTAssertEqual(captured.size(), 1u);
  const flutter::PointerData& data = captured[0];

  const double tolerance = 1e-6;

  // Pressure is a straight copy; `pressure_min` is always 0.
  XCTAssertEqualWithAccuracy(data.pressure, force, tolerance);
  XCTAssertEqualWithAccuracy(data.pressure_max, maximumPossibleForce, tolerance);
  XCTAssertEqualWithAccuracy(data.pressure_min, 0.0, tolerance);

  // Radius is a copy, with the tolerance applied symmetrically to produce min/max.
  XCTAssertEqualWithAccuracy(data.radius_major, majorRadius, tolerance);
  XCTAssertEqualWithAccuracy(data.radius_min, majorRadius - majorRadiusTolerance, tolerance);
  XCTAssertEqualWithAccuracy(data.radius_max, majorRadius + majorRadiusTolerance, tolerance);

  // iOS measures altitude from the surface plane; `PointerData.tilt` measures from the surface
  // normal. Same range, swapped origin, so the two are complements about pi/2.
  XCTAssertEqualWithAccuracy(data.tilt, M_PI_2 - altitudeAngle, tolerance);

  // iOS measures azimuth from the +x axis; `PointerData.orientation` measures from the +y axis.
  // Same sweep direction, phase-shifted by pi/2.
  XCTAssertEqualWithAccuracy(data.orientation, azimuthAngle - M_PI_2, tolerance);
}

// Verify max stylus tilt angle.
//
// A stylus lying flat on the glass is altitude 0 to iOS, which must map to the maximum tilt of pi/2
// in the engine. A stylus held perpendicular is altitude pi/2, mapping to engine tilt 0.
- (void)testStylusTiltEndpoints {
  PointerDataCapturingEngine* engine = [[PointerDataCapturingEngine alloc] initWithName:@"foobar"
                                                                                project:nil];
  [engine run];
  FlutterViewController* vc = [[FlutterViewController alloc] initWithEngine:engine
                                                                    nibName:nil
                                                                     bundle:nil];

  id flatTouch = OCMPartialMock([[UITouch alloc] init]);
  [flatTouch setPhase:UITouchPhaseBegan];
  OCMStub([flatTouch altitudeAngle]).andReturn(0.0);
  OCMStub([flatTouch azimuthAngleInView:[OCMArg any]]).andReturn(M_PI_2);

  [vc dispatchTouches:[NSSet setWithObject:flatTouch] pointerPhaseOverride:nullptr event:nil];

  id perpendicularTouch = OCMPartialMock([[UITouch alloc] init]);
  [perpendicularTouch setPhase:UITouchPhaseBegan];
  OCMStub([perpendicularTouch altitudeAngle]).andReturn(M_PI_2);
  OCMStub([perpendicularTouch azimuthAngleInView:[OCMArg any]]).andReturn(0.0);

  [vc dispatchTouches:[NSSet setWithObject:perpendicularTouch]
      pointerPhaseOverride:nullptr
                     event:nil];

  const double tolerance = 1e-6;
  const std::vector<flutter::PointerData>& captured = [engine capturedPointerData];
  XCTAssertEqual(captured.size(), 2u);

  // Flat on the surface: maximum tilt.
  XCTAssertEqualWithAccuracy(captured[0].tilt, M_PI_2, tolerance);
  // Azimuth of pi/2 points along +y, which is orientation 0.
  XCTAssertEqualWithAccuracy(captured[0].orientation, 0.0, tolerance);

  // Perpendicular to the surface: zero tilt.
  XCTAssertEqualWithAccuracy(captured[1].tilt, 0.0, tolerance);
  // Azimuth of 0 points along +x, a quarter turn back from +y.
  XCTAssertEqualWithAccuracy(captured[1].orientation, -M_PI_2, tolerance);
}

- (void)testFlushOngoingTouchesSendsCancelForTrackedDevices {
  PointerDataCapturingEngine* engine = [[PointerDataCapturingEngine alloc] initWithName:@"foobar"
                                                                                project:nil];
  [engine run];
  FlutterViewController* vc = [[FlutterViewController alloc] initWithEngine:engine
                                                                    nibName:nil
                                                                     bundle:nil];

  id touch1 = OCMPartialMock([[UITouch alloc] init]);
  [touch1 setPhase:UITouchPhaseBegan];
  id touch2 = OCMPartialMock([[UITouch alloc] init]);
  [touch2 setPhase:UITouchPhaseBegan];

  [vc dispatchTouches:[NSSet setWithObjects:touch1, touch2, nil]
      pointerPhaseOverride:nullptr
                     event:nil];
  XCTAssertEqual(vc.ongoingTouches.count, 2u);

  [vc flushOngoingTouches];
  XCTAssertEqual(vc.ongoingTouches.count, 0u);

  const std::vector<flutter::PointerData>& captured = [engine capturedPointerData];
  XCTAssertEqual(captured.size(), 4u);

  NSMutableSet<NSNumber*>* cancelledDevices = [NSMutableSet set];
  for (size_t i = 2; i < 4; ++i) {
    XCTAssertEqual(captured[i].change, flutter::PointerData::Change::kCancel);
    XCTAssertEqual(captured[i].kind, flutter::PointerData::DeviceKind::kTouch);
    XCTAssertEqual(captured[i].pressure, 1.0);
    XCTAssertEqual(captured[i].pressure_max, 1.0);
    [cancelledDevices addObject:@(captured[i].device)];
  }
  NSSet<NSNumber*>* expectedDevices =
      [NSSet setWithObjects:@(reinterpret_cast<int64_t>(touch1)),
                            @(reinterpret_cast<int64_t>(touch2)), nil];
  XCTAssertEqualObjects(cancelledDevices, expectedDevices);
}

- (void)testForceTouchesCancelledSetsCancelPhaseAndRemovesOngoingTouch {
  PointerDataCapturingEngine* engine = [[PointerDataCapturingEngine alloc] initWithName:@"foobar"
                                                                                project:nil];
  [engine run];
  FlutterViewController* vc = [[FlutterViewController alloc] initWithEngine:engine
                                                                    nibName:nil
                                                                     bundle:nil];

  id fakeTouch = OCMPartialMock([[UITouch alloc] init]);
  [fakeTouch setPhase:UITouchPhaseBegan];
  [vc dispatchTouches:[NSSet setWithObject:fakeTouch] pointerPhaseOverride:nullptr event:nil];
  XCTAssertEqual(vc.ongoingTouches.count, 1u);

  [vc forceTouchesCancelled:[NSSet setWithObject:fakeTouch]];
  XCTAssertEqual(vc.ongoingTouches.count, 0u);

  const std::vector<flutter::PointerData>& captured = [engine capturedPointerData];
  XCTAssertEqual(captured.size(), 2u);
  XCTAssertEqual(captured[1].change, flutter::PointerData::Change::kCancel);
  XCTAssertEqual(captured[1].device, reinterpret_cast<int64_t>(fakeTouch));
}

- (void)testGestureRecognizerShouldReceiveEventInertiaCancel {
  PointerDataCapturingEngine* engine = [[PointerDataCapturingEngine alloc] initWithName:@"foobar"
                                                                                project:nil];
  [engine run];
  FlutterViewController* vc = [[FlutterViewController alloc] initWithEngine:engine
                                                                    nibName:nil
                                                                     bundle:nil];
  [vc loadViewIfNeeded];

  id mockPan = OCMClassMock([UIPanGestureRecognizer class]);
  OCMStub([mockPan locationInView:[OCMArg any]]).andReturn(CGPointMake(10.0, 20.0));
  vc.continuousScrollingPanGestureRecognizer = mockPan;
  vc.scrollInertiaEventAppKitDeadline = 100.0;

  // Event at or after deadline should not emit inertia cancel.
  UIEvent* lateEvent = OCMClassMock([UIEvent class]);
  OCMStub([lateEvent type]).andReturn(UIEventTypeScroll);
  OCMStub([lateEvent timestamp]).andReturn(150.0);
  XCTAssertTrue([vc gestureRecognizer:mockPan shouldReceiveEvent:lateEvent]);
  XCTAssertEqual([engine capturedPointerData].size(), 0u);
  XCTAssertEqual(vc.scrollInertiaEventAppKitDeadline, 100.0);

  // Event before deadline emits trackpad kScrollInertiaCancel and resets the deadline.
  UIEvent* earlyEvent = OCMClassMock([UIEvent class]);
  OCMStub([earlyEvent type]).andReturn(UIEventTypeScroll);
  OCMStub([earlyEvent timestamp]).andReturn(50.0);
  XCTAssertTrue([vc gestureRecognizer:mockPan shouldReceiveEvent:earlyEvent]);
  XCTAssertEqual(vc.scrollInertiaEventAppKitDeadline, 0.0);

  const std::vector<flutter::PointerData>& captured = [engine capturedPointerData];
  XCTAssertEqual(captured.size(), 1u);
  XCTAssertEqual(captured[0].kind, flutter::PointerData::DeviceKind::kTrackpad);
  XCTAssertEqual(captured[0].signal_kind, flutter::PointerData::SignalKind::kScrollInertiaCancel);
  XCTAssertEqual(captured[0].device, reinterpret_cast<int64_t>(mockPan));
}

- (void)testHoverEventPhases {
  PointerDataCapturingEngine* engine = [[PointerDataCapturingEngine alloc] initWithName:@"foobar"
                                                                                project:nil];
  [engine run];
  FlutterViewController* vc = [[FlutterViewController alloc] initWithEngine:engine
                                                                    nibName:nil
                                                                     bundle:nil];
  id vcMock = OCMPartialMock(vc);
  UIScreen* mockScreen = OCMClassMock([UIScreen class]);
  OCMStub([mockScreen scale]).andReturn(2.0);
  OCMStub([vcMock flutterScreenIfViewLoaded]).andReturn(mockScreen);
  [vc loadViewIfNeeded];
  vc.scrollInertiaEventStartline = DBL_MAX;

  id hoverBegan = OCMClassMock([UIHoverGestureRecognizer class]);
  OCMStub([hoverBegan state]).andReturn(UIGestureRecognizerStateBegan);
  OCMStub([hoverBegan locationInView:[OCMArg any]]).andReturn(CGPointMake(10.0, 20.0));
  vc.hoverGestureRecognizer = hoverBegan;
  [vc hoverEvent:hoverBegan];

  id hoverChanged = OCMClassMock([UIHoverGestureRecognizer class]);
  OCMStub([hoverChanged state]).andReturn(UIGestureRecognizerStateChanged);
  OCMStub([hoverChanged locationInView:[OCMArg any]]).andReturn(CGPointMake(15.0, 25.0));
  vc.hoverGestureRecognizer = hoverChanged;
  [vc hoverEvent:hoverChanged];

  id hoverEnded = OCMClassMock([UIHoverGestureRecognizer class]);
  OCMStub([hoverEnded state]).andReturn(UIGestureRecognizerStateEnded);
  OCMStub([hoverEnded locationInView:[OCMArg any]]).andReturn(CGPointMake(15.0, 25.0));
  vc.hoverGestureRecognizer = hoverEnded;
  [vc hoverEvent:hoverEnded];

  const std::vector<flutter::PointerData>& captured = [engine capturedPointerData];
  XCTAssertEqual(captured.size(), 3u);
  XCTAssertEqual(captured[0].kind, flutter::PointerData::DeviceKind::kMouse);
  XCTAssertEqual(captured[0].change, flutter::PointerData::Change::kAdd);
  XCTAssertEqual(captured[0].physical_x, 20.0);
  XCTAssertEqual(captured[0].physical_y, 40.0);

  XCTAssertEqual(captured[1].kind, flutter::PointerData::DeviceKind::kMouse);
  XCTAssertEqual(captured[1].change, flutter::PointerData::Change::kHover);
  XCTAssertEqual(captured[1].physical_x, 30.0);
  XCTAssertEqual(captured[1].physical_y, 50.0);

  XCTAssertEqual(captured[2].kind, flutter::PointerData::DeviceKind::kMouse);
  XCTAssertEqual(captured[2].change, flutter::PointerData::Change::kRemove);
}

- (void)testHoverEventInertiaCancelWhenStationaryPastStartline {
  PointerDataCapturingEngine* engine = [[PointerDataCapturingEngine alloc] initWithName:@"foobar"
                                                                                project:nil];
  [engine run];
  FlutterViewController* vc = [[FlutterViewController alloc] initWithEngine:engine
                                                                    nibName:nil
                                                                     bundle:nil];
  id vcMock = OCMPartialMock(vc);
  UIScreen* mockScreen = OCMClassMock([UIScreen class]);
  OCMStub([mockScreen scale]).andReturn(2.0);
  OCMStub([vcMock flutterScreenIfViewLoaded]).andReturn(mockScreen);
  [vc loadViewIfNeeded];

  id mockPan = OCMClassMock([UIPanGestureRecognizer class]);
  vc.continuousScrollingPanGestureRecognizer = mockPan;

  id hover = OCMClassMock([UIHoverGestureRecognizer class]);
  OCMStub([hover state]).andReturn(UIGestureRecognizerStateChanged);
  OCMStub([hover locationInView:[OCMArg any]]).andReturn(CGPointMake(10.0, 20.0));
  vc.hoverGestureRecognizer = hover;

  // Prime _mouseState.location without triggering inertia cancel.
  vc.scrollInertiaEventStartline = DBL_MAX;
  [vc hoverEvent:hover];
  XCTAssertEqual([engine capturedPointerData].size(), 1u);

  // Same location with time past startline emits hover + trackpad inertia cancel and resets
  // startline.
  vc.scrollInertiaEventStartline = 0.0;
  [vc hoverEvent:hover];

  XCTAssertEqual(vc.scrollInertiaEventStartline, DBL_MAX);
  const std::vector<flutter::PointerData>& captured = [engine capturedPointerData];
  XCTAssertEqual(captured.size(), 3u);
  XCTAssertEqual(captured[1].kind, flutter::PointerData::DeviceKind::kMouse);
  XCTAssertEqual(captured[1].change, flutter::PointerData::Change::kHover);
  XCTAssertEqual(captured[2].kind, flutter::PointerData::DeviceKind::kTrackpad);
  XCTAssertEqual(captured[2].signal_kind, flutter::PointerData::SignalKind::kScrollInertiaCancel);
  XCTAssertEqual(captured[2].device, reinterpret_cast<int64_t>(mockPan));
}

- (void)testHoverEventDoesNotSendInertiaCancelWhenLocationChanges {
  PointerDataCapturingEngine* engine = [[PointerDataCapturingEngine alloc] initWithName:@"foobar"
                                                                                project:nil];
  [engine run];
  FlutterViewController* vc = [[FlutterViewController alloc] initWithEngine:engine
                                                                    nibName:nil
                                                                     bundle:nil];
  id vcMock = OCMPartialMock(vc);
  UIScreen* mockScreen = OCMClassMock([UIScreen class]);
  OCMStub([mockScreen scale]).andReturn(2.0);
  OCMStub([vcMock flutterScreenIfViewLoaded]).andReturn(mockScreen);
  [vc loadViewIfNeeded];

  id hover1 = OCMClassMock([UIHoverGestureRecognizer class]);
  OCMStub([hover1 state]).andReturn(UIGestureRecognizerStateChanged);
  OCMStub([hover1 locationInView:[OCMArg any]]).andReturn(CGPointMake(10.0, 20.0));
  vc.hoverGestureRecognizer = hover1;
  vc.scrollInertiaEventStartline = DBL_MAX;
  [vc hoverEvent:hover1];

  id hover2 = OCMClassMock([UIHoverGestureRecognizer class]);
  OCMStub([hover2 state]).andReturn(UIGestureRecognizerStateChanged);
  OCMStub([hover2 locationInView:[OCMArg any]]).andReturn(CGPointMake(15.0, 25.0));
  vc.hoverGestureRecognizer = hover2;
  vc.scrollInertiaEventStartline = 0.0;
  [vc hoverEvent:hover2];

  const std::vector<flutter::PointerData>& captured = [engine capturedPointerData];
  XCTAssertEqual(captured.size(), 2u);
  XCTAssertEqual(captured[1].kind, flutter::PointerData::DeviceKind::kMouse);
  XCTAssertEqual(captured[1].change, flutter::PointerData::Change::kHover);
  XCTAssertEqual(vc.scrollInertiaEventStartline, 0.0);
}

- (void)testDiscreteScrollEventDeltasAndScale {
  PointerDataCapturingEngine* engine = [[PointerDataCapturingEngine alloc] initWithName:@"foobar"
                                                                                project:nil];
  [engine run];
  FlutterViewController* vc = [[FlutterViewController alloc] initWithEngine:engine
                                                                    nibName:nil
                                                                     bundle:nil];
  id vcMock = OCMPartialMock(vc);
  UIScreen* mockScreen = OCMClassMock([UIScreen class]);
  OCMStub([mockScreen scale]).andReturn(3.0);
  OCMStub([vcMock flutterScreenIfViewLoaded]).andReturn(mockScreen);

  id pan1 = OCMClassMock([UIPanGestureRecognizer class]);
  OCMStub([pan1 state]).andReturn(UIGestureRecognizerStateChanged);
  OCMStub([pan1 translationInView:[OCMArg any]]).andReturn(CGPointMake(10.0, 20.0));
  [vc discreteScrollEvent:pan1];

  id pan2 = OCMClassMock([UIPanGestureRecognizer class]);
  OCMStub([pan2 state]).andReturn(UIGestureRecognizerStateEnded);
  OCMStub([pan2 translationInView:[OCMArg any]]).andReturn(CGPointMake(15.0, 30.0));
  [vc discreteScrollEvent:pan2];

  // After Ended, last_translation resets to zero.
  id pan3 = OCMClassMock([UIPanGestureRecognizer class]);
  OCMStub([pan3 state]).andReturn(UIGestureRecognizerStateChanged);
  OCMStub([pan3 translationInView:[OCMArg any]]).andReturn(CGPointMake(4.0, -5.0));
  [vc discreteScrollEvent:pan3];

  const std::vector<flutter::PointerData>& captured = [engine capturedPointerData];
  XCTAssertEqual(captured.size(), 3u);

  XCTAssertEqual(captured[0].kind, flutter::PointerData::DeviceKind::kMouse);
  XCTAssertEqual(captured[0].signal_kind, flutter::PointerData::SignalKind::kScroll);
  XCTAssertEqual(captured[0].scroll_delta_x, 30.0);
  XCTAssertEqual(captured[0].scroll_delta_y, -60.0);

  XCTAssertEqual(captured[1].scroll_delta_x, 15.0);
  XCTAssertEqual(captured[1].scroll_delta_y, -30.0);

  XCTAssertEqual(captured[2].scroll_delta_x, 12.0);
  XCTAssertEqual(captured[2].scroll_delta_y, 15.0);
}

- (void)testContinuousScrollEventPanZoomLifecycle {
  PointerDataCapturingEngine* engine = [[PointerDataCapturingEngine alloc] initWithName:@"foobar"
                                                                                project:nil];
  [engine run];
  FlutterViewController* vc = [[FlutterViewController alloc] initWithEngine:engine
                                                                    nibName:nil
                                                                     bundle:nil];
  id vcMock = OCMPartialMock(vc);
  UIScreen* mockScreen = OCMClassMock([UIScreen class]);
  OCMStub([mockScreen scale]).andReturn(2.0);
  OCMStub([vcMock flutterScreenIfViewLoaded]).andReturn(mockScreen);

  id panBegan = OCMClassMock([UIPanGestureRecognizer class]);
  OCMStub([panBegan state]).andReturn(UIGestureRecognizerStateBegan);
  OCMStub([panBegan translationInView:[OCMArg any]]).andReturn(CGPointZero);
  [vc continuousScrollEvent:panBegan];

  id panChanged = OCMClassMock([UIPanGestureRecognizer class]);
  OCMStub([panChanged state]).andReturn(UIGestureRecognizerStateChanged);
  OCMStub([panChanged translationInView:[OCMArg any]]).andReturn(CGPointMake(10.0, -15.0));
  [vc continuousScrollEvent:panChanged];

  id panEnded = OCMClassMock([UIPanGestureRecognizer class]);
  OCMStub([panEnded state]).andReturn(UIGestureRecognizerStateEnded);
  OCMStub([panEnded translationInView:[OCMArg any]]).andReturn(CGPointMake(10.0, -15.0));
  OCMStub([panEnded velocityInView:[OCMArg any]]).andReturn(CGPointMake(100.0, 0.0));
  [vc continuousScrollEvent:panEnded];

  const std::vector<flutter::PointerData>& captured = [engine capturedPointerData];
  XCTAssertEqual(captured.size(), 3u);

  XCTAssertEqual(captured[0].kind, flutter::PointerData::DeviceKind::kTrackpad);
  XCTAssertEqual(captured[0].change, flutter::PointerData::Change::kPanZoomStart);

  XCTAssertEqual(captured[1].kind, flutter::PointerData::DeviceKind::kTrackpad);
  XCTAssertEqual(captured[1].change, flutter::PointerData::Change::kPanZoomUpdate);
  XCTAssertEqual(captured[1].pan_x, 20.0);
  XCTAssertEqual(captured[1].pan_y, -30.0);
  XCTAssertEqual(captured[1].scale, 1.0);

  XCTAssertEqual(captured[2].kind, flutter::PointerData::DeviceKind::kTrackpad);
  XCTAssertEqual(captured[2].change, flutter::PointerData::Change::kPanZoomEnd);
}

- (void)testPinchEventPanZoomLifecycle {
  PointerDataCapturingEngine* engine = [[PointerDataCapturingEngine alloc] initWithName:@"foobar"
                                                                                project:nil];
  [engine run];
  FlutterViewController* vc = [[FlutterViewController alloc] initWithEngine:engine
                                                                    nibName:nil
                                                                     bundle:nil];
  [vc loadViewIfNeeded];
  UIRotationGestureRecognizer* mockRotation = OCMClassMock([UIRotationGestureRecognizer class]);
  OCMStub([mockRotation rotation]).andReturn(0.5);
  vc.rotationGestureRecognizer = mockRotation;

  UIPinchGestureRecognizer* pinchBegan = OCMClassMock([UIPinchGestureRecognizer class]);
  OCMStub([pinchBegan state]).andReturn(UIGestureRecognizerStateBegan);
  [vc pinchEvent:pinchBegan];

  UIPinchGestureRecognizer* pinchChanged = OCMClassMock([UIPinchGestureRecognizer class]);
  OCMStub([pinchChanged state]).andReturn(UIGestureRecognizerStateChanged);
  OCMStub([pinchChanged scale]).andReturn(2.5);
  [vc pinchEvent:pinchChanged];

  UIPinchGestureRecognizer* pinchEnded = OCMClassMock([UIPinchGestureRecognizer class]);
  OCMStub([pinchEnded state]).andReturn(UIGestureRecognizerStateEnded);
  [vc pinchEvent:pinchEnded];

  const std::vector<flutter::PointerData>& captured = [engine capturedPointerData];
  XCTAssertEqual(captured.size(), 3u);

  XCTAssertEqual(captured[0].kind, flutter::PointerData::DeviceKind::kTrackpad);
  XCTAssertEqual(captured[0].change, flutter::PointerData::Change::kPanZoomStart);

  XCTAssertEqual(captured[1].kind, flutter::PointerData::DeviceKind::kTrackpad);
  XCTAssertEqual(captured[1].change, flutter::PointerData::Change::kPanZoomUpdate);
  XCTAssertEqual(captured[1].scale, 2.5);
  XCTAssertEqual(captured[1].rotation, 0.5);

  XCTAssertEqual(captured[2].kind, flutter::PointerData::DeviceKind::kTrackpad);
  XCTAssertEqual(captured[2].change, flutter::PointerData::Change::kPanZoomEnd);
}

- (void)testFakeEventTimeStamp {
  FlutterViewController* vc = [[FlutterViewController alloc] initWithEngine:self.mockEngine
                                                                    nibName:nil
                                                                     bundle:nil];
  XCTAssertNotNil(vc);

  FlutterIOSPointerEvent pointer_event = [vc generatePointerEventForFake];
  int64_t current_micros = [[NSProcessInfo processInfo] systemUptime] * 1000 * 1000;
  int64_t interval_micros = current_micros - static_cast<int64_t>(pointer_event.base.timestamp);
  const int64_t tolerance_millis = 2;
  XCTAssertTrue(interval_micros / 1000 < tolerance_millis,
                @"FlutterPointerEvent.timestamp should be equal to NSProcessInfo.systemUptime");
}

- (void)testSplashScreenViewCanSetNil {
  FlutterViewController* flutterViewController =
      [[FlutterViewController alloc] initWithProject:nil nibName:nil bundle:nil];
  [flutterViewController setSplashScreenView:nil];
}

- (void)testLifeCycleNotificationApplicationBecameActive {
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  [engine runWithEntrypoint:nil];
  FlutterViewController* flutterViewController =
      [[FlutterViewController alloc] initWithEngine:engine nibName:nil bundle:nil];
  NSNotification* sceneNotification =
      [NSNotification notificationWithName:UISceneDidActivateNotification object:nil userInfo:nil];
  NSNotification* applicationNotification =
      [NSNotification notificationWithName:UIApplicationDidBecomeActiveNotification
                                    object:nil
                                  userInfo:nil];
  id mockVC = OCMPartialMock(flutterViewController);
  [NSNotificationCenter.defaultCenter postNotification:sceneNotification];
  [NSNotificationCenter.defaultCenter postNotification:applicationNotification];
  OCMReject([mockVC sceneBecameActive:[OCMArg any]]);
  OCMVerify([mockVC applicationBecameActive:[OCMArg any]]);
  XCTAssertFalse(
      flutterViewController.keyboardInsetManager.isKeyboardInOrTransitioningFromBackground);
  XCTestExpectation* timeoutApplicationLifeCycle =
      [self expectationWithDescription:@"timeoutApplicationLifeCycle"];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), ^{
                   [timeoutApplicationLifeCycle fulfill];
                   OCMVerify([mockVC goToApplicationLifecycle:@"AppLifecycleState.resumed"]);
                   [flutterViewController deregisterNotifications];
                 });
  [self waitForExpectationsWithTimeout:5.0 handler:nil];
}

- (void)testLifeCycleNotificationSceneBecameActive {
  id mockBundle = OCMPartialMock([NSBundle mainBundle]);
  OCMStub([mockBundle objectForInfoDictionaryKey:@"NSExtension"]).andReturn(@{
    @"NSExtensionPointIdentifier" : @"com.apple.share-services"
  });
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  [engine runWithEntrypoint:nil];
  FlutterViewController* flutterViewController =
      [[FlutterViewController alloc] initWithEngine:engine nibName:nil bundle:nil];
  NSNotification* sceneNotification =
      [NSNotification notificationWithName:UISceneDidActivateNotification object:nil userInfo:nil];
  NSNotification* applicationNotification =
      [NSNotification notificationWithName:UIApplicationDidBecomeActiveNotification
                                    object:nil
                                  userInfo:nil];
  id mockVC = OCMPartialMock(flutterViewController);
  [NSNotificationCenter.defaultCenter postNotification:sceneNotification];
  [NSNotificationCenter.defaultCenter postNotification:applicationNotification];
  OCMVerify([mockVC sceneBecameActive:[OCMArg any]]);
  OCMReject([mockVC applicationBecameActive:[OCMArg any]]);
  XCTAssertFalse(
      flutterViewController.keyboardInsetManager.isKeyboardInOrTransitioningFromBackground);
  XCTestExpectation* timeoutApplicationLifeCycle =
      [self expectationWithDescription:@"timeoutApplicationLifeCycle"];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), ^{
                   [timeoutApplicationLifeCycle fulfill];
                   OCMVerify([mockVC goToApplicationLifecycle:@"AppLifecycleState.resumed"]);
                   [flutterViewController deregisterNotifications];
                 });
  [self waitForExpectationsWithTimeout:5.0 handler:nil];
  [mockBundle stopMocking];
}

// Verifies the surface is created when the application becomes active after the first layout
// pass has already run. UIKit lays out the view while the application is still inactive during a
// cold start, we create the surface during activation.
- (void)testSurfaceCreatedWhenApplicationBecomesActiveAfterLayoutWhileInactive {
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  [engine runWithEntrypoint:nil];
  FlutterViewController* flutterViewController =
      [[FlutterViewController alloc] initWithEngine:engine nibName:nil bundle:nil];

  // The window must be attached to the connected scene to have a screen, without which the
  // viewport metrics stay empty and the surface is never updated.
  UIWindowScene* windowScene =
      (UIWindowScene*)UIApplication.sharedApplication.connectedScenes.anyObject;
  XCTAssertNotNil(windowScene, @"The host app must have a connected scene for test");
  UIWindow* window = [[UIWindow alloc] initWithWindowScene:windowScene];
  [window addSubview:flutterViewController.view];
  flutterViewController.view.bounds = CGRectMake(0, 0, 100, 100);

  __block UIApplicationState applicationState = UIApplicationStateInactive;
  id mockApplication = OCMClassMock([UIApplication class]);
  OCMStub([mockApplication sharedApplication]).andReturn(mockApplication);
  OCMStub([mockApplication applicationState]).andDo(^(NSInvocation* invocation) {
    [invocation setReturnValue:&applicationState];
  });
  id mockVC = OCMPartialMock(flutterViewController);

  // Verify the surface exists once the application is active, whichever callback creates it.
  [flutterViewController viewDidLayoutSubviews];
  applicationState = UIApplicationStateActive;
  [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationDidBecomeActiveNotification
                                                    object:nil];
  OCMVerify([mockVC surfaceUpdated:YES]);

  [NSObject cancelPreviousPerformRequestsWithTarget:flutterViewController];
  [flutterViewController deregisterNotifications];
  [mockApplication stopMocking];
}

// Verifies a layout pass while the application is backgrounded does not create the surface.
// Surface creation accesses the GPU, which can terminate backgrounded processes.
- (void)testSurfaceNotCreatedWhenLayoutRunsWhileApplicationStateIsBackground {
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  [engine runWithEntrypoint:nil];
  FlutterViewController* flutterViewController =
      [[FlutterViewController alloc] initWithEngine:engine nibName:nil bundle:nil];

  // The window must be attached to the connected scene to have a screen, without which the
  // viewport metrics stay empty and the surface is never updated.
  UIWindowScene* windowScene =
      (UIWindowScene*)UIApplication.sharedApplication.connectedScenes.anyObject;
  XCTAssertNotNil(windowScene, @"The host app must have a connected scene for test");
  UIWindow* window = [[UIWindow alloc] initWithWindowScene:windowScene];
  [window addSubview:flutterViewController.view];
  flutterViewController.view.bounds = CGRectMake(0, 0, 100, 100);

  id mockApplication = OCMClassMock([UIApplication class]);
  OCMStub([mockApplication sharedApplication]).andReturn(mockApplication);
  OCMStub([mockApplication applicationState]).andReturn(UIApplicationStateBackground);
  id mockVC = OCMPartialMock(flutterViewController);

  [flutterViewController viewDidLayoutSubviews];
  OCMVerify(never(), [mockVC surfaceUpdated:YES]);

  [flutterViewController deregisterNotifications];
  [mockApplication stopMocking];
}

// Verifies rendering resumes when the application returns to the foreground. UIApplication
// has state UIApplicationStateBackground while UIApplicationWillEnterForegroundNotification is
// being delivered.
- (void)testSurfaceCreatedOnWillEnterForegroundWhileApplicationStateIsBackground {
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  [engine runWithEntrypoint:nil];
  FlutterViewController* flutterViewController =
      [[FlutterViewController alloc] initWithEngine:engine nibName:nil bundle:nil];

  // The window must be attached to the connected scene to have a screen, without which the
  // viewport metrics stay empty and the surface is never updated.
  UIWindowScene* windowScene =
      (UIWindowScene*)UIApplication.sharedApplication.connectedScenes.anyObject;
  XCTAssertNotNil(windowScene, @"The host app must have a connected scene for test");
  UIWindow* window = [[UIWindow alloc] initWithWindowScene:windowScene];
  [window addSubview:flutterViewController.view];
  flutterViewController.view.bounds = CGRectMake(0, 0, 100, 100);

  __block UIApplicationState applicationState = UIApplicationStateActive;
  id mockApplication = OCMClassMock([UIApplication class]);
  OCMStub([mockApplication sharedApplication]).andReturn(mockApplication);
  OCMStub([mockApplication applicationState]).andDo(^(NSInvocation* invocation) {
    [invocation setReturnValue:&applicationState];
  });
  id mockVC = OCMPartialMock(flutterViewController);

  // Lay out while active so the viewport metrics are known and the surface is created.
  [flutterViewController viewDidLayoutSubviews];
  OCMVerify(times(1), [mockVC surfaceUpdated:YES]);

  // Verify backgrounding tears down the surface.
  applicationState = UIApplicationStateBackground;
  [NSNotificationCenter.defaultCenter
      postNotificationName:UIApplicationDidEnterBackgroundNotification
                    object:nil];
  OCMVerify([mockVC surfaceUpdated:NO]);

  // Verify foregrounding recreates it while the application is still reporting backgrounded state.
  [NSNotificationCenter.defaultCenter
      postNotificationName:UIApplicationWillEnterForegroundNotification
                    object:nil];
  OCMVerify(times(2), [mockVC surfaceUpdated:YES]);

  [NSObject cancelPreviousPerformRequestsWithTarget:flutterViewController];
  [flutterViewController deregisterNotifications];
  [mockApplication stopMocking];
}

- (void)testLifeCycleNotificationApplicationWillResignActive {
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  [engine runWithEntrypoint:nil];
  FlutterViewController* flutterViewController =
      [[FlutterViewController alloc] initWithEngine:engine nibName:nil bundle:nil];
  NSNotification* sceneNotification =
      [NSNotification notificationWithName:UISceneWillDeactivateNotification
                                    object:nil
                                  userInfo:nil];
  NSNotification* applicationNotification =
      [NSNotification notificationWithName:UIApplicationWillResignActiveNotification
                                    object:nil
                                  userInfo:nil];
  id mockVC = OCMPartialMock(flutterViewController);
  [NSNotificationCenter.defaultCenter postNotification:sceneNotification];
  [NSNotificationCenter.defaultCenter postNotification:applicationNotification];
  OCMReject([mockVC sceneWillResignActive:[OCMArg any]]);
  OCMVerify([mockVC applicationWillResignActive:[OCMArg any]]);
  OCMVerify([mockVC goToApplicationLifecycle:@"AppLifecycleState.inactive"]);
  [flutterViewController deregisterNotifications];
}

- (void)testLifeCycleNotificationSceneWillResignActive {
  id mockBundle = OCMPartialMock([NSBundle mainBundle]);
  OCMStub([mockBundle objectForInfoDictionaryKey:@"NSExtension"]).andReturn(@{
    @"NSExtensionPointIdentifier" : @"com.apple.share-services"
  });
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  [engine runWithEntrypoint:nil];
  FlutterViewController* flutterViewController =
      [[FlutterViewController alloc] initWithEngine:engine nibName:nil bundle:nil];
  NSNotification* sceneNotification =
      [NSNotification notificationWithName:UISceneWillDeactivateNotification
                                    object:nil
                                  userInfo:nil];
  NSNotification* applicationNotification =
      [NSNotification notificationWithName:UIApplicationWillResignActiveNotification
                                    object:nil
                                  userInfo:nil];
  id mockVC = OCMPartialMock(flutterViewController);
  [NSNotificationCenter.defaultCenter postNotification:sceneNotification];
  [NSNotificationCenter.defaultCenter postNotification:applicationNotification];
  OCMVerify([mockVC sceneWillResignActive:[OCMArg any]]);
  OCMReject([mockVC applicationWillResignActive:[OCMArg any]]);
  OCMVerify([mockVC goToApplicationLifecycle:@"AppLifecycleState.inactive"]);
  [flutterViewController deregisterNotifications];
  [mockBundle stopMocking];
}

- (void)testLifeCycleNotificationApplicationWillTerminate {
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  [engine runWithEntrypoint:nil];
  FlutterViewController* flutterViewController =
      [[FlutterViewController alloc] initWithEngine:engine nibName:nil bundle:nil];
  NSNotification* sceneNotification =
      [NSNotification notificationWithName:UISceneDidDisconnectNotification
                                    object:nil
                                  userInfo:nil];
  NSNotification* applicationNotification =
      [NSNotification notificationWithName:UIApplicationWillTerminateNotification
                                    object:nil
                                  userInfo:nil];
  id mockVC = OCMPartialMock(flutterViewController);
  id mockEngine = OCMPartialMock(engine);
  OCMStub([mockVC engine]).andReturn(mockEngine);
  [NSNotificationCenter.defaultCenter postNotification:sceneNotification];
  [NSNotificationCenter.defaultCenter postNotification:applicationNotification];
  OCMReject([mockVC sceneWillDisconnect:[OCMArg any]]);
  OCMVerify([mockVC applicationWillTerminate:[OCMArg any]]);
  OCMVerify([mockVC goToApplicationLifecycle:@"AppLifecycleState.detached"]);
  OCMVerify([mockEngine destroyContext]);
  [flutterViewController deregisterNotifications];
}

- (void)testLifeCycleNotificationSceneWillTerminate {
  id mockBundle = OCMPartialMock([NSBundle mainBundle]);
  OCMStub([mockBundle objectForInfoDictionaryKey:@"NSExtension"]).andReturn(@{
    @"NSExtensionPointIdentifier" : @"com.apple.share-services"
  });
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  [engine runWithEntrypoint:nil];
  FlutterViewController* flutterViewController =
      [[FlutterViewController alloc] initWithEngine:engine nibName:nil bundle:nil];
  NSNotification* sceneNotification =
      [NSNotification notificationWithName:UISceneDidDisconnectNotification
                                    object:nil
                                  userInfo:nil];
  NSNotification* applicationNotification =
      [NSNotification notificationWithName:UIApplicationWillTerminateNotification
                                    object:nil
                                  userInfo:nil];
  id mockVC = OCMPartialMock(flutterViewController);
  id mockEngine = OCMPartialMock(engine);
  OCMStub([mockVC engine]).andReturn(mockEngine);
  [NSNotificationCenter.defaultCenter postNotification:sceneNotification];
  [NSNotificationCenter.defaultCenter postNotification:applicationNotification];
  OCMVerify([mockVC sceneWillDisconnect:[OCMArg any]]);
  OCMReject([mockVC applicationWillTerminate:[OCMArg any]]);
  OCMVerify([mockVC goToApplicationLifecycle:@"AppLifecycleState.detached"]);
  OCMVerify([mockEngine destroyContext]);
  [flutterViewController deregisterNotifications];
  [mockBundle stopMocking];
}

- (void)testLifeCycleNotificationApplicationDidEnterBackground {
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  [engine runWithEntrypoint:nil];
  FlutterViewController* flutterViewController =
      [[FlutterViewController alloc] initWithEngine:engine nibName:nil bundle:nil];
  NSNotification* sceneNotification =
      [NSNotification notificationWithName:UISceneDidEnterBackgroundNotification
                                    object:nil
                                  userInfo:nil];
  NSNotification* applicationNotification =
      [NSNotification notificationWithName:UIApplicationDidEnterBackgroundNotification
                                    object:nil
                                  userInfo:nil];
  id mockVC = OCMPartialMock(flutterViewController);
  [NSNotificationCenter.defaultCenter postNotification:sceneNotification];
  [NSNotificationCenter.defaultCenter postNotification:applicationNotification];
  OCMReject([mockVC sceneDidEnterBackground:[OCMArg any]]);
  OCMVerify([mockVC applicationDidEnterBackground:[OCMArg any]]);
  XCTAssertTrue(
      flutterViewController.keyboardInsetManager.isKeyboardInOrTransitioningFromBackground);
  OCMVerify([mockVC surfaceUpdated:NO]);
  OCMVerify([mockVC goToApplicationLifecycle:@"AppLifecycleState.paused"]);
  [flutterViewController deregisterNotifications];
}

- (void)testLifeCycleNotificationSceneDidEnterBackground {
  id mockBundle = OCMPartialMock([NSBundle mainBundle]);
  OCMStub([mockBundle objectForInfoDictionaryKey:@"NSExtension"]).andReturn(@{
    @"NSExtensionPointIdentifier" : @"com.apple.share-services"
  });
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  [engine runWithEntrypoint:nil];
  FlutterViewController* flutterViewController =
      [[FlutterViewController alloc] initWithEngine:engine nibName:nil bundle:nil];
  NSNotification* sceneNotification =
      [NSNotification notificationWithName:UISceneDidEnterBackgroundNotification
                                    object:nil
                                  userInfo:nil];
  NSNotification* applicationNotification =
      [NSNotification notificationWithName:UIApplicationDidEnterBackgroundNotification
                                    object:nil
                                  userInfo:nil];
  id mockVC = OCMPartialMock(flutterViewController);
  [NSNotificationCenter.defaultCenter postNotification:sceneNotification];
  [NSNotificationCenter.defaultCenter postNotification:applicationNotification];
  OCMVerify([mockVC sceneDidEnterBackground:[OCMArg any]]);
  OCMReject([mockVC applicationDidEnterBackground:[OCMArg any]]);
  XCTAssertTrue(
      flutterViewController.keyboardInsetManager.isKeyboardInOrTransitioningFromBackground);
  OCMVerify([mockVC surfaceUpdated:NO]);
  OCMVerify([mockVC goToApplicationLifecycle:@"AppLifecycleState.paused"]);
  [flutterViewController deregisterNotifications];
  [mockBundle stopMocking];
}

/**
 * Verifies that scene lifecycle notifications (specifically UISceneDidEnterBackgroundNotification)
 * originating from a different scene (e.g. out-of-process system keyboard scene on iOS 27 Beta)
 * are ignored, while notifications for the matching scene hosting the view controller are
 * processed.
 *
 * Prevents regressions where global scene notifications trigger pausing the app's rendering.
 * See: https://github.com/flutter/flutter/issues/187844
 */
- (void)
    testLifeCycleNotificationSceneDidEnterBackgroundIgnoresOtherScenes API_AVAILABLE(ios(13.0)) {
  id mockBundle = OCMPartialMock([NSBundle mainBundle]);
  OCMStub([mockBundle objectForInfoDictionaryKey:@"NSExtension"]).andReturn(@{
    @"NSExtensionPointIdentifier" : @"com.apple.share-services"
  });
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  [engine runWithEntrypoint:nil];
  FlutterViewController* flutterViewController =
      [[FlutterViewController alloc] initWithEngine:engine nibName:nil bundle:nil];
  id mockVC = OCMPartialMock(flutterViewController);

  // Mock the active window scene that hosts the FlutterViewController.
  id flutterWindowScene = OCMClassMock([UIWindowScene class]);
  OCMStub([mockVC flutterWindowSceneIfViewLoaded]).andReturn(flutterWindowScene);

  // Create an auxiliary scene (e.g. the system keyboard) unrelated to the Flutter window.
  id auxiliaryScene = OCMClassMock([UIWindowScene class]);

  // Post a notification from the auxiliary (non-Flutter) scene and ensure it is ignored.
  // It should not trigger surface update removal or affect keyboard transitioning state.
  NSNotification* auxiliarySceneNotification =
      [NSNotification notificationWithName:UISceneDidEnterBackgroundNotification
                                    object:auxiliaryScene
                                  userInfo:nil];
  [NSNotificationCenter.defaultCenter postNotification:auxiliarySceneNotification];
  OCMVerify(never(), [mockVC surfaceUpdated:[OCMArg any]]);
  OCMVerify(never(), [mockVC goToApplicationLifecycle:@"AppLifecycleState.paused"]);
  XCTAssertFalse(
      flutterViewController.keyboardInsetManager.isKeyboardInOrTransitioningFromBackground);

  // Post a notification from the Flutter scene and assert it is processed.
  // It should trigger surface update removal and transition lifecycle state to paused.
  NSNotification* flutterSceneNotification =
      [NSNotification notificationWithName:UISceneDidEnterBackgroundNotification
                                    object:flutterWindowScene
                                  userInfo:nil];
  [NSNotificationCenter.defaultCenter postNotification:flutterSceneNotification];
  OCMVerify([mockVC surfaceUpdated:NO]);
  OCMVerify([mockVC goToApplicationLifecycle:@"AppLifecycleState.paused"]);
  XCTAssertTrue(
      flutterViewController.keyboardInsetManager.isKeyboardInOrTransitioningFromBackground);

  [flutterViewController deregisterNotifications];
  [mockBundle stopMocking];
}

- (void)testLifeCycleNotificationApplicationWillEnterForeground {
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  [engine runWithEntrypoint:nil];
  FlutterViewController* flutterViewController =
      [[FlutterViewController alloc] initWithEngine:engine nibName:nil bundle:nil];
  // The window must be attached to the connected scene to have a screen, without which the
  // viewport metrics stay empty and the surface is never updated.
  UIWindowScene* windowScene =
      (UIWindowScene*)UIApplication.sharedApplication.connectedScenes.anyObject;
  XCTAssertNotNil(windowScene, @"The host app must have a connected scene for test");
  UIWindow* window = [[UIWindow alloc] initWithWindowScene:windowScene];
  [window addSubview:flutterViewController.view];
  flutterViewController.view.bounds = CGRectMake(0, 0, 100, 100);
  [flutterViewController viewDidLayoutSubviews];
  NSNotification* sceneNotification =
      [NSNotification notificationWithName:UISceneWillEnterForegroundNotification
                                    object:nil
                                  userInfo:nil];
  NSNotification* applicationNotification =
      [NSNotification notificationWithName:UIApplicationWillEnterForegroundNotification
                                    object:nil
                                  userInfo:nil];
  id mockVC = OCMPartialMock(flutterViewController);
  [NSNotificationCenter.defaultCenter postNotification:sceneNotification];
  [NSNotificationCenter.defaultCenter postNotification:applicationNotification];
  OCMReject([mockVC sceneWillEnterForeground:[OCMArg any]]);
  OCMVerify([mockVC applicationWillEnterForeground:[OCMArg any]]);
  OCMVerify([mockVC surfaceUpdated:YES]);
  OCMVerify([mockVC goToApplicationLifecycle:@"AppLifecycleState.inactive"]);
  [flutterViewController deregisterNotifications];
}

- (void)testLifeCycleNotificationSceneWillEnterForeground {
  id mockBundle = OCMPartialMock([NSBundle mainBundle]);
  OCMStub([mockBundle objectForInfoDictionaryKey:@"NSExtension"]).andReturn(@{
    @"NSExtensionPointIdentifier" : @"com.apple.share-services"
  });
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  [engine runWithEntrypoint:nil];
  FlutterViewController* flutterViewController =
      [[FlutterViewController alloc] initWithEngine:engine nibName:nil bundle:nil];
  // The window must be attached to the connected scene to have a screen, without which the
  // viewport metrics stay empty and the surface is never updated.
  UIWindowScene* windowScene =
      (UIWindowScene*)UIApplication.sharedApplication.connectedScenes.anyObject;
  XCTAssertNotNil(windowScene, @"The host app must have a connected scene for test");
  UIWindow* window = [[UIWindow alloc] initWithWindowScene:windowScene];
  [window addSubview:flutterViewController.view];
  flutterViewController.view.bounds = CGRectMake(0, 0, 100, 100);
  [flutterViewController viewDidLayoutSubviews];
  NSNotification* sceneNotification =
      [NSNotification notificationWithName:UISceneWillEnterForegroundNotification
                                    object:nil
                                  userInfo:nil];
  NSNotification* applicationNotification =
      [NSNotification notificationWithName:UIApplicationWillEnterForegroundNotification
                                    object:nil
                                  userInfo:nil];
  id mockVC = OCMPartialMock(flutterViewController);
  [NSNotificationCenter.defaultCenter postNotification:sceneNotification];
  [NSNotificationCenter.defaultCenter postNotification:applicationNotification];
  OCMVerify([mockVC sceneWillEnterForeground:[OCMArg any]]);
  OCMReject([mockVC applicationWillEnterForeground:[OCMArg any]]);
  OCMVerify([mockVC surfaceUpdated:YES]);
  OCMVerify([mockVC goToApplicationLifecycle:@"AppLifecycleState.inactive"]);
  [flutterViewController deregisterNotifications];
  [mockBundle stopMocking];
}

- (void)testLifeCycleNotificationCancelledInvalidResumed {
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  [engine runWithEntrypoint:nil];
  FlutterViewController* flutterViewController =
      [[FlutterViewController alloc] initWithEngine:engine nibName:nil bundle:nil];
  NSNotification* applicationDidBecomeActiveNotification =
      [NSNotification notificationWithName:UIApplicationDidBecomeActiveNotification
                                    object:nil
                                  userInfo:nil];
  NSNotification* applicationWillResignActiveNotification =
      [NSNotification notificationWithName:UIApplicationWillResignActiveNotification
                                    object:nil
                                  userInfo:nil];
  id mockVC = OCMPartialMock(flutterViewController);
  [NSNotificationCenter.defaultCenter postNotification:applicationDidBecomeActiveNotification];
  [NSNotificationCenter.defaultCenter postNotification:applicationWillResignActiveNotification];
  OCMVerify([mockVC goToApplicationLifecycle:@"AppLifecycleState.inactive"]);

  XCTestExpectation* timeoutApplicationLifeCycle =
      [self expectationWithDescription:@"timeoutApplicationLifeCycle"];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), ^{
                   OCMReject([mockVC goToApplicationLifecycle:@"AppLifecycleState.resumed"]);
                   [timeoutApplicationLifeCycle fulfill];
                   [flutterViewController deregisterNotifications];
                 });
  [self waitForExpectationsWithTimeout:5.0 handler:nil];
}

- (void)testSetupKeyboardAnimationVsyncClientWillCreateNewVsyncClientForFlutterViewController {
  id bundleMock = OCMPartialMock([NSBundle mainBundle]);
  OCMStub([bundleMock objectForInfoDictionaryKey:@"CADisableMinimumFrameDurationOnPhone"])
      .andReturn(@YES);
  id mockDisplayLinkManager = OCMPartialMock([FlutterDisplayLinkManager shared]);
  [self addTeardownBlock:^{
    [mockDisplayLinkManager stopMocking];
  }];
  double maxFrameRate = 120;
  (void)[[[mockDisplayLinkManager stub] andReturnValue:@(maxFrameRate)] displayRefreshRate];
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  [engine runWithEntrypoint:nil];
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:engine
                                                                                nibName:nil
                                                                                 bundle:nil];
  FlutterKeyboardAnimationCallback callback = ^(NSTimeInterval targetTime) {
  };
  [viewController.keyboardInsetManager setUpKeyboardAnimationVsyncClient:callback];
  XCTAssertNotNil(viewController.keyboardInsetManager.keyboardAnimationVSyncClient);
  CADisplayLink* link =
      viewController.keyboardInsetManager.keyboardAnimationVSyncClient.displayLink;
  XCTAssertNotNil(link);
  CADisplayLink* linkMock = OCMPartialMock(link);
  if (@available(iOS 15.0, *)) {
    CAFrameRateRange range = CAFrameRateRangeMake(maxFrameRate / 2, maxFrameRate, maxFrameRate);
    NSValue* rangeValue = [NSValue valueWithBytes:&range objCType:@encode(CAFrameRateRange)];
    [[[(id)linkMock stub] andReturnValue:rangeValue] preferredFrameRateRange];

    XCTAssertEqual(linkMock.preferredFrameRateRange.maximum, maxFrameRate);
    XCTAssertEqual(linkMock.preferredFrameRateRange.preferred, maxFrameRate);
    XCTAssertEqual(linkMock.preferredFrameRateRange.minimum, maxFrameRate / 2);
  } else {
    [[[(id)linkMock stub] andReturnValue:@(maxFrameRate)] preferredFramesPerSecond];
    XCTAssertEqual(linkMock.preferredFramesPerSecond, maxFrameRate);
  }
}

- (void)testFlutterViewControllerStartKeyboardAnimationWillCreateVsyncClientCorrectly {
  id mockDisplayLink = OCMClassMock([CADisplayLink class]);
  OCMStub(ClassMethod([mockDisplayLink displayLinkWithTarget:[OCMArg any]
                                                    selector:sel_registerName("onDisplayLink:")]))
      .andReturn(mockDisplayLink);

  TestKeyboardInsetDelegate* delegate = [[TestKeyboardInsetDelegate alloc] init];
  delegate.isViewLoaded = YES;
  FlutterEnginePartialMock* engine = [[FlutterEnginePartialMock alloc] init];
  delegate.mockEngine = engine;

  FlutterKeyboardInsetManager* manager =
      [[FlutterKeyboardInsetManager alloc] initWithDelegate:delegate
                                         displayLinkManager:FlutterDisplayLinkManager.shared];
  manager.targetViewInsetBottom = 100;
  [manager startKeyBoardAnimation:0.25];

  XCTAssertNotNil(manager.keyboardAnimationVSyncClient);
  fml::MessageLoop::GetCurrent().RunExpiredTasksNow();
  [manager invalidate];
  [mockDisplayLink stopMocking];
}

- (void)
    testSetupKeyboardAnimationVsyncClientWillNotCreateNewVsyncClientWhenKeyboardAnimationCallbackIsNil {
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  [engine runWithEntrypoint:nil];
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:engine
                                                                                nibName:nil
                                                                                 bundle:nil];
  [viewController.keyboardInsetManager setUpKeyboardAnimationVsyncClient:nil];
  XCTAssertNil(viewController.keyboardInsetManager.keyboardAnimationVSyncClient);
}

- (void)testSupportsShowingSystemContextMenuForIOS16AndAbove {
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  [engine runWithEntrypoint:nil];
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:engine
                                                                                nibName:nil
                                                                                 bundle:nil];
  BOOL supportsShowingSystemContextMenu = [viewController supportsShowingSystemContextMenu];
  if (@available(iOS 16.0, *)) {
    XCTAssertTrue(supportsShowingSystemContextMenu);
  } else {
    XCTAssertFalse(supportsShowingSystemContextMenu);
  }
}

- (void)testStatePropertiesWhenApplicationStateIsActive {
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  [engine runWithEntrypoint:nil];
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:engine
                                                                                nibName:nil
                                                                                 bundle:nil];
  id mockApplication = OCMClassMock([UIApplication class]);
  OCMStub([mockApplication applicationState]).andReturn(UIApplicationStateActive);
  OCMStub([mockApplication sharedApplication]).andReturn(mockApplication);
  XCTAssertTrue(viewController.stateIsActive);
  XCTAssertTrue(viewController.stateIsForeground);
  XCTAssertFalse(viewController.stateIsBackground);
}

- (void)testStatePropertiesWhenApplicationStateIsBackground {
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  [engine runWithEntrypoint:nil];
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:engine
                                                                                nibName:nil
                                                                                 bundle:nil];
  id mockApplication = OCMClassMock([UIApplication class]);
  OCMStub([mockApplication applicationState]).andReturn(UIApplicationStateBackground);
  OCMStub([mockApplication sharedApplication]).andReturn(mockApplication);
  XCTAssertFalse(viewController.stateIsActive);
  XCTAssertFalse(viewController.stateIsForeground);
  XCTAssertTrue(viewController.stateIsBackground);
}

- (void)testStatePropertiesWhenApplicationStateIsInactive {
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  [engine runWithEntrypoint:nil];
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:engine
                                                                                nibName:nil
                                                                                 bundle:nil];
  id mockApplication = OCMClassMock([UIApplication class]);
  OCMStub([mockApplication applicationState]).andReturn(UIApplicationStateInactive);
  OCMStub([mockApplication sharedApplication]).andReturn(mockApplication);
  XCTAssertFalse(viewController.stateIsActive);
  XCTAssertTrue(viewController.stateIsForeground);
  XCTAssertFalse(viewController.stateIsBackground);
}

- (void)testStatePropertiesWhenSceneStateIsActive {
  id mockBundle = OCMPartialMock([NSBundle mainBundle]);
  OCMStub([mockBundle objectForInfoDictionaryKey:@"NSExtension"]).andReturn(@{
    @"NSExtensionPointIdentifier" : @"com.apple.share-services"
  });
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  [engine runWithEntrypoint:nil];
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:engine
                                                                                nibName:nil
                                                                                 bundle:nil];
  id mockVC = OCMPartialMock(viewController);
  OCMStub([mockVC activationState]).andReturn(UISceneActivationStateForegroundActive);
  XCTAssertTrue(viewController.stateIsActive);
  XCTAssertTrue(viewController.stateIsForeground);
  XCTAssertFalse(viewController.stateIsBackground);

  [mockBundle stopMocking];
  [mockVC stopMocking];
}

- (void)testStatePropertiesWhenSceneStateIsBackground {
  id mockBundle = OCMPartialMock([NSBundle mainBundle]);
  OCMStub([mockBundle objectForInfoDictionaryKey:@"NSExtension"]).andReturn(@{
    @"NSExtensionPointIdentifier" : @"com.apple.share-services"
  });
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  [engine runWithEntrypoint:nil];
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:engine
                                                                                nibName:nil
                                                                                 bundle:nil];
  id mockVC = OCMPartialMock(viewController);
  OCMStub([mockVC activationState]).andReturn(UISceneActivationStateBackground);
  XCTAssertFalse(viewController.stateIsActive);
  XCTAssertFalse(viewController.stateIsForeground);
  XCTAssertTrue(viewController.stateIsBackground);

  [mockBundle stopMocking];
  [mockVC stopMocking];
}

- (void)testStatePropertiesWhenSceneStateIsInactive {
  id mockBundle = OCMPartialMock([NSBundle mainBundle]);
  OCMStub([mockBundle objectForInfoDictionaryKey:@"NSExtension"]).andReturn(@{
    @"NSExtensionPointIdentifier" : @"com.apple.share-services"
  });
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  [engine runWithEntrypoint:nil];
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:engine
                                                                                nibName:nil
                                                                                 bundle:nil];
  id mockVC = OCMPartialMock(viewController);
  OCMStub([mockVC activationState]).andReturn(UISceneActivationStateForegroundInactive);
  XCTAssertFalse(viewController.stateIsActive);
  XCTAssertTrue(viewController.stateIsForeground);
  XCTAssertFalse(viewController.stateIsBackground);

  [mockBundle stopMocking];
  [mockVC stopMocking];
}

- (void)testStatePropertiesWhenSceneStateIsUnattached {
  id mockBundle = OCMPartialMock([NSBundle mainBundle]);
  OCMStub([mockBundle objectForInfoDictionaryKey:@"NSExtension"]).andReturn(@{
    @"NSExtensionPointIdentifier" : @"com.apple.share-services"
  });
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  [engine runWithEntrypoint:nil];
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:engine
                                                                                nibName:nil
                                                                                 bundle:nil];
  id mockVC = OCMPartialMock(viewController);
  OCMStub([mockVC activationState]).andReturn(UISceneActivationStateUnattached);
  XCTAssertFalse(viewController.stateIsActive);
  XCTAssertFalse(viewController.stateIsForeground);
  XCTAssertFalse(viewController.stateIsBackground);

  [mockBundle stopMocking];
  [mockVC stopMocking];
}

- (void)testPerformImplicitEngineCallbacks {
  id mockRegistrant = OCMProtocolMock(@protocol(FlutterPluginRegistrant));
  id appDelegate = [[UIApplication sharedApplication] delegate];
  [appDelegate setMockLaunchEngine:self.mockEngine];
  UIStoryboard* storyboard = [UIStoryboard storyboardWithName:@"Flutter" bundle:nil];
  XCTAssertTrue([appDelegate respondsToSelector:@selector(setPluginRegistrant:)]);
  [appDelegate setPluginRegistrant:mockRegistrant];
  FlutterViewController* viewController =
      (FlutterViewController*)[storyboard instantiateInitialViewController];
  [appDelegate setPluginRegistrant:nil];
  OCMVerify([mockRegistrant registerWithRegistry:viewController]);
  OCMVerify([self.mockEngine performImplicitEngineCallback]);
  [appDelegate setMockLaunchEngine:nil];
}

- (void)testPerformImplicitEngineCallbacksUsesAppLaunchEventFallbacks {
  id mockEngine = OCMClassMock([FlutterEngine class]);
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                                nibName:nil
                                                                                 bundle:nil];
  FlutterViewController* viewControllerMock = OCMPartialMock(viewController);
  OCMStub([mockEngine performImplicitEngineCallback]).andReturn(YES);
  OCMStub([viewControllerMock awokenFromNib]).andReturn(YES);

  id mockApplication = OCMClassMock([UIApplication class]);
  OCMStub([mockApplication sharedApplication]).andReturn(mockApplication);
  FlutterAppDelegate* mockApplicationDelegate = OCMClassMock([FlutterAppDelegate class]);
  OCMStub([mockApplication delegate]).andReturn(mockApplicationDelegate);
  OCMStub([mockApplicationDelegate takeLaunchEngine]).andReturn(mockEngine);

  id mockScene = OCMClassMock([UIScene class]);
  id mockSceneDelegate = OCMProtocolMock(@protocol(UISceneDelegate));
  OCMStub([mockScene delegate]).andReturn(mockSceneDelegate);
  OCMStub([mockApplication connectedScenes]).andReturn([NSSet setWithObject:mockScene]);

  FlutterPluginAppLifeCycleDelegate* mockLifecycleDelegate =
      OCMClassMock([FlutterPluginAppLifeCycleDelegate class]);
  OCMStub([mockApplicationDelegate lifeCycleDelegate]).andReturn(mockLifecycleDelegate);

  [viewControllerMock sharedSetupWithProject:nil initialRoute:nil];
  OCMVerify([mockLifecycleDelegate sceneFallbackWillFinishLaunchingApplication:mockApplication]);
  OCMVerify([mockLifecycleDelegate sceneFallbackDidFinishLaunchingApplication:mockApplication]);
}

- (void)testPerformImplicitEngineCallbacksNoAppLaunchEventFallbacksWhenNoStoryboard {
  id mockEngine = OCMClassMock([FlutterEngine class]);
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                                nibName:nil
                                                                                 bundle:nil];
  FlutterViewController* viewControllerMock = OCMPartialMock(viewController);
  OCMStub([mockEngine performImplicitEngineCallback]).andReturn(YES);
  OCMStub([viewControllerMock awokenFromNib]).andReturn(NO);

  id mockApplication = OCMClassMock([UIApplication class]);
  OCMStub([mockApplication sharedApplication]).andReturn(mockApplication);
  FlutterAppDelegate* mockApplicationDelegate = OCMClassMock([FlutterAppDelegate class]);
  OCMStub([mockApplication delegate]).andReturn(mockApplicationDelegate);
  OCMStub([mockApplicationDelegate takeLaunchEngine]).andReturn(mockEngine);

  id mockScene = OCMClassMock([UIScene class]);
  id mockSceneDelegate = OCMProtocolMock(@protocol(UISceneDelegate));
  OCMStub([mockScene delegate]).andReturn(mockSceneDelegate);
  OCMStub([mockApplication connectedScenes]).andReturn([NSSet setWithObject:mockScene]);

  FlutterPluginAppLifeCycleDelegate* mockLifecycleDelegate =
      OCMClassMock([FlutterPluginAppLifeCycleDelegate class]);
  OCMStub([mockApplicationDelegate lifeCycleDelegate]).andReturn(mockLifecycleDelegate);

  [viewControllerMock sharedSetupWithProject:nil initialRoute:nil];
  OCMReject([mockLifecycleDelegate sceneFallbackWillFinishLaunchingApplication:mockApplication]);
  OCMReject([mockLifecycleDelegate sceneFallbackDidFinishLaunchingApplication:mockApplication]);
}

- (void)testPerformImplicitEngineCallbacksNoAppLaunchEventFallbacksWhenNoScenes {
  id mockEngine = OCMClassMock([FlutterEngine class]);
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:mockEngine
                                                                                nibName:nil
                                                                                 bundle:nil];
  FlutterViewController* viewControllerMock = OCMPartialMock(viewController);
  OCMStub([mockEngine performImplicitEngineCallback]).andReturn(YES);
  OCMStub([viewControllerMock awokenFromNib]).andReturn(YES);

  id mockApplication = OCMClassMock([UIApplication class]);
  OCMStub([mockApplication sharedApplication]).andReturn(mockApplication);
  FlutterAppDelegate* mockApplicationDelegate = OCMClassMock([FlutterAppDelegate class]);
  OCMStub([mockApplication delegate]).andReturn(mockApplicationDelegate);
  OCMStub([mockApplicationDelegate takeLaunchEngine]).andReturn(mockEngine);

  FlutterPluginAppLifeCycleDelegate* mockLifecycleDelegate =
      OCMClassMock([FlutterPluginAppLifeCycleDelegate class]);
  OCMStub([mockApplicationDelegate lifeCycleDelegate]).andReturn(mockLifecycleDelegate);

  [viewControllerMock sharedSetupWithProject:nil initialRoute:nil];
  OCMReject([mockLifecycleDelegate sceneFallbackWillFinishLaunchingApplication:mockApplication]);
  OCMReject([mockLifecycleDelegate sceneFallbackDidFinishLaunchingApplication:mockApplication]);
}

- (void)testGrabLaunchEngine {
  id appDelegate = [[UIApplication sharedApplication] delegate];
  XCTAssertTrue([appDelegate respondsToSelector:@selector(setMockLaunchEngine:)]);
  [appDelegate setMockLaunchEngine:self.mockEngine];
  UIStoryboard* storyboard = [UIStoryboard storyboardWithName:@"Flutter" bundle:nil];
  XCTAssertTrue(storyboard);
  FlutterViewController* viewController =
      (FlutterViewController*)[storyboard instantiateInitialViewController];
  XCTAssertTrue(viewController);
  XCTAssertTrue([viewController isKindOfClass:[FlutterViewController class]]);
  XCTAssertEqual(viewController.engine, self.mockEngine);
  [appDelegate setMockLaunchEngine:nil];
}

- (void)testDoesntGrabLaunchEngine {
  id appDelegate = [[UIApplication sharedApplication] delegate];
  XCTAssertTrue([appDelegate respondsToSelector:@selector(setMockLaunchEngine:)]);
  [appDelegate setMockLaunchEngine:self.mockEngine];
  FlutterViewController* flutterViewController = [[FlutterViewController alloc] init];
  XCTAssertNotNil(flutterViewController.engine);
  XCTAssertNotEqual(flutterViewController.engine, self.mockEngine);
  [appDelegate setMockLaunchEngine:nil];
}

// Builds a FlutterViewController whose view reports `safeAreaTop` as its top safe area inset.
// When `statusBar` is non-nil the view is placed in a mocked window/scene whose status bar
// manager reads that object live, so a single test can flip status bar visibility or height
// between calls to setViewportMetricsPaddings. A nil `statusBar` leaves the view out of any
// window, mirroring a controller that is not in a window hierarchy.
- (FlutterViewController*)setUpPaddingTestViewControllerWithEngine:(FlutterEngine*)engine
                                                     safeAreaInset:(CGFloat)safeAreaTop
                                                    statusBarState:
                                                        (FlutterFakeStatusBarState*)statusBar {
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithEngine:engine
                                                                                nibName:nil
                                                                                 bundle:nil];
  // Partial-mock viewController; do NOT reassign engine.viewController -> the engine retains
  // viewController, and updateViewportMetricsIfNeeded guards on (self.engine.viewController ==
  // self).
  FlutterViewController* viewControllerMock = OCMPartialMock(viewController);
  OCMStub([viewControllerMock flutterScreenIfViewLoaded]).andReturn([self setUpMockScreen]);

  UIEdgeInsets insets = UIEdgeInsetsMake(safeAreaTop, 0, 0, 0);
  UIView* viewMock = OCMPartialMock([[UIView alloc] init]);
  OCMStub([viewMock safeAreaInsets]).andReturn(insets);
  OCMStub([viewControllerMock view]).andReturn(viewMock);

  if (statusBar) {
    id mockStatusBarManager = OCMClassMock([UIStatusBarManager class]);
    OCMStub([mockStatusBarManager isStatusBarHidden]).andDo(^(NSInvocation* invocation) {
      BOOL hidden = statusBar.hidden;
      [invocation setReturnValue:&hidden];
    });
    OCMStub([mockStatusBarManager statusBarFrame]).andDo(^(NSInvocation* invocation) {
      CGRect frame = CGRectMake(0, 0, 400, statusBar.height);
      [invocation setReturnValue:&frame];
    });
    id mockScene = OCMClassMock([UIWindowScene class]);
    OCMStub([mockScene statusBarManager]).andReturn(mockStatusBarManager);
    id mockWindow = OCMClassMock([UIWindow class]);
    OCMStub([mockWindow windowScene]).andReturn(mockScene);
    OCMStub([mockWindow safeAreaInsets]).andReturn(insets);
    OCMStub([viewMock window]).andReturn(mockWindow);
  }
  return viewController;
}

// Skips unless the stale-safeAreaInsets.top correction applies on the running OS, i.e. iOS
// 26.0/26.0.1. See testSetViewportMetricsPaddings_doesNotApplyCorrectionOnIOS26_1OrLater for
// the 26.1+ no-op case.
- (void)skipUnlessStatusBarCorrectionApplies {
  if (@available(iOS 26.1, *)) {
    XCTSkip(@"Fixed in iOS 26.1+: UIKit updates safeAreaInsets.top correctly, so the "
            @"correction is not applied.");
  }
  if (!@available(iOS 26.0, *)) {
    XCTSkip(@"iOS 26.0/26.0.1 specific behavior: UIKit stale safeAreaInsets.top fix not needed "
            @"on earlier OS versions.");
  }
}

// Regression test for https://github.com/flutter/flutter/issues/175520.
- (void)testSetViewportMetricsPaddings_subtractsStatusBarHeightAfterHidingOnNonNotchDevice {
  [self skipUnlessStatusBarCorrectionApplies];
  FlutterEngineForPaddingTest* testEngine = [[FlutterEngineForPaddingTest alloc] init];
  [testEngine runWithEntrypoint:nil];

  // Non-notch device (e.g. iPad): the 24pt status bar is the entire top safe area inset.
  FlutterFakeStatusBarState* statusBar = [[FlutterFakeStatusBarState alloc] init];
  statusBar.hidden = NO;
  statusBar.height = 24;
  FlutterViewController* viewController = [self setUpPaddingTestViewControllerWithEngine:testEngine
                                                                           safeAreaInset:24
                                                                          statusBarState:statusBar];

  // While the bar is visible the inset is reported as-is, and the status bar's share of it
  // is sampled.
  [viewController setViewportMetricsPaddings];
  [viewController updateViewportMetricsIfNeeded];
  XCTAssertTrue(testEngine.didCallUpdateViewportMetrics);
  XCTAssertEqual(testEngine.capturedPhysicalPaddingTop, 24.0);
  XCTAssertEqual(viewController.statusBarInset, 24.0);

  // Once hidden, iOS 26 leaves safeAreaInsets.top stale at 24pt. The sampled status bar
  // height is subtracted to give the real usable inset.
  statusBar.hidden = YES;
  [viewController setViewportMetricsPaddings];
  [viewController updateViewportMetricsIfNeeded];
  XCTAssertEqual(testEngine.capturedPhysicalPaddingTop, 0.0);
}

// Regression test for https://github.com/flutter/flutter/issues/175520.
- (void)testSetViewportMetricsPaddings_preservesStatusBarPaddingOnNotchDevice {
  if (!@available(iOS 26.0, *)) {
    XCTSkip(@"iOS 26+ specific behavior: UIKit stale safeAreaInsets.top fix not needed on "
            @"earlier OS versions.");
  }
  FlutterEngineForPaddingTest* testEngine = [[FlutterEngineForPaddingTest alloc] init];
  [testEngine runWithEntrypoint:nil];

  // Notch / Dynamic Island device: the 59pt top inset is driven by the cutout, which is
  // taller than the 54pt status bar drawn inside it.
  FlutterFakeStatusBarState* statusBar = [[FlutterFakeStatusBarState alloc] init];
  statusBar.hidden = NO;
  statusBar.height = 54;
  FlutterViewController* viewController = [self setUpPaddingTestViewControllerWithEngine:testEngine
                                                                           safeAreaInset:59
                                                                          statusBarState:statusBar];

  // The status bar does not account for the inset, so nothing is recorded to subtract.
  [viewController setViewportMetricsPaddings];
  [viewController updateViewportMetricsIfNeeded];
  XCTAssertTrue(testEngine.didCallUpdateViewportMetrics);
  XCTAssertEqual(testEngine.capturedPhysicalPaddingTop, 59.0);
  XCTAssertEqual(viewController.statusBarInset, 0.0);

  // Hiding the bar must not shrink the padding: the cutout is still there.
  statusBar.hidden = YES;
  [viewController setViewportMetricsPaddings];
  [viewController updateViewportMetricsIfNeeded];
  XCTAssertEqual(testEngine.capturedPhysicalPaddingTop, 59.0);
}

// Regression test for https://github.com/flutter/flutter/issues/175520.
//
// Covers the status bar coming back (rotation, iPad resize, leaving Split View): the
// correction must stop applying and the full inset must be reported again.
- (void)testSetViewportMetricsPaddings_restoresPaddingWhenStatusBarBecomesVisibleAgain {
  [self skipUnlessStatusBarCorrectionApplies];
  FlutterEngineForPaddingTest* testEngine = [[FlutterEngineForPaddingTest alloc] init];
  [testEngine runWithEntrypoint:nil];

  FlutterFakeStatusBarState* statusBar = [[FlutterFakeStatusBarState alloc] init];
  statusBar.hidden = NO;
  statusBar.height = 24;
  FlutterViewController* viewController = [self setUpPaddingTestViewControllerWithEngine:testEngine
                                                                           safeAreaInset:24
                                                                          statusBarState:statusBar];

  [viewController setViewportMetricsPaddings];
  statusBar.hidden = YES;
  [viewController setViewportMetricsPaddings];
  [viewController updateViewportMetricsIfNeeded];
  XCTAssertEqual(testEngine.capturedPhysicalPaddingTop, 0.0);

  statusBar.hidden = NO;
  [viewController setViewportMetricsPaddings];
  [viewController updateViewportMetricsIfNeeded];
  XCTAssertEqual(testEngine.capturedPhysicalPaddingTop, 24.0);
}

// Regression test for https://github.com/flutter/flutter/issues/175520.
//
// On iOS 26.1+ UIKit updates safeAreaInsets.top correctly, so the correction must not run --
// otherwise it would double-subtract the status bar height when the view is nested in a
// container that contributes its own additionalSafeAreaInsets (e.g. a translucent nav bar).
- (void)testSetViewportMetricsPaddings_doesNotApplyCorrectionOnIOS26_1OrLater {
  if (!@available(iOS 26.1, *)) {
    XCTSkip(@"iOS 26.1+ specific behavior: the stale safeAreaInsets.top correction is only "
            @"applied on iOS 26.0/26.0.1.");
  }
  FlutterEngineForPaddingTest* testEngine = [[FlutterEngineForPaddingTest alloc] init];
  [testEngine runWithEntrypoint:nil];

  // 24pt status bar + 50pt additionalSafeAreaInsets.
  FlutterFakeStatusBarState* statusBar = [[FlutterFakeStatusBarState alloc] init];
  statusBar.hidden = NO;
  statusBar.height = 24;
  FlutterViewController* viewController = [self setUpPaddingTestViewControllerWithEngine:testEngine
                                                                           safeAreaInset:74
                                                                          statusBarState:statusBar];

  [viewController setViewportMetricsPaddings];
  [viewController updateViewportMetricsIfNeeded];
  XCTAssertEqual(testEngine.capturedPhysicalPaddingTop, 74.0);
  XCTAssertEqual(viewController.statusBarInset, 0.0);

  statusBar.hidden = YES;
  [viewController setViewportMetricsPaddings];
  [viewController updateViewportMetricsIfNeeded];
  XCTAssertEqual(testEngine.capturedPhysicalPaddingTop, 74.0);
}

// Regression test for https://github.com/flutter/flutter/issues/175520.
//
// With no window there is no status bar manager to consult, so the inset must be passed
// through untouched rather than corrected against a stale sample.
- (void)testSetViewportMetricsPaddings_leavesPaddingUnchangedWhenNotInWindow {
  if (!@available(iOS 26.0, *)) {
    XCTSkip(@"iOS 26+ specific behavior: UIKit stale safeAreaInsets.top fix not needed on "
            @"earlier OS versions.");
  }
  FlutterEngineForPaddingTest* testEngine = [[FlutterEngineForPaddingTest alloc] init];
  [testEngine runWithEntrypoint:nil];

  FlutterViewController* viewController = [self setUpPaddingTestViewControllerWithEngine:testEngine
                                                                           safeAreaInset:24
                                                                          statusBarState:nil];

  [viewController setViewportMetricsPaddings];
  [viewController updateViewportMetricsIfNeeded];
  XCTAssertTrue(testEngine.didCallUpdateViewportMetrics);
  XCTAssertEqual(testEngine.capturedPhysicalPaddingTop, 24.0);
}

// Regression test for https://github.com/flutter/flutter/issues/175520.
- (void)testSetPrefersStatusBarHidden_doesNotLoadView {
  FlutterViewController* viewController =
      [[FlutterViewController alloc] initWithEngine:self.mockEngine nibName:nil bundle:nil];
  XCTAssertNil(viewController.viewIfLoaded, @"Precondition: view must not be loaded yet.");
  viewController.prefersStatusBarHidden = YES;

  // On iOS 26.0/26.0.1, setPrefersStatusBarHidden: queues a block on the main queue via
  // dispatch_async. Wait for it to run before asserting, otherwise this test would pass
  // trivially regardless of what that block does.
  XCTestExpectation* drained = [self expectationWithDescription:@"main queue drained"];
  dispatch_async(dispatch_get_main_queue(), ^{
    [drained fulfill];
  });
  [self waitForExpectationsWithTimeout:5.0 handler:nil];

  XCTAssertNil(viewController.viewIfLoaded,
               @"setPrefersStatusBarHidden: must not force-load the view.");
}

@end
