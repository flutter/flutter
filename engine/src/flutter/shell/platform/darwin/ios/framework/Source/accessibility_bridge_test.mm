// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#import <OCMock/OCMock.h>
#import <XCTest/XCTest.h>

#include <cmath>
#include <initializer_list>
#include <string>
#include <utility>
#include <vector>

#include "flutter/common/constants.h"
#import "flutter/fml/message_loop.h"
#import "flutter/fml/thread.h"
#import "flutter/shell/platform/darwin/common/framework/Headers/FlutterBinaryMessenger.h"
#import "flutter/shell/platform/darwin/common/framework/Headers/FlutterMacros.h"
#import "flutter/shell/platform/darwin/ios/InternalFlutterSwift/InternalFlutterSwift.h"
#import "flutter/shell/platform/darwin/ios/framework/Headers/FlutterPlatformViews.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterPlatformViews_Internal.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterSemanticsScrollView.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterViewController_Internal.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/SemanticsNodeTestBuilder.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/TextInputSemanticsObject.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/accessibility_bridge.h"
#import "flutter/shell/platform/darwin/ios/platform_view_ios.h"
#include "flutter/shell/platform/embedder/embedder.h"
#include "flutter/shell/platform/embedder/embedder_semantics_update.h"
#include "third_party/skia/include/core/SkMatrix.h"

FLUTTER_ASSERT_ARC

using flutter::testing::SemanticsNodeBuilder;

@class MockPlatformView;
__weak static MockPlatformView* gMockPlatformView = nil;

@interface SemanticsObject (Test)
- (id)_accessibilityHitTest:(CGPoint)point withEvent:(UIEvent*)event;
@end

@interface SemanticsObjectContainer (Test)
- (id)_accessibilityHitTest:(CGPoint)point withEvent:(UIEvent*)event;
@end

@interface MockPlatformView : UIView
@end
@implementation MockPlatformView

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

@interface MockFlutterPlatformView : NSObject <FlutterPlatformView>
@property(nonatomic, strong) UIView* view;
@end

@implementation MockFlutterPlatformView

- (instancetype)init {
  if (self = [super init]) {
    _view = [[MockPlatformView alloc] init];
  }
  return self;
}

@end

@interface MockFlutterPlatformFactory : NSObject <FlutterPlatformViewFactory>
@end

@implementation MockFlutterPlatformFactory
- (NSObject<FlutterPlatformView>*)createWithFrame:(CGRect)frame
                                   viewIdentifier:(int64_t)viewId
                                        arguments:(id _Nullable)args {
  return [[MockFlutterPlatformView alloc] init];
}

@end

namespace flutter {
namespace {
class MockDelegate : public PlatformView::Delegate {
 public:
  void OnPlatformViewCreated(std::unique_ptr<Surface> surface) override {}
  void OnPlatformViewCreatedDeferred(PlatformView::SurfaceFactory surface_factory) override {}
  void OnPlatformViewDestroyed() override {}
  void OnPlatformViewScheduleFrame() override {}
  void OnPlatformViewAddView(int64_t view_id,
                             const ViewportMetrics& viewport_metrics,
                             AddViewCallback callback) override {}
  void OnPlatformViewRemoveView(int64_t view_id, RemoveViewCallback callback) override {}
  void OnPlatformViewSendViewFocusEvent(const ViewFocusEvent& event) override {};
  void OnPlatformViewSetNextFrameCallback(const fml::closure& closure) override {}
  void OnPlatformViewSetViewportMetrics(int64_t view_id, const ViewportMetrics& metrics) override {}
  const flutter::Settings& OnPlatformViewGetSettings() const override { return settings_; }
  void OnPlatformViewDispatchPlatformMessage(std::unique_ptr<PlatformMessage> message) override {}
  void OnPlatformViewDispatchPointerDataPacket(std::unique_ptr<PointerDataPacket> packet) override {
  }
  HitTestResponse OnPlatformViewHitTest(int64_t view_id, const flutter::PointData offset) override {
    return {.has_platform_view = false};
  }
  void OnPlatformViewDispatchSemanticsAction(int64_t view_id,
                                             int32_t node_id,
                                             SemanticsAction action,
                                             fml::MallocMapping args) override {}
  void OnPlatformViewSetSemanticsEnabled(bool enabled) override {}
  void OnPlatformViewSetAccessibilityFeatures(int32_t flags) override {}
  void OnPlatformViewRegisterTexture(std::shared_ptr<Texture> texture) override {}
  void OnPlatformViewUnregisterTexture(int64_t texture_id) override {}
  void OnPlatformViewMarkTextureFrameAvailable(int64_t texture_id) override {}

  void LoadDartDeferredLibrary(intptr_t loading_unit_id,
                               std::unique_ptr<const fml::Mapping> snapshot_data,
                               std::unique_ptr<const fml::Mapping> snapshot_instructions) override {
  }
  void LoadDartDeferredLibraryError(intptr_t loading_unit_id,
                                    const std::string error_message,
                                    bool transient) override {}
  void UpdateAssetResolverByType(std::unique_ptr<flutter::AssetResolver> updated_asset_resolver,
                                 flutter::AssetResolver::AssetResolverType type) override {}
  std::shared_ptr<fml::BasicTaskRunner> OnPlatformViewGetShutdownSafeIOTaskRunner() const override {
    return nullptr;
  }

  flutter::Settings settings_;
};

class MockIosDelegate : public AccessibilityBridge::IosDelegate {
 public:
  bool IsFlutterViewControllerPresentingModalViewController(
      FlutterViewController* view_controller) override {
    return result_IsFlutterViewControllerPresentingModalViewController_;
  };

  void PostAccessibilityNotification(UIAccessibilityNotifications notification,
                                     id argument) override {
    if (on_PostAccessibilityNotification_) {
      on_PostAccessibilityNotification_(notification, argument);
    }
  }
  std::function<void(UIAccessibilityNotifications, id)> on_PostAccessibilityNotification_;
  bool result_IsFlutterViewControllerPresentingModalViewController_ = false;
};
}  // namespace
}  // namespace flutter

namespace {
fml::RefPtr<fml::TaskRunner> CreateNewThread(const std::string& name) {
  auto thread = std::make_unique<fml::Thread>(name);
  auto runner = thread->GetTaskRunner();
  return runner;
}

void StubLoadedView(id viewController, id view) {
  OCMStub([viewController view]).andReturn(view);
  OCMStub([viewController viewIfLoaded]).andReturn(view);
}

flutter::CustomAccessibilityAction MakeCustomAction(int32_t id,
                                                    std::string label,
                                                    int32_t override_id = -1) {
  flutter::CustomAccessibilityAction action;
  action.id = id;
  action.label = std::move(label);
  action.overrideId = override_id;
  return action;
}

// Sends `nodes` and `actions` to `bridge` in one semantics update.
void UpdateSemantics(flutter::AccessibilityBridge* bridge,
                     std::initializer_list<flutter::SemanticsNode> nodes,
                     std::initializer_list<flutter::CustomAccessibilityAction> actions = {}) {
  flutter::SemanticsNodeUpdates node_updates;
  for (const flutter::SemanticsNode& node : nodes) {
    node_updates[node.id] = node;
  }
  flutter::CustomAccessibilityActionUpdates action_updates;
  for (const flutter::CustomAccessibilityAction& action : actions) {
    action_updates[action.id] = action;
  }
  bridge->UpdateSemantics(/*nodes=*/node_updates, /*actions=*/action_updates);
}

// Returns a delegate that appends each notification the bridge posts to `notifications`.
std::unique_ptr<flutter::MockIosDelegate> MakeRecordingIosDelegate(
    NSMutableArray<NSDictionary<NSString*, id>*>* notifications) {
  auto ios_delegate = std::make_unique<flutter::MockIosDelegate>();
  ios_delegate->on_PostAccessibilityNotification_ =
      [notifications](UIAccessibilityNotifications notification, id argument) {
        [notifications addObject:@{
          @"notification" : @(notification),
          @"argument" : argument ? argument : [NSNull null],
        }];
      };
  return ios_delegate;
}

// Returns updates for `first` and `second` that `AccessibilityBridge::UpdateSemantics` visits in
// that order, or an empty map if neither insertion order gives that order.
// The iteration order of `flutter::SemanticsNodeUpdates` is unspecified.
flutter::SemanticsNodeUpdates MakeUpdatesVisitedInOrder(const flutter::SemanticsNode& first,
                                                        const flutter::SemanticsNode& second) {
  for (bool insertFirstNodeFirst : {true, false}) {
    flutter::SemanticsNodeUpdates updates;
    if (insertFirstNodeFirst) {
      updates[first.id] = first;
      updates[second.id] = second;
    } else {
      updates[second.id] = second;
      updates[first.id] = first;
    }
    if (updates.begin()->first == first.id) {
      return updates;
    }
  }
  return {};
}

// Returns a scrollable root node labelled "root", with the single child 1.
flutter::SemanticsNode ScrollableRootNode() {
  return SemanticsNodeBuilder(kRootNodeId)
      .Label("root")
      .Flags({.hasImplicitScrolling = true})
      .Actions({flutter::SemanticsAction::kScrollUp, flutter::SemanticsAction::kScrollDown})
      .Rect(0, 0, 100, 200)
      .ScrollExtentMax(100.0)
      .ScrollPosition(0.0)
      .Children({1})
      .Build();
}

// Returns the semantics object for the root node of the tree installed on `view`.
SemanticsObject* RootSemanticsObject(UIView* view) {
  SemanticsObjectContainer* container = view.accessibilityElements[0];
  return container.semanticsObject;
}

void UpdateRootSemantics(flutter::AccessibilityBridge* bridge, std::string label = "root") {
  UpdateSemantics(bridge, {SemanticsNodeBuilder(kRootNodeId).Label(std::move(label)).Build()});
}

// Records each semantics action that the bridge dispatches to the framework.
class RecordingPlatformViewDelegate : public flutter::MockDelegate {
 public:
  void OnPlatformViewDispatchSemanticsAction(int64_t view_id,
                                             int32_t node_id,
                                             flutter::SemanticsAction action,
                                             fml::MallocMapping args) override {
    NSData* data = [NSData dataWithBytes:args.GetMapping() length:args.GetSize()];
    [dispatched_actions addObject:[NSString stringWithFormat:@"node=%d action=%d args=%@", node_id,
                                                             static_cast<int32_t>(action), data]];
  }

  NSMutableArray<NSString*>* dispatched_actions = [[NSMutableArray alloc] init];
};

// An accessibility bridge, with the view and the mocks that it needs.
struct BridgeFixture {
  // `name` is the label of the task runners.
  explicit BridgeFixture(const std::string& name) {
    auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
    flutter::TaskRunners runners(/*label=*/name,
                                 /*platform=*/thread_task_runner,
                                 /*raster=*/thread_task_runner,
                                 /*ui=*/thread_task_runner,
                                 /*io=*/thread_task_runner);
    platform_view = std::make_unique<flutter::PlatformViewIOS>(
        /*delegate=*/delegate,
        /*platform_views_controller=*/nil,
        /*task_runners=*/runners,
        /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
    engine = OCMClassMock([FlutterEngine class]);
    view_controller = OCMClassMock([FlutterViewController class]);
    view = [[FlutterView alloc] initWithDelegate:engine opaque:YES enableWideGamut:NO];
    StubLoadedView(view_controller, view);
    notifications = [[NSMutableArray alloc] init];
    auto recording_delegate = MakeRecordingIosDelegate(notifications);
    ios_delegate = recording_delegate.get();
    bridge = std::make_unique<flutter::AccessibilityBridge>(
        /*view_controller=*/view_controller,
        /*platform_view=*/platform_view.get(),
        /*platform_views_controller=*/nil,
        /*ios_delegate=*/std::move(recording_delegate));
  }

  // Gives the view a frame and adds it to a window.
  void AddViewToWindow(CGRect frame) {
    view.frame = frame;
    window = [[UIWindow alloc] initWithFrame:frame];
    [window addSubview:view];
  }

  RecordingPlatformViewDelegate delegate;
  std::unique_ptr<flutter::PlatformViewIOS> platform_view;
  id engine;
  id view_controller;
  FlutterView* view;
  // The window that `AddViewToWindow` added the view to.
  UIWindow* window;
  // The notifications that the bridge has posted, in order.
  NSMutableArray<NSDictionary<NSString*, id>*>* notifications;
  // The delegate that records `notifications`. The bridge owns it.
  flutter::MockIosDelegate* ios_delegate;
  // The bridge has a pointer to `platform_view`, so it is declared last and destroyed first.
  std::unique_ptr<flutter::AccessibilityBridge> bridge;
};
}  // namespace

@interface AccessibilityBridgeTest : XCTestCase
@end

@implementation AccessibilityBridgeTest

- (void)testPartialScrollableTypeChangesPreserveTouchHitTesting {
  [self checkPartialScrollableTypeChangesWithHitTestOrder:0];
}

- (void)testPartialScrollableTypeChangesPreserveDifferentHitTestOrder {
  [self checkPartialScrollableTypeChangesWithHitTestOrder:1];
}

- (void)testPartialScrollableTypeChangesLeaveAbsentHitTestChildUntouched {
  [self checkPartialScrollableTypeChangesWithHitTestOrder:2];
}

- (void)testPartialScrollableTypeChangesLeaveNilHitTestOrderUntouched {
  [self checkPartialScrollableTypeChangesWithHitTestOrder:3];
}

- (void)testPartialScrollableTypeChangesClearRetainedOldObjectChildren {
  [self checkPartialScrollableTypeChangesWithHitTestOrder:4];
}

- (void)checkPartialScrollableTypeChangesWithHitTestOrder:(NSInteger)mode {
  flutter::MockDelegate mock_delegate;
  fml::MessageLoop::EnsureInitializedForCurrentThread();
  auto runner = fml::MessageLoop::GetCurrent().GetTaskRunner();
  flutter::TaskRunners runners(self.name.UTF8String, runner, runner, runner, runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      mock_delegate, nil, runners, std::make_shared<fml::SyncSwitch>());
  id engine = OCMClassMock([FlutterEngine class]);
  id viewController = OCMClassMock([FlutterViewController class]);
  FlutterView* view = [[FlutterView alloc] initWithDelegate:engine opaque:YES enableWideGamut:NO];
  view.frame = CGRectMake(0, 0, 440, 956);
  UIWindow* window = [[UIWindow alloc] initWithFrame:view.frame];
  [window addSubview:view];
  StubLoadedView(viewController, view);
  auto bridge = std::make_unique<flutter::AccessibilityBridge>(
      viewController, platform_view.get(), nil, std::make_unique<flutter::MockIosDelegate>());
  CGFloat scale = window.screen.scale;
  flutter::SemanticsNode root;
  root.id = 0;
  root.rect = SkRect::MakeWH(440 * scale, 956 * scale);
  root.childrenInTraversalOrder = {1};
  root.childrenInHitTestOrder = {1};
  flutter::SemanticsNode parent;
  parent.id = 1;
  parent.rect = SkRect::MakeWH(440, 858);
  parent.transform = SkM44::Translate(0, 98 * scale, 0) * SkM44::Scale(scale, scale, 1);
  parent.childrenInTraversalOrder = {2, 4};
  parent.childrenInHitTestOrder =
      mode == 1 ? std::vector<int32_t>{4, 2} : std::vector<int32_t>{2, 4};
  flutter::SemanticsNode list;
  list.id = 2;
  list.rect = SkRect::MakeWH(440, 858);
  list.scrollPosition = 0;
  list.scrollExtentMax = 1000;
  list.actions = flutter::kVerticalScrollSemanticsActions;
  list.childrenInTraversalOrder = {3};
  list.childrenInHitTestOrder = {3};
  flutter::SemanticsNode leaf;
  leaf.id = 3;
  leaf.rect = SkRect::MakeXYWH(8, 400, 424, 200);
  leaf.label = "list item";
  flutter::SemanticsNode sibling;
  sibling.id = 4;
  sibling.rect = SkRect::MakeXYWH(8, 0, 424, 40);
  sibling.label = "sibling";
  flutter::CustomAccessibilityActionUpdates actions;
  SemanticsObjectContainer* rootContainer;
  SemanticsObject* parentObject;
  SemanticsObject* item;
  @autoreleasepool {
    bridge->UpdateSemantics({{0, root}, {1, parent}, {2, list}, {3, leaf}, {4, sibling}}, actions);
    rootContainer = view.accessibilityElements[0];
    parentObject = rootContainer.semanticsObject.children[0];
    item = parentObject.children[0].children[0];
  }
  CGPoint point = CGPointMake(220, 610);
  XCTAssertEqual([rootContainer _accessibilityHitTest:point withEvent:nil], item);
  SemanticsObject* siblingObject;
  @autoreleasepool {
    siblingObject = parentObject.children[1];
  }
  if (mode == 2) {
    parentObject.childrenInHitTestOrder = @[ siblingObject ];
  } else if (mode == 3) {
    parentObject.childrenInHitTestOrder = nil;
  }
  for (bool scrollable : {true, false, true}) {
    @autoreleasepool {
      list.flags.hasImplicitScrolling = scrollable;
      @autoreleasepool {
        SemanticsObject* retainedOldList = mode == 4 ? parentObject.children[0] : nil;
        // The parent is unchanged and is intentionally absent from this partial update.
        bridge->UpdateSemantics({{2, list}}, actions);
        if (mode == 4) {
          XCTAssertNotNil(retainedOldList);
          XCTAssertEqual(retainedOldList.children.count, 0u);
          XCTAssertEqual(retainedOldList.childrenInHitTestOrder.count, 0u);
          XCTAssertNil(retainedOldList.parent);
          XCTAssertNotEqual([retainedOldList _accessibilityHitTest:point withEvent:nil], item);
          XCTAssertEqual(item.parent, parentObject.children[0]);
        }
      }
      SemanticsObject* newList = parentObject.children[0];
      if (mode < 2 || mode == 4) {
        XCTAssertEqualObjects(
            parentObject.childrenInHitTestOrder,
            mode == 1 ? (@[ siblingObject, newList ]) : (@[ newList, siblingObject ]));
      } else if (mode == 2) {
        XCTAssertEqualObjects(parentObject.childrenInHitTestOrder, @[ siblingObject ]);
      } else {
        XCTAssertNil(parentObject.childrenInHitTestOrder);
      }
      XCTAssertEqual(newList.parent, parentObject);
      XCTAssertEqual(item.parent, newList);
      XCTAssertEqual([newList isKindOfClass:[FlutterScrollableSemanticsObject class]], scrollable);
      if (mode < 2 || mode == 4) {
        XCTAssertEqual([rootContainer _accessibilityHitTest:point withEvent:nil], item);
      }
    }
  }
  bridge->clearState();
}

- (void)testCreate {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  auto bridge =
      std::make_unique<flutter::AccessibilityBridge>(/*view=*/nil,
                                                     /*platform_view=*/platform_view.get(),
                                                     /*platform_views_controller=*/nil);
  XCTAssertTrue(bridge.get());
}

- (void)testSetViewControllerRebindsWhenSameViewControllerLoadsView {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());

  id messenger = OCMProtocolMock(@protocol(FlutterBinaryMessenger));
  id engine = OCMClassMock([FlutterEngine class]);
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  id mockFlutterView = OCMClassMock([FlutterView class]);
  __block UIView* viewIfLoaded = nil;
  OCMStub([mockFlutterViewController viewIfLoaded]).andDo(^(NSInvocation* invocation) {
    [invocation setReturnValue:&viewIfLoaded];
  });
  OCMStub([mockFlutterViewController engine]).andReturn(engine);
  OCMStub([engine binaryMessenger]).andReturn(messenger);

  auto bridge =
      std::make_unique<flutter::AccessibilityBridge>(/*view_controller=*/mockFlutterViewController,
                                                     /*platform_view=*/platform_view.get(),
                                                     /*platform_views_controller=*/nil);
  flutter::AccessibilityBridge* bridge_ptr = bridge.get();
  UpdateRootSemantics(bridge.get(), "loaded later");

  viewIfLoaded = mockFlutterView;
  OCMExpect([mockFlutterView setAccessibilityElements:[OCMArg checkWithBlock:^BOOL(NSArray* value) {
                               if ([value count] != 1) {
                                 return NO;
                               }
                               if (![value[0] isKindOfClass:[SemanticsObjectContainer class]]) {
                                 return NO;
                               }
                               SemanticsObjectContainer* container = value[0];
                               SemanticsObject* object = container.semanticsObject;
                               return object.uid == kRootNodeId && object.bridge == bridge_ptr &&
                                      object.node.label == "loaded later";
                             }]]);
  bridge->SetViewController(mockFlutterViewController, /*previousView=*/nil);
  OCMVerifyAll(mockFlutterView);

  [engine stopMocking];
}

- (void)testUpdateSemanticsEmpty {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  id mockFlutterView = OCMClassMock([FlutterView class]);
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  OCMStub([mockFlutterViewController viewIfLoaded]).andReturn(mockFlutterView);
  OCMReject([mockFlutterView setAccessibilityElements:[OCMArg any]]);
  auto bridge =
      std::make_unique<flutter::AccessibilityBridge>(/*view_controller=*/mockFlutterViewController,
                                                     /*platform_view=*/platform_view.get(),
                                                     /*platform_views_controller=*/nil);
  flutter::SemanticsNodeUpdates nodes;
  flutter::CustomAccessibilityActionUpdates actions;
  bridge->UpdateSemantics(/*nodes=*/nodes, /*actions=*/actions);
  OCMVerifyAll(mockFlutterView);
  bridge->SetViewController(nil, /*previousView=*/nil);
}

- (void)testUpdateSemanticsOneNode {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  id mockFlutterView = OCMClassMock([FlutterView class]);
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  StubLoadedView(mockFlutterViewController, mockFlutterView);
  std::string label = "some label";

  __block auto bridge =
      std::make_unique<flutter::AccessibilityBridge>(/*view_controller=*/mockFlutterViewController,
                                                     /*platform_view=*/platform_view.get(),
                                                     /*platform_views_controller=*/nil);

  OCMExpect([mockFlutterView setAccessibilityElements:[OCMArg checkWithBlock:^BOOL(NSArray* value) {
                               if ([value count] != 1) {
                                 return NO;
                               } else {
                                 SemanticsObjectContainer* container = value[0];
                                 SemanticsObject* object = container.semanticsObject;
                                 return object.uid == kRootNodeId &&
                                        object.bridge == bridge.get() && object.node.label == label;
                               }
                             }]]);

  UpdateSemantics(bridge.get(), {SemanticsNodeBuilder(kRootNodeId).Label(label).Build()});
  OCMVerifyAll(mockFlutterView);
}

- (void)testSetViewControllerClearsPreviousViewAccessibilityElementsOwnedByBridge {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  UIView* previousView = [[UIView alloc] init];
  UIView* nextView = [[UIView alloc] init];
  id previousViewController = OCMClassMock([FlutterViewController class]);
  id nextViewController = OCMClassMock([FlutterViewController class]);
  StubLoadedView(previousViewController, previousView);
  StubLoadedView(nextViewController, nextView);

  auto bridge =
      std::make_unique<flutter::AccessibilityBridge>(/*view_controller=*/previousViewController,
                                                     /*platform_view=*/platform_view.get(),
                                                     /*platform_views_controller=*/nil);
  UpdateRootSemantics(bridge.get(), "owned");

  XCTAssertNotNil(previousView.accessibilityElements);
  XCTAssertNil(nextView.accessibilityElements);
  bridge->SetViewController(nextViewController, static_cast<FlutterView*>(previousView));
  XCTAssertNil(previousView.accessibilityElements);
  XCTAssertNotNil(nextView.accessibilityElements);
}

- (void)testSetViewControllerDoesNotClearPreviousViewElementsOwnedByAnotherBridge {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  UIView* previousView = [[UIView alloc] init];
  UIView* nextView = [[UIView alloc] init];
  UIView* otherView = [[UIView alloc] init];
  id previousViewController = OCMClassMock([FlutterViewController class]);
  id nextViewController = OCMClassMock([FlutterViewController class]);
  id otherViewController = OCMClassMock([FlutterViewController class]);
  StubLoadedView(previousViewController, previousView);
  StubLoadedView(nextViewController, nextView);
  StubLoadedView(otherViewController, otherView);

  auto bridge =
      std::make_unique<flutter::AccessibilityBridge>(/*view_controller=*/previousViewController,
                                                     /*platform_view=*/platform_view.get(),
                                                     /*platform_views_controller=*/nil);
  auto other_bridge =
      std::make_unique<flutter::AccessibilityBridge>(/*view_controller=*/otherViewController,
                                                     /*platform_view=*/platform_view.get(),
                                                     /*platform_views_controller=*/nil);
  UpdateRootSemantics(bridge.get(), "owned");
  UpdateRootSemantics(other_bridge.get(), "other");
  NSArray* otherBridgeElements = otherView.accessibilityElements;
  XCTAssertNotNil(otherBridgeElements);
  previousView.accessibilityElements = otherBridgeElements;

  bridge->SetViewController(nextViewController, static_cast<FlutterView*>(previousView));
  XCTAssertEqual(previousView.accessibilityElements, otherBridgeElements);
}

- (void)testSetViewControllerDoesNotClearPreviousViewAccessibilityElementsOwnedByUIKit {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  UIView* previousView = [[UIView alloc] init];
  UIView* nextView = [[UIView alloc] init];
  id previousViewController = OCMClassMock([FlutterViewController class]);
  id nextViewController = OCMClassMock([FlutterViewController class]);
  StubLoadedView(previousViewController, previousView);
  StubLoadedView(nextViewController, nextView);

  auto bridge =
      std::make_unique<flutter::AccessibilityBridge>(/*view_controller=*/previousViewController,
                                                     /*platform_view=*/platform_view.get(),
                                                     /*platform_views_controller=*/nil);
  UIAccessibilityElement* nativeElement =
      [[UIAccessibilityElement alloc] initWithAccessibilityContainer:previousView];
  NSArray* nativeElements = @[ nativeElement ];
  previousView.accessibilityElements = nativeElements;

  bridge->SetViewController(nextViewController, static_cast<FlutterView*>(previousView));
  XCTAssertEqual(previousView.accessibilityElements, nativeElements);
}

- (void)testSetViewControllerDoesNotClearMixedAccessibilityElements {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  UIView* previousView = [[UIView alloc] init];
  UIView* nextView = [[UIView alloc] init];
  id previousViewController = OCMClassMock([FlutterViewController class]);
  id nextViewController = OCMClassMock([FlutterViewController class]);
  StubLoadedView(previousViewController, previousView);
  StubLoadedView(nextViewController, nextView);

  auto bridge =
      std::make_unique<flutter::AccessibilityBridge>(/*view_controller=*/previousViewController,
                                                     /*platform_view=*/platform_view.get(),
                                                     /*platform_views_controller=*/nil);
  UpdateRootSemantics(bridge.get(), "owned");
  id bridgeElement = previousView.accessibilityElements.firstObject;
  UIAccessibilityElement* nativeElement =
      [[UIAccessibilityElement alloc] initWithAccessibilityContainer:previousView];
  NSArray* mixedElements = @[ bridgeElement, nativeElement ];
  previousView.accessibilityElements = mixedElements;

  bridge->SetViewController(nextViewController, static_cast<FlutterView*>(previousView));
  XCTAssertEqual(previousView.accessibilityElements, mixedElements);
  XCTAssertNotNil(nextView.accessibilityElements);
}

- (void)testIsVoiceOverRunning {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  id mockFlutterView = OCMClassMock([FlutterView class]);
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  StubLoadedView(mockFlutterViewController, mockFlutterView);
  OCMStub([mockFlutterViewController isVoiceOverRunning]).andReturn(YES);

  __block auto bridge =
      std::make_unique<flutter::AccessibilityBridge>(/*view_controller=*/mockFlutterViewController,
                                                     /*platform_view=*/platform_view.get(),
                                                     /*platform_views_controller=*/nil);

  XCTAssertTrue(bridge->isVoiceOverRunning());
}

- (void)testSemanticsDeallocated {
  @autoreleasepool {
    flutter::MockDelegate mock_delegate;
    auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
    flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                                 /*platform=*/thread_task_runner,
                                 /*raster=*/thread_task_runner,
                                 /*ui=*/thread_task_runner,
                                 /*io=*/thread_task_runner);

    FlutterPlatformViewsController* flutterPlatformViewsController =
        [[FlutterPlatformViewsController alloc] init];
    fml::MessageLoop::EnsureInitializedForCurrentThread();
    auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
        /*delegate=*/mock_delegate,
        /*platform_views_controller=*/flutterPlatformViewsController,
        /*task_runners=*/runners,
        /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
    id mockFlutterView = OCMClassMock([FlutterView class]);
    id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
    StubLoadedView(mockFlutterViewController, mockFlutterView);
    std::string label = "some label";
    flutterPlatformViewsController.flutterView = mockFlutterView;

    MockFlutterPlatformFactory* factory = [[MockFlutterPlatformFactory alloc] init];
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

    auto bridge = std::make_unique<flutter::AccessibilityBridge>(
        /*view_controller=*/mockFlutterViewController,
        /*platform_view=*/platform_view.get(),
        /*platform_views_controller=*/flutterPlatformViewsController);

    flutter::SemanticsNodeUpdates nodes;
    flutter::SemanticsNode semantics_node;
    semantics_node.id = 2;
    semantics_node.platformViewId = 2;
    semantics_node.label = label;
    nodes[kRootNodeId] = semantics_node;
    flutter::CustomAccessibilityActionUpdates actions;
    bridge->UpdateSemantics(/*nodes=*/nodes, /*actions=*/actions);
    XCTAssertNotNil(gMockPlatformView);
    [flutterPlatformViewsController reset];
  }
  XCTAssertNil(gMockPlatformView);
}

- (void)testSemanticsDeallocatedWithoutLoadingView {
  id engine = OCMClassMock([FlutterEngine class]);
  FlutterViewController* flutterViewController =
      [[FlutterViewController alloc] initWithEngine:engine nibName:nil bundle:nil];
  @autoreleasepool {
    flutter::MockDelegate mock_delegate;
    auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
    flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                                 /*platform=*/thread_task_runner,
                                 /*raster=*/thread_task_runner,
                                 /*ui=*/thread_task_runner,
                                 /*io=*/thread_task_runner);

    FlutterPlatformViewsController* flutterPlatformViewsController =
        [[FlutterPlatformViewsController alloc] init];
    fml::MessageLoop::EnsureInitializedForCurrentThread();
    auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
        /*delegate=*/mock_delegate,
        /*platform_views_controller=*/flutterPlatformViewsController,
        /*task_runners=*/runners,
        /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());

    MockFlutterPlatformFactory* factory = [[MockFlutterPlatformFactory alloc] init];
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

    auto bridge = std::make_unique<flutter::AccessibilityBridge>(
        /*view_controller=*/flutterViewController,
        /*platform_view=*/platform_view.get(),
        /*platform_views_controller=*/flutterPlatformViewsController);

    XCTAssertNotNil(gMockPlatformView);
    [flutterPlatformViewsController reset];
    platform_view->NotifyDestroyed();
  }
  XCTAssertNil(gMockPlatformView);
  XCTAssertNil(flutterViewController.viewIfLoaded);
  [flutterViewController deregisterNotifications];
}

- (void)testReplacedSemanticsDoesNotCleanupChildren {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);

  FlutterPlatformViewsController* flutterPlatformViewsController =
      [[FlutterPlatformViewsController alloc] init];
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/flutterPlatformViewsController,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  id engine = OCMClassMock([FlutterEngine class]);
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  FlutterView* flutterView = [[FlutterView alloc] initWithDelegate:engine
                                                            opaque:YES
                                                   enableWideGamut:NO];
  StubLoadedView(mockFlutterViewController, flutterView);
  std::string label = "some label";
  auto bridge = std::make_unique<flutter::AccessibilityBridge>(
      /*view_controller=*/mockFlutterViewController,
      /*platform_view=*/platform_view.get(),
      /*platform_views_controller=*/flutterPlatformViewsController);
  @autoreleasepool {
    flutter::SemanticsNodeUpdates nodes;
    flutter::SemanticsNode parent;
    parent.id = 0;
    parent.rect = SkRect::MakeXYWH(0, 0, 100, 200);
    parent.label = "label";
    parent.value = "value";
    parent.hint = "hint";

    flutter::SemanticsNode node;
    node.id = 1;
    node.rect = SkRect::MakeXYWH(0, 0, 100, 200);
    node.label = "label";
    node.value = "value";
    node.hint = "hint";
    node.scrollExtentMax = 100.0;
    node.scrollPosition = 0.0;
    parent.childrenInTraversalOrder.push_back(1);
    parent.childrenInHitTestOrder.push_back(1);

    flutter::SemanticsNode child;
    child.id = 2;
    child.rect = SkRect::MakeXYWH(0, 0, 100, 200);
    child.label = "label";
    child.value = "value";
    child.hint = "hint";
    node.childrenInTraversalOrder.push_back(2);
    node.childrenInHitTestOrder.push_back(2);

    nodes[0] = parent;
    nodes[1] = node;
    nodes[2] = child;
    flutter::CustomAccessibilityActionUpdates actions;
    bridge->UpdateSemantics(/*nodes=*/nodes, /*actions=*/actions);

    // Add implicit scroll from node 1 to cause replacement.
    flutter::SemanticsNodeUpdates new_nodes;
    flutter::SemanticsNode new_node;
    new_node.id = 1;
    new_node.rect = SkRect::MakeXYWH(0, 0, 100, 200);
    new_node.flags.hasImplicitScrolling = true;
    new_node.actions = flutter::kHorizontalScrollSemanticsActions;
    new_node.label = "label";
    new_node.value = "value";
    new_node.hint = "hint";
    new_node.scrollExtentMax = 100.0;
    new_node.scrollPosition = 0.0;
    new_node.childrenInTraversalOrder.push_back(2);
    new_node.childrenInHitTestOrder.push_back(2);

    new_nodes[1] = new_node;
    bridge->UpdateSemantics(/*nodes=*/new_nodes, /*actions=*/actions);
  }
  /// The old node should be deallocated at this moment. Procced to check
  /// accessibility tree integrity.
  id rootContainer = flutterView.accessibilityElements[0];
  XCTAssertTrue([rootContainer accessibilityElementCount] ==
                2);  // one for root, one for scrollable.
  id scrollableContainer = [rootContainer accessibilityElementAtIndex:1];
  XCTAssertTrue([scrollableContainer isKindOfClass:[FlutterSemanticsScrollView class]]);
  XCTAssertTrue([scrollableContainer accessibilityElementCount] == 1);
  id child = [scrollableContainer accessibilityElementAtIndex:0];
  /// Replacing node 1 should not accidentally clean up its child's container.
  XCTAssertEqual([child accessibilityContainer], scrollableContainer);
}

- (void)testRootScrollableSemanticsWithChildren {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);

  FlutterPlatformViewsController* flutterPlatformViewsController =
      [[FlutterPlatformViewsController alloc] init];
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/flutterPlatformViewsController,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  id engine = OCMClassMock([FlutterEngine class]);
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  FlutterView* flutterView = [[FlutterView alloc] initWithDelegate:engine
                                                            opaque:YES
                                                   enableWideGamut:NO];
  flutterView.frame = CGRectMake(0, 0, 100, 200);
  UIWindow* window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 100, 200)];
  [window addSubview:flutterView];
  StubLoadedView(mockFlutterViewController, flutterView);
  auto bridge = std::make_unique<flutter::AccessibilityBridge>(
      /*view_controller=*/mockFlutterViewController,
      /*platform_view=*/platform_view.get(),
      /*platform_views_controller=*/flutterPlatformViewsController);

  flutter::SemanticsNodeUpdates nodes;
  flutter::SemanticsNode rootNode;
  rootNode.id = 0;
  rootNode.flags.hasImplicitScrolling = true;
  rootNode.actions = flutter::kVerticalScrollSemanticsActions |
                     static_cast<int32_t>(flutter::SemanticsAction::kScrollToOffset);
  rootNode.rect = SkRect::MakeXYWH(0, 0, 100, 200);
  rootNode.scrollExtentMax = 100.0;
  rootNode.scrollPosition = 0.0;
  rootNode.childrenInTraversalOrder.push_back(1);
  rootNode.childrenInHitTestOrder.push_back(1);

  flutter::SemanticsNode childNode;
  childNode.id = 1;
  childNode.rect = SkRect::MakeXYWH(0, 10, 100, 50);
  childNode.label = "child label";

  nodes[1] = childNode;
  nodes[0] = rootNode;
  flutter::CustomAccessibilityActionUpdates actions;
  bridge->UpdateSemantics(/*nodes=*/nodes, /*actions=*/actions);

  XCTAssertEqual(flutterView.accessibilityElements.count, 1u);
  id rootContainer = flutterView.accessibilityElements[0];
  XCTAssertTrue([rootContainer isKindOfClass:[FlutterSemanticsScrollView class]]);
  XCTAssertEqual([rootContainer accessibilityContainer], flutterView);
  XCTAssertEqual([rootContainer accessibilityElementCount], 1);
  id child = [rootContainer accessibilityElementAtIndex:0];
  XCTAssertEqual([child accessibilityContainer], rootContainer);
  XCTAssertEqual([rootContainer _accessibilityHitTest:CGPointMake(10, 10) withEvent:nil], child);

  bridge->SetViewController(nil, flutterView);
  XCTAssertNil(flutterView.accessibilityElements);
}

- (void)testScrollableSemanticsDeallocated {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);

  FlutterPlatformViewsController* flutterPlatformViewsController =
      [[FlutterPlatformViewsController alloc] init];
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/flutterPlatformViewsController,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  id engine = OCMClassMock([FlutterEngine class]);
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  FlutterView* flutterView = [[FlutterView alloc] initWithDelegate:engine
                                                            opaque:YES
                                                   enableWideGamut:NO];
  StubLoadedView(mockFlutterViewController, flutterView);
  std::string label = "some label";
  @autoreleasepool {
    auto bridge = std::make_unique<flutter::AccessibilityBridge>(
        /*view_controller=*/mockFlutterViewController,
        /*platform_view=*/platform_view.get(),
        /*platform_views_controller=*/flutterPlatformViewsController);

    flutter::SemanticsNodeUpdates nodes;
    flutter::SemanticsNode parent;
    parent.id = 0;
    parent.rect = SkRect::MakeXYWH(0, 0, 100, 200);
    parent.label = "label";
    parent.value = "value";
    parent.hint = "hint";

    flutter::SemanticsNode node;
    node.id = 1;
    node.flags.hasImplicitScrolling = true;
    node.actions = flutter::kHorizontalScrollSemanticsActions;
    node.rect = SkRect::MakeXYWH(0, 0, 100, 200);
    node.label = "label";
    node.value = "value";
    node.hint = "hint";
    node.scrollExtentMax = 100.0;
    node.scrollPosition = 0.0;
    parent.childrenInTraversalOrder.push_back(1);
    parent.childrenInHitTestOrder.push_back(1);
    nodes[0] = parent;
    nodes[1] = node;
    flutter::CustomAccessibilityActionUpdates actions;
    bridge->UpdateSemantics(/*nodes=*/nodes, /*actions=*/actions);
    XCTAssertTrue([flutterView.subviews count] == 1);
    XCTAssertTrue([flutterView.subviews[0] isKindOfClass:[FlutterSemanticsScrollView class]]);
    XCTAssertTrue([flutterView.subviews[0].accessibilityLabel isEqualToString:@"label"]);

    // Remove the scrollable from the tree.
    flutter::SemanticsNodeUpdates new_nodes;
    flutter::SemanticsNode new_parent;
    new_parent.id = 0;
    new_parent.rect = SkRect::MakeXYWH(0, 0, 100, 200);
    new_parent.label = "label";
    new_parent.value = "value";
    new_parent.hint = "hint";
    new_nodes[0] = new_parent;
    bridge->UpdateSemantics(/*nodes=*/new_nodes, /*actions=*/actions);
  }
  XCTAssertTrue([flutterView.subviews count] == 0);
}

- (void)testBridgeReplacesSemanticsNode {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);

  FlutterPlatformViewsController* flutterPlatformViewsController =
      [[FlutterPlatformViewsController alloc] init];
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/flutterPlatformViewsController,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  id engine = OCMClassMock([FlutterEngine class]);
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  FlutterView* flutterView = [[FlutterView alloc] initWithDelegate:engine
                                                            opaque:YES
                                                   enableWideGamut:NO];
  StubLoadedView(mockFlutterViewController, flutterView);
  std::string label = "some label";
  @autoreleasepool {
    auto bridge = std::make_unique<flutter::AccessibilityBridge>(
        /*view_controller=*/mockFlutterViewController,
        /*platform_view=*/platform_view.get(),
        /*platform_views_controller=*/flutterPlatformViewsController);

    flutter::SemanticsNodeUpdates nodes;
    flutter::SemanticsNode parent;
    parent.id = 0;
    parent.rect = SkRect::MakeXYWH(0, 0, 100, 200);
    parent.label = "label";
    parent.value = "value";
    parent.hint = "hint";

    flutter::SemanticsNode node;
    node.id = 1;
    node.flags.hasImplicitScrolling = true;
    node.actions = flutter::kHorizontalScrollSemanticsActions;
    node.rect = SkRect::MakeXYWH(0, 0, 100, 200);
    node.label = "label";
    node.value = "value";
    node.hint = "hint";
    node.scrollExtentMax = 100.0;
    node.scrollPosition = 0.0;
    parent.childrenInTraversalOrder.push_back(1);
    parent.childrenInHitTestOrder.push_back(1);
    nodes[0] = parent;
    nodes[1] = node;
    flutter::CustomAccessibilityActionUpdates actions;
    bridge->UpdateSemantics(/*nodes=*/nodes, /*actions=*/actions);
    XCTAssertTrue([flutterView.subviews count] == 1);
    XCTAssertTrue([flutterView.subviews[0] isKindOfClass:[FlutterSemanticsScrollView class]]);
    XCTAssertTrue([flutterView.subviews[0].accessibilityLabel isEqualToString:@"label"]);

    // Remove implicit scroll from node 1.
    flutter::SemanticsNodeUpdates new_nodes;
    flutter::SemanticsNode new_node;
    new_node.id = 1;
    new_node.rect = SkRect::MakeXYWH(0, 0, 100, 200);
    new_node.label = "label";
    new_node.value = "value";
    new_node.hint = "hint";
    new_node.scrollExtentMax = 100.0;
    new_node.scrollPosition = 0.0;
    new_nodes[1] = new_node;
    bridge->UpdateSemantics(/*nodes=*/new_nodes, /*actions=*/actions);
  }
  XCTAssertTrue([flutterView.subviews count] == 0);
}

- (void)testChildrenWithNoNodeHaveTheirOwnIds {
  BridgeFixture fixture(self.name.UTF8String);

  // The bridge hasn't received nodes 5 and 6.
  UpdateSemantics(fixture.bridge.get(),
                  {SemanticsNodeBuilder(kRootNodeId).Label("root").Children({5, 6}).Build()});

  SemanticsObject* root = RootSemanticsObject(fixture.view);
  XCTAssertEqual(root.children.count, 2u);
  SemanticsObject* child = root.children[0];
  XCTAssertEqual(child.uid, 5);
  XCTAssertEqual(child.node.id, 5);
  XCTAssertEqual(root.children[1].uid, 6);
  XCTAssertEqual(root.children[1].node.id, 6);

  // A later update defines node 5, without its parent.
  UpdateSemantics(fixture.bridge.get(), {SemanticsNodeBuilder(5).Label("five").Build()});

  // Verify the update is applied to the object that the parent already has.
  root = RootSemanticsObject(fixture.view);
  XCTAssertEqual(root.node.label, "root");
  XCTAssertEqual(root.children.count, 2u);
  XCTAssertEqual(root.children[0], child);
  XCTAssertEqual(child.node.label, "five");
  XCTAssertEqual(child.parent, root);
}

- (void)testChildWithNoNodeIsReplacedWhenItsTypeChanges {
  BridgeFixture fixture(self.name.UTF8String);

  // The bridge hasn't received node 5.
  UpdateSemantics(fixture.bridge.get(),
                  {SemanticsNodeBuilder(kRootNodeId).Label("root").Children({5}).Build()});
  SemanticsObject* root = RootSemanticsObject(fixture.view);
  XCTAssertEqual(root.children.count, 1u);
  XCTAssertTrue([root.children[0] isMemberOfClass:[FlutterSemanticsObject class]]);

  // A later update defines node 5 as a switch.
  UpdateSemantics(fixture.bridge.get(),
                  {SemanticsNodeBuilder(5)
                       .Label("five")
                       .Flags({.isToggled = flutter::SemanticsTristate::kTrue})
                       .Build()});

  // Verify the parent has a switch object for the node, in the same position.
  XCTAssertEqual(root.children.count, 1u);
  SemanticsObject* child = root.children[0];
  XCTAssertTrue([child isKindOfClass:[FlutterSwitchSemanticsObject class]]);
  XCTAssertEqual(child.uid, 5);
  XCTAssertEqual(child.node.label, "five");
  XCTAssertEqual(child.parent, root);
}

- (void)testCustomActionsFollowTheOrderOfTheNode {
  BridgeFixture fixture(self.name.UTF8String);

  // The node lists its actions in a different order from their IDs.
  UpdateSemantics(fixture.bridge.get(),
                  {SemanticsNodeBuilder(kRootNodeId).Label("root").CustomActions({11, 10}).Build()},
                  {MakeCustomAction(10, "Archive"), MakeCustomAction(11, "Delete")});

  SemanticsObject* root = RootSemanticsObject(fixture.view);
  NSArray<UIAccessibilityCustomAction*>* customActions = root.accessibilityCustomActions;
  XCTAssertEqual(customActions.count, 2u);
  XCTAssertEqualObjects(customActions[0].name, @"Delete");
  XCTAssertEqualObjects(customActions[1].name, @"Archive");
  for (UIAccessibilityCustomAction* customAction in customActions) {
    XCTAssertTrue([customAction isKindOfClass:[FlutterCustomAccessibilityAction class]]);
    XCTAssertEqual(customAction.target, root);
    XCTAssertEqual(customAction.selector, @selector(onCustomAccessibilityAction:));
  }
  XCTAssertEqual(((FlutterCustomAccessibilityAction*)customActions[0]).uid, 11);
  XCTAssertEqual(((FlutterCustomAccessibilityAction*)customActions[1]).uid, 10);
}

- (void)testCustomActionsThatOverrideStandardActionsAreOmitted {
  BridgeFixture fixture(self.name.UTF8String);

  // Action 11 overrides the standard tap action.
  UpdateSemantics(
      fixture.bridge.get(),
      {SemanticsNodeBuilder(kRootNodeId).Label("root").CustomActions({10, 11}).Build()},
      {
          MakeCustomAction(10, "Archive"),
          MakeCustomAction(11, "Open", static_cast<int32_t>(flutter::SemanticsAction::kTap)),
      });

  NSArray<UIAccessibilityCustomAction*>* customActions =
      RootSemanticsObject(fixture.view).accessibilityCustomActions;
  XCTAssertEqual(customActions.count, 1u);
  XCTAssertEqualObjects(customActions[0].name, @"Archive");
}

- (void)testCustomActionsWithUnknownIdsAreOmitted {
  BridgeFixture fixture(self.name.UTF8String);

  // The framework hasn't sent action 99.
  UpdateSemantics(fixture.bridge.get(),
                  {SemanticsNodeBuilder(kRootNodeId).Label("root").CustomActions({99, 10}).Build()},
                  {MakeCustomAction(10, "Archive")});

  NSArray<UIAccessibilityCustomAction*>* customActions =
      RootSemanticsObject(fixture.view).accessibilityCustomActions;
  XCTAssertEqual(customActions.count, 1u);
  XCTAssertEqualObjects(customActions[0].name, @"Archive");
}

- (void)testCustomActionsFromAnEarlierUpdateAreFound {
  BridgeFixture fixture(self.name.UTF8String);

  // The first update defines the action, but no node uses it.
  UpdateSemantics(fixture.bridge.get(), {SemanticsNodeBuilder(kRootNodeId).Label("root").Build()},
                  {MakeCustomAction(10, "Archive")});
  XCTAssertEqual(RootSemanticsObject(fixture.view).accessibilityCustomActions.count, 0u);

  // The second update uses the action without defining it again.
  UpdateSemantics(fixture.bridge.get(),
                  {SemanticsNodeBuilder(kRootNodeId).Label("root").CustomActions({10}).Build()});

  // Verify the action is found, with the name from the first update.
  NSArray<UIAccessibilityCustomAction*>* customActions =
      RootSemanticsObject(fixture.view).accessibilityCustomActions;
  XCTAssertEqual(customActions.count, 1u);
  XCTAssertEqualObjects(customActions[0].name, @"Archive");
}

- (void)testCustomActionsAreRemovedWhenTheNodeHasNone {
  BridgeFixture fixture(self.name.UTF8String);

  UpdateSemantics(fixture.bridge.get(),
                  {SemanticsNodeBuilder(kRootNodeId).Label("root").CustomActions({10}).Build()},
                  {MakeCustomAction(10, "Archive")});
  XCTAssertEqual(RootSemanticsObject(fixture.view).accessibilityCustomActions.count, 1u);

  // The second update has the same node without its custom action.
  UpdateSemantics(fixture.bridge.get(), {SemanticsNodeBuilder(kRootNodeId).Label("root").Build()});

  XCTAssertEqual(RootSemanticsObject(fixture.view).accessibilityCustomActions.count, 0u);
}

- (void)testScrollableRootWithChildWhenRootIsVisitedFirst {
  [self checkScrollableRootWithChildVisitingRootFirst:YES];
}

- (void)testScrollableRootWithChildWhenChildIsVisitedFirst {
  [self checkScrollableRootWithChildVisitingRootFirst:NO];
}

// The bridge replaces the child's object while it sets the root's children in traversal order, and
// then looks the child up again for the root's children in hit-test order.
- (void)testChildThatChangesTypeWhenScrollableRootIsVisitedFirst {
  BridgeFixture fixture(self.name.UTF8String);
  fixture.AddViewToWindow(CGRectMake(0, 0, 100, 200));

  flutter::SemanticsNode rootNode = ScrollableRootNode();
  flutter::SemanticsNode childNode =
      SemanticsNodeBuilder(1).Label("child").Rect(0, 10, 100, 50).Build();
  flutter::CustomAccessibilityActionUpdates actions;
  fixture.bridge->UpdateSemantics(/*nodes=*/MakeUpdatesVisitedInOrder(childNode, rootNode),
                                  /*actions=*/actions);

  // The child becomes a switch.
  childNode.flags.isToggled = flutter::SemanticsTristate::kFalse;
  flutter::SemanticsNodeUpdates updates = MakeUpdatesVisitedInOrder(rootNode, childNode);
  XCTAssertEqual(updates.size(), 2u);
  fixture.bridge->UpdateSemantics(/*nodes=*/std::move(updates), /*actions=*/actions);

  XCTAssertEqual(fixture.view.accessibilityElements.count, 1u);
  FlutterSemanticsScrollView* rootScrollView = fixture.view.accessibilityElements.firstObject;
  XCTAssertTrue([rootScrollView isKindOfClass:[FlutterSemanticsScrollView class]]);
  SemanticsObject* root = rootScrollView.semanticsObject;
  XCTAssertEqual(root.uid, kRootNodeId);
  XCTAssertEqualObjects(@(root.node.label.c_str()), @"root");
  XCTAssertEqual(root.children.count, 1u);
  SemanticsObject* child = root.children.firstObject;
  XCTAssertTrue([child isKindOfClass:[FlutterSwitchSemanticsObject class]]);
  XCTAssertEqual(child.uid, 1);
  XCTAssertEqualObjects(@(child.node.label.c_str()), @"child");
  XCTAssertEqual(child.parent, root);
  XCTAssertEqual(root.childrenInHitTestOrder.count, 1u);
  XCTAssertEqual(root.childrenInHitTestOrder.firstObject, child);

  fixture.bridge->SetViewController(nil, fixture.view);
}

- (void)checkScrollableRootWithChildVisitingRootFirst:(BOOL)rootFirst {
  BridgeFixture fixture(self.name.UTF8String);
  fixture.AddViewToWindow(CGRectMake(0, 0, 100, 200));

  flutter::SemanticsNode rootNode = ScrollableRootNode();
  flutter::SemanticsNode childNode =
      SemanticsNodeBuilder(1).Label("child").Rect(0, 10, 100, 50).Build();

  // When the root is visited first, the bridge creates the child's object while it sets the root's
  // children, before it applies the child's node.
  flutter::SemanticsNodeUpdates updates = rootFirst
                                              ? MakeUpdatesVisitedInOrder(rootNode, childNode)
                                              : MakeUpdatesVisitedInOrder(childNode, rootNode);
  XCTAssertEqual(updates.size(), 2u);
  flutter::CustomAccessibilityActionUpdates actions;
  fixture.bridge->UpdateSemantics(/*nodes=*/std::move(updates), /*actions=*/actions);

  XCTAssertEqual(fixture.view.accessibilityElements.count, 1u);
  FlutterSemanticsScrollView* rootScrollView = fixture.view.accessibilityElements.firstObject;
  XCTAssertTrue([rootScrollView isKindOfClass:[FlutterSemanticsScrollView class]]);
  SemanticsObject* root = rootScrollView.semanticsObject;
  XCTAssertEqual(root.uid, kRootNodeId);
  XCTAssertEqualObjects(@(root.node.label.c_str()), @"root");
  XCTAssertEqual(root.children.count, 1u);
  SemanticsObject* child = root.children.firstObject;
  XCTAssertNotNil(child);
  XCTAssertEqual(child.uid, 1);
  XCTAssertEqualObjects(@(child.node.label.c_str()), @"child");
  XCTAssertEqual(child.parent, root);
  XCTAssertEqual(root.childrenInHitTestOrder.count, 1u);
  XCTAssertEqual(root.childrenInHitTestOrder.firstObject, child);

  fixture.bridge->SetViewController(nil, fixture.view);
}

- (void)testPlainNodeThatBecomesATextFieldIsReplaced {
  [self checkUpdateFromFlags:{}
                     toFlags:{.isTextField = true}
                    oldClass:[FlutterSemanticsObject class]
                    newClass:[TextInputSemanticsObject class]
              replacesObject:YES];
}

- (void)testTextFieldThatBecomesAPlainNodeIsReplaced {
  [self checkUpdateFromFlags:{.isTextField = true}
                     toFlags:{}
                    oldClass:[TextInputSemanticsObject class]
                    newClass:[FlutterSemanticsObject class]
              replacesObject:YES];
}

- (void)testTextFieldThatBecomesReadOnlyIsReplaced {
  [self checkUpdateFromFlags:{.isTextField = true}
                     toFlags:{.isTextField = true, .isReadOnly = true}
                    oldClass:[TextInputSemanticsObject class]
                    newClass:[FlutterSemanticsObject class]
              replacesObject:YES];
}

- (void)testNodeThatBecomesCheckableIsReplaced {
  [self checkUpdateFromFlags:{}
                     toFlags:{.isChecked = flutter::SemanticsCheckState::kFalse}
                    oldClass:[FlutterSemanticsObject class]
                    newClass:[FlutterSwitchSemanticsObject class]
              replacesObject:YES];
}

- (void)testNodeThatBecomesToggleableIsReplaced {
  [self checkUpdateFromFlags:{}
                     toFlags:{.isToggled = flutter::SemanticsTristate::kTrue}
                    oldClass:[FlutterSemanticsObject class]
                    newClass:[FlutterSwitchSemanticsObject class]
              replacesObject:YES];
}

- (void)testToggleableNodeThatChangesValueIsNotReplaced {
  [self checkUpdateFromFlags:{.isToggled = flutter::SemanticsTristate::kTrue}
                     toFlags:{.isToggled = flutter::SemanticsTristate::kFalse}
                    oldClass:[FlutterSwitchSemanticsObject class]
                    newClass:[FlutterSwitchSemanticsObject class]
              replacesObject:NO];
}

// Sends a tree in which node 2 has `oldFlags`, then an update of node 2 alone with `newFlags`.
//
// Verifies the class of the object for node 2 before and after the second update, and whether the
// bridge replaced the object. Also verifies that node 2 keeps its position among the children of
// its parent, in both traversal order and hit-test order.
- (void)checkUpdateFromFlags:(flutter::SemanticsFlags)oldFlags
                     toFlags:(flutter::SemanticsFlags)newFlags
                    oldClass:(Class)oldClass
                    newClass:(Class)newClass
              replacesObject:(BOOL)replacesObject {
  BridgeFixture fixture(self.name.UTF8String);

  // Node 2 is second in traversal order and first in hit-test order.
  UpdateSemantics(fixture.bridge.get(),
                  {
                      SemanticsNodeBuilder(kRootNodeId)
                          .Label("root")
                          .Children({1, 2, 3})
                          .HitTestChildren({2, 3, 1})
                          .Build(),
                      SemanticsNodeBuilder(1).Label("first").Build(),
                      SemanticsNodeBuilder(2).Label("before").Flags(oldFlags).Build(),
                      SemanticsNodeBuilder(3).Label("third").Build(),
                  });
  SemanticsObject* root = RootSemanticsObject(fixture.view);
  XCTAssertEqual(root.children.count, 3u);
  SemanticsObject* first = root.children[0];
  SemanticsObject* oldObject = root.children[1];
  SemanticsObject* third = root.children[2];
  XCTAssertTrue([oldObject isMemberOfClass:oldClass]);

  // The parent of node 2 is unchanged, so the second update does not include it.
  UpdateSemantics(fixture.bridge.get(),
                  {SemanticsNodeBuilder(2).Label("after").Flags(newFlags).Build()});

  XCTAssertEqual(root.children.count, 3u);
  SemanticsObject* newObject = root.children[1];
  XCTAssertTrue([newObject isMemberOfClass:newClass]);
  XCTAssertEqual(newObject != oldObject, replacesObject);
  XCTAssertEqual(newObject.uid, 2);
  XCTAssertEqualObjects(@(newObject.node.label.c_str()), @"after");
  XCTAssertEqual(newObject.parent, root);
  XCTAssertEqualObjects(root.children, (@[ first, newObject, third ]));
  XCTAssertEqualObjects(root.childrenInHitTestOrder, (@[ newObject, third, first ]));
  if (replacesObject) {
    XCTAssertNil(oldObject.parent);
  }
}

- (void)testChildMissingFromUpdateKeepsItsObject {
  BridgeFixture fixture(self.name.UTF8String);

  UpdateSemantics(fixture.bridge.get(),
                  {
                      SemanticsNodeBuilder(kRootNodeId).Label("root").Children({1}).Build(),
                      SemanticsNodeBuilder(1).Label("child").Build(),
                  });
  SemanticsObject* root = RootSemanticsObject(fixture.view);
  XCTAssertEqual(root.children.count, 1u);
  SemanticsObject* child = root.children[0];

  // The second update changes the root, and lists node 1 as its child without including it.
  UpdateSemantics(fixture.bridge.get(),
                  {SemanticsNodeBuilder(kRootNodeId).Label("new root").Children({1}).Build()});

  XCTAssertEqual(RootSemanticsObject(fixture.view), root);
  XCTAssertEqualObjects(@(root.node.label.c_str()), @"new root");
  XCTAssertEqual(root.children.count, 1u);
  XCTAssertEqual(root.children[0], child);
  XCTAssertEqual(child.uid, 1);
  XCTAssertEqualObjects(@(child.node.label.c_str()), @"child");
  XCTAssertEqual(child.parent, root);
}

- (void)testRemovingASubtreePostsALayoutChange {
  BridgeFixture fixture(self.name.UTF8String);

  UpdateSemantics(fixture.bridge.get(),
                  {
                      SemanticsNodeBuilder(kRootNodeId).Label("root").Children({1}).Build(),
                      SemanticsNodeBuilder(1).Label("parent").Children({2}).Build(),
                      SemanticsNodeBuilder(2).Label("child").Build(),
                  });
  XCTAssertEqual(fixture.notifications.count, 0ul);

  // The second update removes nodes 1 and 2. No rect or transform changes.
  UpdateSemantics(fixture.bridge.get(), {SemanticsNodeBuilder(kRootNodeId).Label("root").Build()});

  XCTAssertEqual(fixture.notifications.count, 1ul);
  XCTAssertEqual([fixture.notifications.firstObject[@"notification"] unsignedIntValue],
                 UIAccessibilityLayoutChangedNotification);
  // Nothing had accessibility focus, so the notification does not move the focus.
  XCTAssertEqualObjects(fixture.notifications.firstObject[@"argument"], [NSNull null]);
}

- (void)testAnnouncesRouteChanges {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  id mockFlutterView = OCMClassMock([FlutterView class]);
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  StubLoadedView(mockFlutterViewController, mockFlutterView);

  NSMutableArray<NSDictionary<NSString*, id>*>* accessibility_notifications =
      [[NSMutableArray alloc] init];
  auto ios_delegate = std::make_unique<flutter::MockIosDelegate>();
  ios_delegate->on_PostAccessibilityNotification_ =
      [accessibility_notifications](UIAccessibilityNotifications notification, id argument) {
        [accessibility_notifications addObject:@{
          @"notification" : @(notification),
          @"argument" : argument ? argument : [NSNull null],
        }];
      };
  __block auto bridge =
      std::make_unique<flutter::AccessibilityBridge>(/*view_controller=*/mockFlutterViewController,
                                                     /*platform_view=*/platform_view.get(),
                                                     /*platform_views_controller=*/nil,
                                                     /*ios_delegate=*/std::move(ios_delegate));

  UpdateSemantics(
      bridge.get(),
      {
          SemanticsNodeBuilder(1)
              .Label("node1")
              .Flags({.scopesRoute = true})
              .Children({2, 3})
              .Build(),
          SemanticsNodeBuilder(2).Label("node2").Build(),
          SemanticsNodeBuilder(3).Label("node3").Flags({.namesRoute = true}).Build(),
          SemanticsNodeBuilder(kRootNodeId).Flags({.scopesRoute = true}).Children({1}).Build(),
      });

  XCTAssertEqual([accessibility_notifications count], 1ul);
  XCTAssertEqualObjects(accessibility_notifications[0][@"argument"], @"node3");
  XCTAssertEqual([accessibility_notifications[0][@"notification"] unsignedIntValue],
                 UIAccessibilityScreenChangedNotification);
}

- (void)testRadioButtonIsNotSwitchButton {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  id engine = OCMClassMock([FlutterEngine class]);
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  FlutterView* flutterView = [[FlutterView alloc] initWithDelegate:engine
                                                            opaque:YES
                                                   enableWideGamut:NO];
  StubLoadedView(mockFlutterViewController, flutterView);
  auto ios_delegate = std::make_unique<flutter::MockIosDelegate>();
  __block auto bridge =
      std::make_unique<flutter::AccessibilityBridge>(/*view_controller=*/mockFlutterViewController,
                                                     /*platform_view=*/platform_view.get(),
                                                     /*platform_views_controller=*/nil,
                                                     /*ios_delegate=*/std::move(ios_delegate));

  flutter::CustomAccessibilityActionUpdates actions;
  flutter::SemanticsNodeUpdates nodes;

  flutter::SemanticsNode root_node;
  root_node.id = kRootNodeId;
  root_node.flags.isInMutuallyExclusiveGroup = true;
  root_node.flags.isEnabled = flutter::SemanticsTristate::kTrue;
  root_node.flags.isChecked = flutter::SemanticsCheckState::kFalse;
  nodes[root_node.id] = root_node;
  bridge->UpdateSemantics(/*nodes=*/nodes, /*actions=*/actions);

  SemanticsObjectContainer* rootContainer = flutterView.accessibilityElements[0];
  FlutterSemanticsObject* rootNode = [rootContainer accessibilityElementAtIndex:0];

  XCTAssertTrue((rootNode.accessibilityTraits & UIAccessibilityTraitButton) > 0);
  XCTAssertNil(rootNode.accessibilityValue);
}

- (void)testSemanticObjectWithNoAccessibilityFlagNotMarkedAsResponsiveToUserInteraction {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  id engine = OCMClassMock([FlutterEngine class]);
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  FlutterView* flutterView = [[FlutterView alloc] initWithDelegate:engine
                                                            opaque:YES
                                                   enableWideGamut:NO];
  StubLoadedView(mockFlutterViewController, flutterView);
  auto ios_delegate = std::make_unique<flutter::MockIosDelegate>();
  __block auto bridge =
      std::make_unique<flutter::AccessibilityBridge>(/*view_controller=*/mockFlutterViewController,
                                                     /*platform_view=*/platform_view.get(),
                                                     /*platform_views_controller=*/nil,
                                                     /*ios_delegate=*/std::move(ios_delegate));

  flutter::CustomAccessibilityActionUpdates actions;
  flutter::SemanticsNodeUpdates nodes;

  flutter::SemanticsNode root_node;
  root_node.id = kRootNodeId;

  nodes[root_node.id] = root_node;
  bridge->UpdateSemantics(/*nodes=*/nodes, /*actions=*/actions);

  SemanticsObjectContainer* rootContainer = flutterView.accessibilityElements[0];
  FlutterSemanticsObject* rootNode = [rootContainer accessibilityElementAtIndex:0];

  XCTAssertFalse(rootNode.accessibilityRespondsToUserInteraction);
}

- (void)testSemanticObjectWithAccessibilityFlagsMarkedAsResponsiveToUserInteraction {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  id engine = OCMClassMock([FlutterEngine class]);
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  FlutterView* flutterView = [[FlutterView alloc] initWithDelegate:engine
                                                            opaque:YES
                                                   enableWideGamut:NO];
  StubLoadedView(mockFlutterViewController, flutterView);
  auto ios_delegate = std::make_unique<flutter::MockIosDelegate>();
  __block auto bridge =
      std::make_unique<flutter::AccessibilityBridge>(/*view_controller=*/mockFlutterViewController,
                                                     /*platform_view=*/platform_view.get(),
                                                     /*platform_views_controller=*/nil,
                                                     /*ios_delegate=*/std::move(ios_delegate));

  flutter::CustomAccessibilityActionUpdates actions;
  flutter::SemanticsNodeUpdates nodes;

  flutter::SemanticsNode root_node;
  root_node.id = kRootNodeId;
  root_node.actions = static_cast<int32_t>(flutter::SemanticsAction::kTap);

  nodes[root_node.id] = root_node;
  bridge->UpdateSemantics(/*nodes=*/nodes, /*actions=*/actions);

  SemanticsObjectContainer* rootContainer = flutterView.accessibilityElements[0];
  FlutterSemanticsObject* rootNode = [rootContainer accessibilityElementAtIndex:0];

  XCTAssertTrue(rootNode.accessibilityRespondsToUserInteraction);
}

// Regression test for:
// https://github.com/flutter/flutter/issues/158477
- (void)testLabeledParentAndChildNotInteractive {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);

  FlutterPlatformViewsController* flutterPlatformViewsController =
      [[FlutterPlatformViewsController alloc] init];
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/flutterPlatformViewsController,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  id engine = OCMClassMock([FlutterEngine class]);
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  FlutterView* flutterView = [[FlutterView alloc] initWithDelegate:engine
                                                            opaque:YES
                                                   enableWideGamut:NO];
  StubLoadedView(mockFlutterViewController, flutterView);

  @autoreleasepool {
    auto bridge = std::make_unique<flutter::AccessibilityBridge>(
        /*view_controller=*/mockFlutterViewController,
        /*platform_view=*/platform_view.get(),
        /*platform_views_controller=*/flutterPlatformViewsController);

    flutter::SemanticsNodeUpdates nodes;

    flutter::SemanticsNode parent;
    parent.id = 0;
    parent.rect = SkRect::MakeXYWH(0, 0, 100, 200);
    parent.label = "parent_label";

    flutter::SemanticsNode node;
    node.id = 1;
    node.rect = SkRect::MakeXYWH(0, 0, 100, 200);
    node.label = "child_label";

    parent.childrenInTraversalOrder.push_back(1);
    parent.childrenInHitTestOrder.push_back(1);
    nodes[0] = parent;
    nodes[1] = node;
    flutter::CustomAccessibilityActionUpdates actions;
    bridge->UpdateSemantics(/*nodes=*/nodes, /*actions=*/actions);

    SemanticsObjectContainer* parentContainer = flutterView.accessibilityElements[0];
    FlutterSemanticsObject* parentNode = [parentContainer accessibilityElementAtIndex:0];
    FlutterSemanticsObject* childNode = [parentContainer accessibilityElementAtIndex:1];

    XCTAssertTrue([parentNode.accessibilityLabel isEqualToString:@"parent_label"]);
    XCTAssertTrue([childNode.accessibilityLabel isEqualToString:@"child_label"]);
    XCTAssertFalse(parentNode.accessibilityRespondsToUserInteraction);
    XCTAssertFalse(childNode.accessibilityRespondsToUserInteraction);
  }
}

- (void)testLayoutChangeWithNonAccessibilityElement {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  id mockFlutterView = OCMClassMock([FlutterView class]);
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  StubLoadedView(mockFlutterViewController, mockFlutterView);

  NSMutableArray<NSDictionary<NSString*, id>*>* accessibility_notifications =
      [[NSMutableArray alloc] init];
  auto ios_delegate = std::make_unique<flutter::MockIosDelegate>();
  ios_delegate->on_PostAccessibilityNotification_ =
      [accessibility_notifications](UIAccessibilityNotifications notification, id argument) {
        [accessibility_notifications addObject:@{
          @"notification" : @(notification),
          @"argument" : argument ? argument : [NSNull null],
        }];
      };
  __block auto bridge =
      std::make_unique<flutter::AccessibilityBridge>(/*view_controller=*/mockFlutterViewController,
                                                     /*platform_view=*/platform_view.get(),
                                                     /*platform_views_controller=*/nil,
                                                     /*ios_delegate=*/std::move(ios_delegate));

  flutter::CustomAccessibilityActionUpdates actions;
  flutter::SemanticsNodeUpdates nodes;

  flutter::SemanticsNode node1;
  node1.id = 1;
  node1.label = "node1";
  node1.childrenInTraversalOrder = {2, 3};
  node1.childrenInHitTestOrder = {2, 3};
  nodes[node1.id] = node1;
  flutter::SemanticsNode node2;
  node2.id = 2;
  node2.label = "node2";
  nodes[node2.id] = node2;
  flutter::SemanticsNode node3;
  node3.id = 3;
  node3.label = "node3";
  nodes[node3.id] = node3;
  flutter::SemanticsNode root_node;
  root_node.id = kRootNodeId;
  root_node.label = "root";
  root_node.childrenInTraversalOrder = {1};
  root_node.childrenInHitTestOrder = {1};
  nodes[root_node.id] = root_node;
  bridge->UpdateSemantics(/*nodes=*/nodes, /*actions=*/actions);

  // Simulates the focusing on the node 1.
  bridge->AccessibilityObjectDidBecomeFocused(1);

  // In this update, we make node 1 unfocusable and trigger the
  // layout change. The accessibility bridge should send layoutchange
  // notification with the first focusable node under node 1
  flutter::CustomAccessibilityActionUpdates new_actions;
  flutter::SemanticsNodeUpdates new_nodes;

  flutter::SemanticsNode new_node1;
  new_node1.id = 1;
  new_node1.childrenInTraversalOrder = {2};
  new_node1.childrenInHitTestOrder = {2};
  new_nodes[new_node1.id] = new_node1;
  bridge->UpdateSemantics(/*nodes=*/new_nodes, /*actions=*/new_actions);

  XCTAssertEqual([accessibility_notifications count], 1ul);
  SemanticsObject* focusObject = accessibility_notifications[0][@"argument"];
  // Since node 1 is no longer focusable (no label), it will focus node 2 instead.
  XCTAssertEqual([focusObject uid], 2);
  XCTAssertEqual([accessibility_notifications[0][@"notification"] unsignedIntValue],
                 UIAccessibilityLayoutChangedNotification);
}

- (void)testLayoutChangeDoesCallNativeAccessibility {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  id mockFlutterView = OCMClassMock([FlutterView class]);
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  StubLoadedView(mockFlutterViewController, mockFlutterView);

  NSMutableArray<NSDictionary<NSString*, id>*>* accessibility_notifications =
      [[NSMutableArray alloc] init];
  auto ios_delegate = std::make_unique<flutter::MockIosDelegate>();
  ios_delegate->on_PostAccessibilityNotification_ =
      [accessibility_notifications](UIAccessibilityNotifications notification, id argument) {
        [accessibility_notifications addObject:@{
          @"notification" : @(notification),
          @"argument" : argument ? argument : [NSNull null],
        }];
      };
  __block auto bridge =
      std::make_unique<flutter::AccessibilityBridge>(/*view_controller=*/mockFlutterViewController,
                                                     /*platform_view=*/platform_view.get(),
                                                     /*platform_views_controller=*/nil,
                                                     /*ios_delegate=*/std::move(ios_delegate));

  flutter::CustomAccessibilityActionUpdates actions;
  flutter::SemanticsNodeUpdates nodes;

  flutter::SemanticsNode node1;
  node1.id = 1;
  node1.label = "node1";
  nodes[node1.id] = node1;
  flutter::SemanticsNode root_node;
  root_node.id = kRootNodeId;
  root_node.label = "root";
  root_node.flags.hasImplicitScrolling = true;
  root_node.childrenInTraversalOrder = {1};
  root_node.childrenInHitTestOrder = {1};
  nodes[root_node.id] = root_node;
  bridge->UpdateSemantics(/*nodes=*/nodes, /*actions=*/actions);

  // Simulates the focusing on the node 0.
  bridge->AccessibilityObjectDidBecomeFocused(0);

  // Remove node 1 to trigger a layout change notification
  flutter::CustomAccessibilityActionUpdates new_actions;
  flutter::SemanticsNodeUpdates new_nodes;

  flutter::SemanticsNode new_root_node;
  new_root_node.id = kRootNodeId;
  new_root_node.label = "root";
  new_root_node.flags.hasImplicitScrolling = true;
  new_nodes[new_root_node.id] = new_root_node;
  bridge->UpdateSemantics(/*nodes=*/new_nodes, /*actions=*/new_actions);

  XCTAssertEqual([accessibility_notifications count], 1ul);
  id focusObject = accessibility_notifications[0][@"argument"];

  // Make sure the focused item is not specificed when it stays the same.
  // See: https://github.com/flutter/flutter/issues/104176
  XCTAssertEqualObjects(focusObject, [NSNull null]);
  XCTAssertEqual([accessibility_notifications[0][@"notification"] unsignedIntValue],
                 UIAccessibilityLayoutChangedNotification);
}

- (void)testLayoutChangeDoesCallNativeAccessibilityWhenFocusChanged {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  id mockFlutterView = OCMClassMock([FlutterView class]);
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  StubLoadedView(mockFlutterViewController, mockFlutterView);

  NSMutableArray<NSDictionary<NSString*, id>*>* accessibility_notifications =
      [[NSMutableArray alloc] init];
  auto ios_delegate = std::make_unique<flutter::MockIosDelegate>();
  ios_delegate->on_PostAccessibilityNotification_ =
      [accessibility_notifications](UIAccessibilityNotifications notification, id argument) {
        [accessibility_notifications addObject:@{
          @"notification" : @(notification),
          @"argument" : argument ? argument : [NSNull null],
        }];
      };
  __block auto bridge =
      std::make_unique<flutter::AccessibilityBridge>(/*view_controller=*/mockFlutterViewController,
                                                     /*platform_view=*/platform_view.get(),
                                                     /*platform_views_controller=*/nil,
                                                     /*ios_delegate=*/std::move(ios_delegate));

  flutter::CustomAccessibilityActionUpdates actions;
  flutter::SemanticsNodeUpdates nodes;

  flutter::SemanticsNode node1;
  node1.id = 1;
  node1.label = "node1";
  nodes[node1.id] = node1;
  flutter::SemanticsNode root_node;
  root_node.id = kRootNodeId;
  root_node.label = "root";
  root_node.flags.hasImplicitScrolling = true;
  root_node.childrenInTraversalOrder = {1};
  root_node.childrenInHitTestOrder = {1};
  nodes[root_node.id] = root_node;
  bridge->UpdateSemantics(/*nodes=*/nodes, /*actions=*/actions);

  // Simulates the focusing on the node 1.
  bridge->AccessibilityObjectDidBecomeFocused(1);

  // Remove node 1 to trigger a layout change notification, and focus should be one root
  flutter::CustomAccessibilityActionUpdates new_actions;
  flutter::SemanticsNodeUpdates new_nodes;

  flutter::SemanticsNode new_root_node;
  new_root_node.id = kRootNodeId;
  new_root_node.label = "root";
  new_root_node.flags.hasImplicitScrolling = true;
  new_nodes[new_root_node.id] = new_root_node;
  bridge->UpdateSemantics(/*nodes=*/new_nodes, /*actions=*/new_actions);

  XCTAssertEqual([accessibility_notifications count], 1ul);
  SemanticsObject* focusObject2 = accessibility_notifications[0][@"argument"];

  // Bridge should ask accessibility to focus on root because node 1 is moved from screen.
  XCTAssertTrue([focusObject2 isKindOfClass:[FlutterSemanticsScrollView class]]);
  XCTAssertEqual([accessibility_notifications[0][@"notification"] unsignedIntValue],
                 UIAccessibilityLayoutChangedNotification);
}

- (void)testScrollableSemanticsContainerReturnsCorrectChildren {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  id mockFlutterView = OCMClassMock([FlutterView class]);
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  StubLoadedView(mockFlutterViewController, mockFlutterView);

  OCMExpect([mockFlutterView
      setAccessibilityElements:[OCMArg checkWithBlock:^BOOL(NSArray* value) {
        if ([value count] != 1) {
          return NO;
        }
        SemanticsObjectContainer* container = value[0];
        SemanticsObject* object = container.semanticsObject;
        FlutterScrollableSemanticsObject* scrollable =
            (FlutterScrollableSemanticsObject*)object.children[0];
        id nativeScrollable = scrollable.nativeAccessibility;
        SemanticsObjectContainer* scrollableContainer = [nativeScrollable accessibilityContainer];
        return [scrollableContainer indexOfAccessibilityElement:nativeScrollable] == 1;
      }]]);
  auto ios_delegate = std::make_unique<flutter::MockIosDelegate>();
  __block auto bridge =
      std::make_unique<flutter::AccessibilityBridge>(/*view_controller=*/mockFlutterViewController,
                                                     /*platform_view=*/platform_view.get(),
                                                     /*platform_views_controller=*/nil,
                                                     /*ios_delegate=*/std::move(ios_delegate));

  flutter::CustomAccessibilityActionUpdates actions;
  flutter::SemanticsNodeUpdates nodes;

  flutter::SemanticsNode node1;
  node1.id = 1;
  node1.label = "node1";
  node1.flags.hasImplicitScrolling = true;
  nodes[node1.id] = node1;
  flutter::SemanticsNode root_node;
  root_node.id = kRootNodeId;
  root_node.label = "root";
  root_node.childrenInTraversalOrder = {1};
  root_node.childrenInHitTestOrder = {1};
  nodes[root_node.id] = root_node;
  bridge->UpdateSemantics(/*nodes=*/nodes, /*actions=*/actions);
  OCMVerifyAll(mockFlutterView);
}

- (void)testAnnouncesRouteChangesAndLayoutChangeInOneUpdate {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  id mockFlutterView = OCMClassMock([FlutterView class]);
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  StubLoadedView(mockFlutterViewController, mockFlutterView);

  NSMutableArray<NSDictionary<NSString*, id>*>* accessibility_notifications =
      [[NSMutableArray alloc] init];
  auto ios_delegate = std::make_unique<flutter::MockIosDelegate>();
  ios_delegate->on_PostAccessibilityNotification_ =
      [accessibility_notifications](UIAccessibilityNotifications notification, id argument) {
        [accessibility_notifications addObject:@{
          @"notification" : @(notification),
          @"argument" : argument ? argument : [NSNull null],
        }];
      };
  __block auto bridge =
      std::make_unique<flutter::AccessibilityBridge>(/*view_controller=*/mockFlutterViewController,
                                                     /*platform_view=*/platform_view.get(),
                                                     /*platform_views_controller=*/nil,
                                                     /*ios_delegate=*/std::move(ios_delegate));

  flutter::CustomAccessibilityActionUpdates actions;
  flutter::SemanticsNodeUpdates nodes;

  flutter::SemanticsNode node1;
  node1.id = 1;
  node1.label = "node1";
  node1.flags.scopesRoute = true;
  node1.flags.namesRoute = true;
  nodes[node1.id] = node1;
  flutter::SemanticsNode node3;
  node3.id = 3;
  node3.label = "node3";
  nodes[node3.id] = node3;
  flutter::SemanticsNode root_node;
  root_node.id = kRootNodeId;
  root_node.label = "root";
  root_node.childrenInTraversalOrder = {1, 3};
  root_node.childrenInHitTestOrder = {1, 3};
  nodes[root_node.id] = root_node;
  bridge->UpdateSemantics(/*nodes=*/nodes, /*actions=*/actions);

  XCTAssertEqual([accessibility_notifications count], 1ul);
  XCTAssertEqualObjects(accessibility_notifications[0][@"argument"], @"node1");
  XCTAssertEqual([accessibility_notifications[0][@"notification"] unsignedIntValue],
                 UIAccessibilityScreenChangedNotification);

  // Simulates the focusing on the node 0.
  bridge->AccessibilityObjectDidBecomeFocused(0);

  flutter::SemanticsNodeUpdates new_nodes;

  flutter::SemanticsNode new_node1;
  new_node1.id = 1;
  new_node1.label = "new_node1";
  new_node1.flags.scopesRoute = true;
  new_node1.flags.namesRoute = true;
  new_node1.childrenInTraversalOrder = {2};
  new_node1.childrenInHitTestOrder = {2};
  new_nodes[new_node1.id] = new_node1;
  flutter::SemanticsNode new_node2;
  new_node2.id = 2;
  new_node2.label = "new_node2";
  new_node2.flags.scopesRoute = true;
  new_node2.flags.namesRoute = true;
  new_nodes[new_node2.id] = new_node2;
  flutter::SemanticsNode new_root_node;
  new_root_node.id = kRootNodeId;
  new_root_node.label = "root";
  new_root_node.childrenInTraversalOrder = {1};
  new_root_node.childrenInHitTestOrder = {1};
  new_nodes[new_root_node.id] = new_root_node;
  bridge->UpdateSemantics(/*nodes=*/new_nodes, /*actions=*/actions);
  XCTAssertEqual([accessibility_notifications count], 3ul);
  XCTAssertEqualObjects(accessibility_notifications[1][@"argument"], @"new_node2");
  XCTAssertEqual([accessibility_notifications[1][@"notification"] unsignedIntValue],
                 UIAccessibilityScreenChangedNotification);
  SemanticsObject* focusObject = accessibility_notifications[2][@"argument"];
  XCTAssertEqual([focusObject uid], 0);
  XCTAssertEqual([accessibility_notifications[2][@"notification"] unsignedIntValue],
                 UIAccessibilityLayoutChangedNotification);
}

- (void)testAnnouncesRouteChangesWhenAddAdditionalRoute {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  id mockFlutterView = OCMClassMock([FlutterView class]);
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  StubLoadedView(mockFlutterViewController, mockFlutterView);

  NSMutableArray<NSDictionary<NSString*, id>*>* accessibility_notifications =
      [[NSMutableArray alloc] init];
  auto ios_delegate = std::make_unique<flutter::MockIosDelegate>();
  ios_delegate->on_PostAccessibilityNotification_ =
      [accessibility_notifications](UIAccessibilityNotifications notification, id argument) {
        [accessibility_notifications addObject:@{
          @"notification" : @(notification),
          @"argument" : argument ? argument : [NSNull null],
        }];
      };
  __block auto bridge =
      std::make_unique<flutter::AccessibilityBridge>(/*view_controller=*/mockFlutterViewController,
                                                     /*platform_view=*/platform_view.get(),
                                                     /*platform_views_controller=*/nil,
                                                     /*ios_delegate=*/std::move(ios_delegate));

  flutter::CustomAccessibilityActionUpdates actions;
  flutter::SemanticsNodeUpdates nodes;

  flutter::SemanticsNode node1;
  node1.id = 1;
  node1.label = "node1";
  node1.flags.scopesRoute = true;
  node1.flags.namesRoute = true;
  nodes[node1.id] = node1;
  flutter::SemanticsNode root_node;
  root_node.id = kRootNodeId;
  root_node.flags.scopesRoute = true;
  root_node.childrenInTraversalOrder = {1};
  root_node.childrenInHitTestOrder = {1};
  nodes[root_node.id] = root_node;
  bridge->UpdateSemantics(/*nodes=*/nodes, /*actions=*/actions);

  XCTAssertEqual([accessibility_notifications count], 1ul);
  XCTAssertEqualObjects(accessibility_notifications[0][@"argument"], @"node1");
  XCTAssertEqual([accessibility_notifications[0][@"notification"] unsignedIntValue],
                 UIAccessibilityScreenChangedNotification);

  flutter::SemanticsNodeUpdates new_nodes;

  flutter::SemanticsNode new_node1;
  new_node1.id = 1;
  new_node1.label = "new_node1";
  new_node1.flags.scopesRoute = true;
  new_node1.flags.namesRoute = true;
  new_node1.childrenInTraversalOrder = {2};
  new_node1.childrenInHitTestOrder = {2};
  new_nodes[new_node1.id] = new_node1;
  flutter::SemanticsNode new_node2;
  new_node2.id = 2;
  new_node2.label = "new_node2";
  new_node2.flags.scopesRoute = true;
  new_node2.flags.namesRoute = true;
  new_nodes[new_node2.id] = new_node2;
  flutter::SemanticsNode new_root_node;
  new_root_node.id = kRootNodeId;
  new_root_node.flags.scopesRoute = true;
  new_root_node.childrenInTraversalOrder = {1};
  new_root_node.childrenInHitTestOrder = {1};
  new_nodes[new_root_node.id] = new_root_node;
  bridge->UpdateSemantics(/*nodes=*/new_nodes, /*actions=*/actions);
  XCTAssertEqual([accessibility_notifications count], 2ul);
  XCTAssertEqualObjects(accessibility_notifications[1][@"argument"], @"new_node2");
  XCTAssertEqual([accessibility_notifications[1][@"notification"] unsignedIntValue],
                 UIAccessibilityScreenChangedNotification);
}

- (void)testAnnouncesRouteChangesRemoveRouteInMiddle {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  id mockFlutterView = OCMClassMock([FlutterView class]);
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  StubLoadedView(mockFlutterViewController, mockFlutterView);

  NSMutableArray<NSDictionary<NSString*, id>*>* accessibility_notifications =
      [[NSMutableArray alloc] init];
  auto ios_delegate = std::make_unique<flutter::MockIosDelegate>();
  ios_delegate->on_PostAccessibilityNotification_ =
      [accessibility_notifications](UIAccessibilityNotifications notification, id argument) {
        [accessibility_notifications addObject:@{
          @"notification" : @(notification),
          @"argument" : argument ? argument : [NSNull null],
        }];
      };
  __block auto bridge =
      std::make_unique<flutter::AccessibilityBridge>(/*view_controller=*/mockFlutterViewController,
                                                     /*platform_view=*/platform_view.get(),
                                                     /*platform_views_controller=*/nil,
                                                     /*ios_delegate=*/std::move(ios_delegate));

  flutter::CustomAccessibilityActionUpdates actions;
  flutter::SemanticsNodeUpdates nodes;

  flutter::SemanticsNode node1;
  node1.id = 1;
  node1.label = "node1";
  node1.flags.scopesRoute = true;
  node1.flags.namesRoute = true;
  node1.childrenInTraversalOrder = {2};
  node1.childrenInHitTestOrder = {2};
  nodes[node1.id] = node1;
  flutter::SemanticsNode node2;
  node2.id = 2;
  node2.label = "node2";
  node2.flags.scopesRoute = true;
  node2.flags.namesRoute = true;
  nodes[node2.id] = node2;
  flutter::SemanticsNode root_node;
  root_node.id = kRootNodeId;
  root_node.flags.scopesRoute = true;
  root_node.childrenInTraversalOrder = {1};
  root_node.childrenInHitTestOrder = {1};
  nodes[root_node.id] = root_node;
  bridge->UpdateSemantics(/*nodes=*/nodes, /*actions=*/actions);

  XCTAssertEqual([accessibility_notifications count], 1ul);
  XCTAssertEqualObjects(accessibility_notifications[0][@"argument"], @"node2");
  XCTAssertEqual([accessibility_notifications[0][@"notification"] unsignedIntValue],
                 UIAccessibilityScreenChangedNotification);

  flutter::SemanticsNodeUpdates new_nodes;

  flutter::SemanticsNode new_node1;
  new_node1.id = 1;
  new_node1.label = "new_node1";
  new_node1.childrenInTraversalOrder = {2};
  new_node1.childrenInHitTestOrder = {2};
  new_nodes[new_node1.id] = new_node1;
  flutter::SemanticsNode new_node2;
  new_node2.id = 2;
  new_node2.label = "new_node2";
  new_node2.flags.scopesRoute = true;
  new_node2.flags.namesRoute = true;
  new_nodes[new_node2.id] = new_node2;
  flutter::SemanticsNode new_root_node;
  new_root_node.id = kRootNodeId;
  new_root_node.flags.scopesRoute = true;
  new_root_node.childrenInTraversalOrder = {1};
  new_root_node.childrenInHitTestOrder = {1};
  new_nodes[new_root_node.id] = new_root_node;
  bridge->UpdateSemantics(/*nodes=*/new_nodes, /*actions=*/actions);
  XCTAssertEqual([accessibility_notifications count], 2ul);
  XCTAssertEqualObjects(accessibility_notifications[1][@"argument"], @"new_node2");
  XCTAssertEqual([accessibility_notifications[1][@"notification"] unsignedIntValue],
                 UIAccessibilityScreenChangedNotification);
}

- (void)testHandleEvent {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  id mockFlutterView = OCMClassMock([FlutterView class]);
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  StubLoadedView(mockFlutterViewController, mockFlutterView);

  NSMutableArray<NSDictionary<NSString*, id>*>* accessibility_notifications =
      [[NSMutableArray alloc] init];
  auto ios_delegate = std::make_unique<flutter::MockIosDelegate>();
  ios_delegate->on_PostAccessibilityNotification_ =
      [accessibility_notifications](UIAccessibilityNotifications notification, id argument) {
        [accessibility_notifications addObject:@{
          @"notification" : @(notification),
          @"argument" : argument ? argument : [NSNull null],
        }];
      };
  __block auto bridge =
      std::make_unique<flutter::AccessibilityBridge>(/*view_controller=*/mockFlutterViewController,
                                                     /*platform_view=*/platform_view.get(),
                                                     /*platform_views_controller=*/nil,
                                                     /*ios_delegate=*/std::move(ios_delegate));

  NSDictionary<NSString*, id>* annotatedEvent = @{@"type" : @"focus", @"nodeId" : @123};

  bridge->HandleEvent(annotatedEvent);

  XCTAssertEqual([accessibility_notifications count], 1ul);
  XCTAssertEqual([accessibility_notifications[0][@"notification"] unsignedIntValue],
                 UIAccessibilityLayoutChangedNotification);
}

- (void)testHandleEventPostsAnnouncements {
  BridgeFixture fixture(self.name.UTF8String);

  fixture.bridge->HandleEvent(@{@"type" : @"announce", @"data" : @{@"message" : @"Hello"}});

  XCTAssertEqual(fixture.notifications.count, 1ul);
  XCTAssertEqual([fixture.notifications[0][@"notification"] unsignedIntValue],
                 UIAccessibilityAnnouncementNotification);
  XCTAssertEqualObjects(fixture.notifications[0][@"argument"], @"Hello");
}

- (void)testLiveRegionAnnouncesItsLabelWhenItGainsTheFlag {
  BridgeFixture fixture(self.name.UTF8String);

  UpdateSemantics(fixture.bridge.get(),
                  {SemanticsNodeBuilder(kRootNodeId).Label("Loading").Build()});
  XCTAssertEqual(fixture.notifications.count, 0ul);

  UpdateSemantics(
      fixture.bridge.get(),
      {SemanticsNodeBuilder(kRootNodeId).Label("Loading").Flags({.isLiveRegion = true}).Build()});

  // Verify the label is announced, queued behind any announcement in progress.
  XCTAssertEqual(fixture.notifications.count, 1ul);
  XCTAssertEqual([fixture.notifications[0][@"notification"] unsignedIntValue],
                 UIAccessibilityAnnouncementNotification);
  NSAttributedString* announcement = fixture.notifications[0][@"argument"];
  XCTAssertTrue([announcement isKindOfClass:[NSAttributedString class]]);
  XCTAssertEqualObjects(announcement.string, @"Loading");
  XCTAssertEqualObjects([announcement attribute:UIAccessibilitySpeechAttributeQueueAnnouncement
                                        atIndex:0
                                 effectiveRange:nil],
                        @YES);
}

- (void)testLiveRegionAnnouncesAgainOnlyWhenItsLabelChanges {
  BridgeFixture fixture(self.name.UTF8String);

  UpdateSemantics(
      fixture.bridge.get(),
      {SemanticsNodeBuilder(kRootNodeId).Label("Loading").Flags({.isLiveRegion = true}).Build()});
  XCTAssertEqual(fixture.notifications.count, 1ul);

  // Verify that if the label has not changed, it is not announced again.
  UpdateSemantics(
      fixture.bridge.get(),
      {SemanticsNodeBuilder(kRootNodeId).Label("Loading").Flags({.isLiveRegion = true}).Build()});
  XCTAssertEqual(fixture.notifications.count, 1ul);

  // Verify the new label is announced.
  UpdateSemantics(
      fixture.bridge.get(),
      {SemanticsNodeBuilder(kRootNodeId).Label("Done").Flags({.isLiveRegion = true}).Build()});
  XCTAssertEqual(fixture.notifications.count, 2ul);
  XCTAssertEqual([fixture.notifications[1][@"notification"] unsignedIntValue],
                 UIAccessibilityAnnouncementNotification);
  NSAttributedString* announcement = fixture.notifications[1][@"argument"];
  XCTAssertEqualObjects(announcement.string, @"Done");
}

- (void)testLiveRegionDoesNotAnnounceWhenItLosesTheFlag {
  BridgeFixture fixture(self.name.UTF8String);

  UpdateSemantics(
      fixture.bridge.get(),
      {SemanticsNodeBuilder(kRootNodeId).Label("Loading").Flags({.isLiveRegion = true}).Build()});
  XCTAssertEqual(fixture.notifications.count, 1ul);

  // The label changes in the update that removes the flag.
  UpdateSemantics(fixture.bridge.get(), {SemanticsNodeBuilder(kRootNodeId).Label("Done").Build()});
  XCTAssertEqual(fixture.notifications.count, 1ul);
}

- (void)testLiveRegionDoesNotAnnounceWhenModal {
  BridgeFixture fixture(self.name.UTF8String);
  fixture.ios_delegate->result_IsFlutterViewControllerPresentingModalViewController_ = true;

  UpdateSemantics(
      fixture.bridge.get(),
      {SemanticsNodeBuilder(kRootNodeId).Label("Loading").Flags({.isLiveRegion = true}).Build()});

  XCTAssertEqual(fixture.notifications.count, 0ul);
}

- (void)testAccessibilityObjectDidBecomeFocused {
  flutter::MockDelegate mock_delegate;
  auto thread = std::make_unique<fml::Thread>("AccessibilityBridgeTest");
  auto thread_task_runner = thread->GetTaskRunner();
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  id messenger = OCMProtocolMock(@protocol(FlutterBinaryMessenger));
  id engine = OCMClassMock([FlutterEngine class]);
  id flutterViewController = OCMClassMock([FlutterViewController class]);

  OCMStub([flutterViewController engine]).andReturn(engine);
  OCMStub([engine binaryMessenger]).andReturn(messenger);
  FlutterBinaryMessengerConnection connection = 123;
  OCMStub([messenger setMessageHandlerOnChannel:@"flutter/accessibility"
                           binaryMessageHandler:[OCMArg any]])
      .andReturn(connection);

  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  fml::AutoResetWaitableEvent latch;
  thread_task_runner->PostTask([&] {
    platform_view->SetOwnerViewController(flutterViewController);
    auto bridge =
        std::make_unique<flutter::AccessibilityBridge>(/*view=*/nil,
                                                       /*platform_view=*/platform_view.get(),
                                                       /*platform_views_controller=*/nil);
    XCTAssertTrue(bridge.get());
    OCMVerify([messenger setMessageHandlerOnChannel:@"flutter/accessibility"
                               binaryMessageHandler:[OCMArg isNotNil]]);

    bridge->AccessibilityObjectDidBecomeFocused(123);

    NSDictionary<NSString*, id>* annotatedEvent = @{@"type" : @"didGainFocus", @"nodeId" : @123};
    OCMVerify([messenger sendOnChannel:@"flutter/accessibility"
                               message:[OCMArg checkWithBlock:^BOOL(NSData* message) {
                                 return [[[FlutterStandardMessageCodec sharedInstance]
                                     decode:message] isEqual:annotatedEvent];
                               }]]);
    latch.Signal();
  });
  latch.Wait();

  [engine stopMocking];
}

- (void)testAnnouncesRouteChangesWhenNoNamesRoute {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  id mockFlutterView = OCMClassMock([FlutterView class]);
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  StubLoadedView(mockFlutterViewController, mockFlutterView);

  NSMutableArray<NSDictionary<NSString*, id>*>* accessibility_notifications =
      [[NSMutableArray alloc] init];
  auto ios_delegate = std::make_unique<flutter::MockIosDelegate>();
  ios_delegate->on_PostAccessibilityNotification_ =
      [accessibility_notifications](UIAccessibilityNotifications notification, id argument) {
        [accessibility_notifications addObject:@{
          @"notification" : @(notification),
          @"argument" : argument ? argument : [NSNull null],
        }];
      };
  __block auto bridge =
      std::make_unique<flutter::AccessibilityBridge>(/*view_controller=*/mockFlutterViewController,
                                                     /*platform_view=*/platform_view.get(),
                                                     /*platform_views_controller=*/nil,
                                                     /*ios_delegate=*/std::move(ios_delegate));

  flutter::CustomAccessibilityActionUpdates actions;
  flutter::SemanticsNodeUpdates nodes;

  flutter::SemanticsNode node1;
  node1.id = 1;
  node1.label = "node1";
  node1.flags.scopesRoute = true;
  node1.flags.namesRoute = true;
  node1.childrenInTraversalOrder = {2, 3};
  node1.childrenInHitTestOrder = {2, 3};
  nodes[node1.id] = node1;
  flutter::SemanticsNode node2;
  node2.id = 2;
  node2.label = "node2";
  nodes[node2.id] = node2;
  flutter::SemanticsNode node3;
  node3.id = 3;
  node3.label = "node3";
  nodes[node3.id] = node3;
  flutter::SemanticsNode root_node;
  root_node.id = kRootNodeId;
  root_node.childrenInTraversalOrder = {1};
  root_node.childrenInHitTestOrder = {1};
  nodes[root_node.id] = root_node;
  bridge->UpdateSemantics(/*nodes=*/nodes, /*actions=*/actions);

  // Notification should focus first focusable node, which is node1.
  XCTAssertEqual([accessibility_notifications count], 1ul);
  id focusObject = accessibility_notifications[0][@"argument"];
  XCTAssertTrue([focusObject isKindOfClass:[NSString class]]);
  XCTAssertEqualObjects(focusObject, @"node1");
  XCTAssertEqual([accessibility_notifications[0][@"notification"] unsignedIntValue],
                 UIAccessibilityScreenChangedNotification);
}

- (void)testAnnouncesLayoutChangeWithNilIfLastFocusIsRemoved {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  id mockFlutterView = OCMClassMock([FlutterView class]);
  StubLoadedView(mockFlutterViewController, mockFlutterView);

  NSMutableArray<NSDictionary<NSString*, id>*>* accessibility_notifications =
      [[NSMutableArray alloc] init];
  auto ios_delegate = std::make_unique<flutter::MockIosDelegate>();
  ios_delegate->on_PostAccessibilityNotification_ =
      [accessibility_notifications](UIAccessibilityNotifications notification, id argument) {
        [accessibility_notifications addObject:@{
          @"notification" : @(notification),
          @"argument" : argument ? argument : [NSNull null],
        }];
      };
  __block auto bridge =
      std::make_unique<flutter::AccessibilityBridge>(/*view_controller=*/mockFlutterViewController,
                                                     /*platform_view=*/platform_view.get(),
                                                     /*platform_views_controller=*/nil,
                                                     /*ios_delegate=*/std::move(ios_delegate));

  flutter::CustomAccessibilityActionUpdates actions;
  flutter::SemanticsNodeUpdates first_update;

  flutter::SemanticsNode route_node;
  route_node.id = 1;
  route_node.label = "route";
  first_update[route_node.id] = route_node;
  flutter::SemanticsNode root_node;
  root_node.id = kRootNodeId;
  root_node.label = "root";
  root_node.childrenInTraversalOrder = {1};
  root_node.childrenInHitTestOrder = {1};
  first_update[root_node.id] = root_node;
  bridge->UpdateSemantics(/*nodes=*/first_update, /*actions=*/actions);

  XCTAssertEqual([accessibility_notifications count], 0ul);
  // Simulates the focusing on the node 1.
  bridge->AccessibilityObjectDidBecomeFocused(1);

  flutter::SemanticsNodeUpdates second_update;
  // Simulates the removal of the node 1
  flutter::SemanticsNode new_root_node;
  new_root_node.id = kRootNodeId;
  new_root_node.label = "root";
  second_update[root_node.id] = new_root_node;
  bridge->UpdateSemantics(/*nodes=*/second_update, /*actions=*/actions);
  SemanticsObject* focusObject = accessibility_notifications[0][@"argument"];
  // The node 1 was removed, so the bridge will set the focus object to root.
  XCTAssertEqual([focusObject uid], 0);
  XCTAssertEqualObjects([focusObject accessibilityLabel], @"root");
  XCTAssertEqual([accessibility_notifications[0][@"notification"] unsignedIntValue],
                 UIAccessibilityLayoutChangedNotification);
}

- (void)testAnnouncesLayoutChangeWithTheSameItemFocused {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  id mockFlutterView = OCMClassMock([FlutterView class]);
  StubLoadedView(mockFlutterViewController, mockFlutterView);

  NSMutableArray<NSDictionary<NSString*, id>*>* accessibility_notifications =
      [[NSMutableArray alloc] init];
  auto ios_delegate = std::make_unique<flutter::MockIosDelegate>();
  ios_delegate->on_PostAccessibilityNotification_ =
      [accessibility_notifications](UIAccessibilityNotifications notification, id argument) {
        [accessibility_notifications addObject:@{
          @"notification" : @(notification),
          @"argument" : argument ? argument : [NSNull null],
        }];
      };
  __block auto bridge =
      std::make_unique<flutter::AccessibilityBridge>(/*view_controller=*/mockFlutterViewController,
                                                     /*platform_view=*/platform_view.get(),
                                                     /*platform_views_controller=*/nil,
                                                     /*ios_delegate=*/std::move(ios_delegate));

  flutter::CustomAccessibilityActionUpdates actions;
  flutter::SemanticsNodeUpdates first_update;

  flutter::SemanticsNode node_one;
  node_one.id = 1;
  node_one.label = "route1";
  first_update[node_one.id] = node_one;
  flutter::SemanticsNode node_two;
  node_two.id = 2;
  node_two.label = "route2";
  first_update[node_two.id] = node_two;
  flutter::SemanticsNode root_node;
  root_node.id = kRootNodeId;
  root_node.label = "root";
  root_node.childrenInTraversalOrder = {1, 2};
  root_node.childrenInHitTestOrder = {1, 2};
  first_update[root_node.id] = root_node;
  bridge->UpdateSemantics(/*nodes=*/first_update, /*actions=*/actions);

  XCTAssertEqual([accessibility_notifications count], 0ul);
  // Simulates the focusing on the node 1.
  bridge->AccessibilityObjectDidBecomeFocused(1);

  flutter::SemanticsNodeUpdates second_update;
  // Simulates the removal of the node 2.
  flutter::SemanticsNode new_root_node;
  new_root_node.id = kRootNodeId;
  new_root_node.label = "root";
  new_root_node.childrenInTraversalOrder = {1};
  new_root_node.childrenInHitTestOrder = {1};
  second_update[root_node.id] = new_root_node;
  bridge->UpdateSemantics(/*nodes=*/second_update, /*actions=*/actions);
  id focusObject = accessibility_notifications[0][@"argument"];
  // Since we have focused on the node 1 right before the layout changed, the bridge should not ask
  // to refocus again on the same node.
  XCTAssertEqualObjects(focusObject, [NSNull null]);
  XCTAssertEqual([accessibility_notifications[0][@"notification"] unsignedIntValue],
                 UIAccessibilityLayoutChangedNotification);
}

- (void)testAnnouncesLayoutChangeWhenFocusMovedOutside {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  id mockFlutterView = OCMClassMock([FlutterView class]);
  StubLoadedView(mockFlutterViewController, mockFlutterView);

  NSMutableArray<NSDictionary<NSString*, id>*>* accessibility_notifications =
      [[NSMutableArray alloc] init];
  auto ios_delegate = std::make_unique<flutter::MockIosDelegate>();
  ios_delegate->on_PostAccessibilityNotification_ =
      [accessibility_notifications](UIAccessibilityNotifications notification, id argument) {
        [accessibility_notifications addObject:@{
          @"notification" : @(notification),
          @"argument" : argument ? argument : [NSNull null],
        }];
      };
  __block auto bridge =
      std::make_unique<flutter::AccessibilityBridge>(/*view_controller=*/mockFlutterViewController,
                                                     /*platform_view=*/platform_view.get(),
                                                     /*platform_views_controller=*/nil,
                                                     /*ios_delegate=*/std::move(ios_delegate));

  flutter::CustomAccessibilityActionUpdates actions;
  flutter::SemanticsNodeUpdates first_update;

  flutter::SemanticsNode node_one;
  node_one.id = 1;
  node_one.label = "route1";
  first_update[node_one.id] = node_one;
  flutter::SemanticsNode node_two;
  node_two.id = 2;
  node_two.label = "route2";
  first_update[node_two.id] = node_two;
  flutter::SemanticsNode root_node;
  root_node.id = kRootNodeId;
  root_node.label = "root";
  root_node.childrenInTraversalOrder = {1, 2};
  root_node.childrenInHitTestOrder = {1, 2};
  first_update[root_node.id] = root_node;
  bridge->UpdateSemantics(/*nodes=*/first_update, /*actions=*/actions);

  XCTAssertEqual([accessibility_notifications count], 0ul);
  // Simulates the focusing on the node 1.
  bridge->AccessibilityObjectDidBecomeFocused(1);
  // Simulates that the focus move outside of flutter.
  bridge->AccessibilityObjectDidLoseFocus(1);

  flutter::SemanticsNodeUpdates second_update;
  // Simulates the removal of the node 2.
  flutter::SemanticsNode new_root_node;
  new_root_node.id = kRootNodeId;
  new_root_node.label = "root";
  new_root_node.childrenInTraversalOrder = {1};
  new_root_node.childrenInHitTestOrder = {1};
  second_update[root_node.id] = new_root_node;
  bridge->UpdateSemantics(/*nodes=*/second_update, /*actions=*/actions);
  NSNull* focusObject = accessibility_notifications[0][@"argument"];
  // Since the focus is moved outside of the app right before the layout
  // changed, the bridge should not try to refocus anything .
  XCTAssertEqual(focusObject, [NSNull null]);
  XCTAssertEqual([accessibility_notifications[0][@"notification"] unsignedIntValue],
                 UIAccessibilityLayoutChangedNotification);
}

- (void)testAnnouncesScrollChangeWithLastFocused {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  id mockFlutterView = OCMClassMock([FlutterView class]);
  StubLoadedView(mockFlutterViewController, mockFlutterView);

  NSMutableArray<NSDictionary<NSString*, id>*>* accessibility_notifications =
      [[NSMutableArray alloc] init];
  auto ios_delegate = std::make_unique<flutter::MockIosDelegate>();
  ios_delegate->on_PostAccessibilityNotification_ =
      [accessibility_notifications](UIAccessibilityNotifications notification, id argument) {
        [accessibility_notifications addObject:@{
          @"notification" : @(notification),
          @"argument" : argument ? argument : [NSNull null],
        }];
      };
  __block auto bridge =
      std::make_unique<flutter::AccessibilityBridge>(/*view_controller=*/mockFlutterViewController,
                                                     /*platform_view=*/platform_view.get(),
                                                     /*platform_views_controller=*/nil,
                                                     /*ios_delegate=*/std::move(ios_delegate));

  flutter::CustomAccessibilityActionUpdates actions;
  flutter::SemanticsNodeUpdates first_update;

  flutter::SemanticsNode node_one;
  node_one.id = 1;
  node_one.label = "route1";
  node_one.scrollPosition = 0.0;
  first_update[node_one.id] = node_one;
  flutter::SemanticsNode root_node;
  root_node.id = kRootNodeId;
  root_node.label = "root";
  root_node.childrenInTraversalOrder = {1};
  root_node.childrenInHitTestOrder = {1};
  first_update[root_node.id] = root_node;
  bridge->UpdateSemantics(/*nodes=*/first_update, /*actions=*/actions);

  // The first update will trigger a scroll announcement, but we are not interested in it.
  [accessibility_notifications removeAllObjects];

  // Simulates the focusing on the node 1.
  bridge->AccessibilityObjectDidBecomeFocused(1);

  flutter::SemanticsNodeUpdates second_update;
  // Simulates the scrolling on the node 1.
  flutter::SemanticsNode new_node_one;
  new_node_one.id = 1;
  new_node_one.label = "route1";
  new_node_one.scrollPosition = 1.0;
  second_update[new_node_one.id] = new_node_one;
  bridge->UpdateSemantics(/*nodes=*/second_update, /*actions=*/actions);
  SemanticsObject* focusObject = accessibility_notifications[0][@"argument"];
  // Since we have focused on the node 1 right before the scrolling, the bridge should refocus the
  // node 1.
  XCTAssertEqual([focusObject uid], 1);
  XCTAssertEqual([accessibility_notifications[0][@"notification"] unsignedIntValue],
                 UIAccessibilityPageScrolledNotification);
}

- (void)testAnnouncesScrollChangeDoesCallNativeAccessibility {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  id mockFlutterView = OCMClassMock([FlutterView class]);
  StubLoadedView(mockFlutterViewController, mockFlutterView);

  NSMutableArray<NSDictionary<NSString*, id>*>* accessibility_notifications =
      [[NSMutableArray alloc] init];
  auto ios_delegate = std::make_unique<flutter::MockIosDelegate>();
  ios_delegate->on_PostAccessibilityNotification_ =
      [accessibility_notifications](UIAccessibilityNotifications notification, id argument) {
        [accessibility_notifications addObject:@{
          @"notification" : @(notification),
          @"argument" : argument ? argument : [NSNull null],
        }];
      };
  __block auto bridge =
      std::make_unique<flutter::AccessibilityBridge>(/*view_controller=*/mockFlutterViewController,
                                                     /*platform_view=*/platform_view.get(),
                                                     /*platform_views_controller=*/nil,
                                                     /*ios_delegate=*/std::move(ios_delegate));

  flutter::CustomAccessibilityActionUpdates actions;
  flutter::SemanticsNodeUpdates first_update;

  flutter::SemanticsNode node_one;
  node_one.id = 1;
  node_one.label = "route1";
  node_one.flags.hasImplicitScrolling = true;
  node_one.scrollPosition = 0.0;
  first_update[node_one.id] = node_one;
  flutter::SemanticsNode root_node;
  root_node.id = kRootNodeId;
  root_node.label = "root";
  root_node.childrenInTraversalOrder = {1};
  root_node.childrenInHitTestOrder = {1};
  first_update[root_node.id] = root_node;
  bridge->UpdateSemantics(/*nodes=*/first_update, /*actions=*/actions);

  // The first update will trigger a scroll announcement, but we are not interested in it.
  [accessibility_notifications removeAllObjects];

  // Simulates the focusing on the node 1.
  bridge->AccessibilityObjectDidBecomeFocused(1);

  flutter::SemanticsNodeUpdates second_update;
  // Simulates the scrolling on the node 1.
  flutter::SemanticsNode new_node_one;
  new_node_one.id = 1;
  new_node_one.label = "route1";
  new_node_one.flags.hasImplicitScrolling = true;
  new_node_one.scrollPosition = 1.0;
  second_update[new_node_one.id] = new_node_one;
  bridge->UpdateSemantics(/*nodes=*/second_update, /*actions=*/actions);
  SemanticsObject* focusObject = accessibility_notifications[0][@"argument"];
  // Make sure refocus event is sent with the nativeAccessibility of node_one
  // which is a FlutterSemanticsScrollView.
  XCTAssertTrue([focusObject isKindOfClass:[FlutterSemanticsScrollView class]]);
  XCTAssertEqual([accessibility_notifications[0][@"notification"] unsignedIntValue],
                 UIAccessibilityPageScrolledNotification);
}

- (void)testAnnouncesIgnoresRouteChangesWhenModal {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  id mockFlutterView = OCMClassMock([FlutterView class]);
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  StubLoadedView(mockFlutterViewController, mockFlutterView);
  std::string label = "some label";

  NSMutableArray<NSDictionary<NSString*, id>*>* accessibility_notifications =
      [[NSMutableArray alloc] init];
  auto ios_delegate = std::make_unique<flutter::MockIosDelegate>();
  ios_delegate->on_PostAccessibilityNotification_ =
      [accessibility_notifications](UIAccessibilityNotifications notification, id argument) {
        [accessibility_notifications addObject:@{
          @"notification" : @(notification),
          @"argument" : argument ? argument : [NSNull null],
        }];
      };
  ios_delegate->result_IsFlutterViewControllerPresentingModalViewController_ = true;
  __block auto bridge =
      std::make_unique<flutter::AccessibilityBridge>(/*view_controller=*/mockFlutterViewController,
                                                     /*platform_view=*/platform_view.get(),
                                                     /*platform_views_controller=*/nil,
                                                     /*ios_delegate=*/std::move(ios_delegate));

  flutter::CustomAccessibilityActionUpdates actions;
  flutter::SemanticsNodeUpdates nodes;

  flutter::SemanticsNode route_node;
  route_node.id = 1;
  route_node.flags.scopesRoute = true;
  route_node.flags.namesRoute = true;
  route_node.label = "route";
  nodes[route_node.id] = route_node;
  flutter::SemanticsNode root_node;
  root_node.id = kRootNodeId;
  root_node.label = label;
  root_node.childrenInTraversalOrder = {1};
  root_node.childrenInHitTestOrder = {1};
  nodes[root_node.id] = root_node;
  bridge->UpdateSemantics(/*nodes=*/nodes, /*actions=*/actions);

  XCTAssertEqual([accessibility_notifications count], 0ul);
}

- (void)testAnnouncesIgnoresLayoutChangeWhenModal {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  id mockFlutterView = OCMClassMock([FlutterView class]);
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  StubLoadedView(mockFlutterViewController, mockFlutterView);

  NSMutableArray<NSDictionary<NSString*, id>*>* accessibility_notifications =
      [[NSMutableArray alloc] init];
  auto ios_delegate = std::make_unique<flutter::MockIosDelegate>();
  ios_delegate->on_PostAccessibilityNotification_ =
      [accessibility_notifications](UIAccessibilityNotifications notification, id argument) {
        [accessibility_notifications addObject:@{
          @"notification" : @(notification),
          @"argument" : argument ? argument : [NSNull null],
        }];
      };
  ios_delegate->result_IsFlutterViewControllerPresentingModalViewController_ = true;
  __block auto bridge =
      std::make_unique<flutter::AccessibilityBridge>(/*view_controller=*/mockFlutterViewController,
                                                     /*platform_view=*/platform_view.get(),
                                                     /*platform_views_controller=*/nil,
                                                     /*ios_delegate=*/std::move(ios_delegate));

  flutter::CustomAccessibilityActionUpdates actions;
  flutter::SemanticsNodeUpdates nodes;

  flutter::SemanticsNode child_node;
  child_node.id = 1;
  child_node.label = "child_node";
  nodes[child_node.id] = child_node;
  flutter::SemanticsNode root_node;
  root_node.id = kRootNodeId;
  root_node.label = "root";
  root_node.childrenInTraversalOrder = {1};
  root_node.childrenInHitTestOrder = {1};
  nodes[root_node.id] = root_node;
  bridge->UpdateSemantics(/*nodes=*/nodes, /*actions=*/actions);

  // Removes child_node to simulate a layout change.
  flutter::SemanticsNodeUpdates new_nodes;
  flutter::SemanticsNode new_root_node;
  new_root_node.id = kRootNodeId;
  new_root_node.label = "root";
  new_nodes[new_root_node.id] = new_root_node;
  bridge->UpdateSemantics(/*nodes=*/new_nodes, /*actions=*/actions);

  XCTAssertEqual([accessibility_notifications count], 0ul);
}

- (void)testAnnouncesIgnoresScrollChangeWhenModal {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  id mockFlutterView = OCMClassMock([FlutterView class]);
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  StubLoadedView(mockFlutterViewController, mockFlutterView);

  NSMutableArray<NSDictionary<NSString*, id>*>* accessibility_notifications =
      [[NSMutableArray alloc] init];
  auto ios_delegate = std::make_unique<flutter::MockIosDelegate>();
  ios_delegate->on_PostAccessibilityNotification_ =
      [accessibility_notifications](UIAccessibilityNotifications notification, id argument) {
        [accessibility_notifications addObject:@{
          @"notification" : @(notification),
          @"argument" : argument ? argument : [NSNull null],
        }];
      };
  ios_delegate->result_IsFlutterViewControllerPresentingModalViewController_ = true;
  __block auto bridge =
      std::make_unique<flutter::AccessibilityBridge>(/*view_controller=*/mockFlutterViewController,
                                                     /*platform_view=*/platform_view.get(),
                                                     /*platform_views_controller=*/nil,
                                                     /*ios_delegate=*/std::move(ios_delegate));

  flutter::CustomAccessibilityActionUpdates actions;
  flutter::SemanticsNodeUpdates nodes;

  flutter::SemanticsNode root_node;
  root_node.id = kRootNodeId;
  root_node.label = "root";
  root_node.scrollPosition = 1;
  nodes[root_node.id] = root_node;
  bridge->UpdateSemantics(/*nodes=*/nodes, /*actions=*/actions);

  // Removes child_node to simulate a layout change.
  flutter::SemanticsNodeUpdates new_nodes;
  flutter::SemanticsNode new_root_node;
  new_root_node.id = kRootNodeId;
  new_root_node.label = "root";
  new_root_node.scrollPosition = 2;
  new_nodes[new_root_node.id] = new_root_node;
  bridge->UpdateSemantics(/*nodes=*/new_nodes, /*actions=*/actions);

  XCTAssertEqual([accessibility_notifications count], 0ul);
}

- (void)testAccessibilityMessageAfterDeletion {
  flutter::MockDelegate mock_delegate;
  auto thread = std::make_unique<fml::Thread>("AccessibilityBridgeTest");
  auto thread_task_runner = thread->GetTaskRunner();
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  id messenger = OCMProtocolMock(@protocol(FlutterBinaryMessenger));
  id engine = OCMClassMock([FlutterEngine class]);
  id flutterViewController = OCMClassMock([FlutterViewController class]);

  OCMStub([flutterViewController engine]).andReturn(engine);
  OCMStub([engine binaryMessenger]).andReturn(messenger);
  FlutterBinaryMessengerConnection connection = 123;
  OCMStub([messenger setMessageHandlerOnChannel:@"flutter/accessibility"
                           binaryMessageHandler:[OCMArg any]])
      .andReturn(connection);

  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  fml::AutoResetWaitableEvent latch;
  thread_task_runner->PostTask([&] {
    platform_view->SetOwnerViewController(flutterViewController);
    auto bridge =
        std::make_unique<flutter::AccessibilityBridge>(/*view=*/nil,
                                                       /*platform_view=*/platform_view.get(),
                                                       /*platform_views_controller=*/nil);
    XCTAssertTrue(bridge.get());
    OCMVerify([messenger setMessageHandlerOnChannel:@"flutter/accessibility"
                               binaryMessageHandler:[OCMArg isNotNil]]);
    bridge.reset();
    latch.Signal();
  });
  latch.Wait();
  OCMVerify([messenger cleanUpConnection:connection]);
  [engine stopMocking];
}

- (void)testFlutterSemanticsScrollViewManagedObjectLifecycleCorrectly {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  id mockFlutterView = OCMClassMock([FlutterView class]);
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  StubLoadedView(mockFlutterViewController, mockFlutterView);

  auto ios_delegate = std::make_unique<flutter::MockIosDelegate>();
  __block auto bridge =
      std::make_unique<flutter::AccessibilityBridge>(/*view_controller=*/mockFlutterViewController,
                                                     /*platform_view=*/platform_view.get(),
                                                     /*platform_views_controller=*/nil,
                                                     /*ios_delegate=*/std::move(ios_delegate));

  FlutterSemanticsScrollView* flutterSemanticsScrollView;
  @autoreleasepool {
    FlutterScrollableSemanticsObject* semanticsObject =
        [[FlutterScrollableSemanticsObject alloc] initWithBridge:bridge->GetWeakPtr() uid:1234];

    flutterSemanticsScrollView = semanticsObject.nativeAccessibility;
  }
  XCTAssertTrue(flutterSemanticsScrollView);
  // If the _semanticsObject is not a weak pointer this (or any other method on
  // flutterSemanticsScrollView) will cause an EXC_BAD_ACCESS.
  XCTAssertFalse([flutterSemanticsScrollView isAccessibilityElement]);
}

- (void)testPlatformViewDestructorDoesNotCallSemanticsAPIs {
  class TestDelegate : public flutter::MockDelegate {
   public:
    void OnPlatformViewSetSemanticsEnabled(bool enabled) override { set_semantics_enabled_calls++; }
    int set_semantics_enabled_calls = 0;
  };

  TestDelegate test_delegate;
  auto thread = std::make_unique<fml::Thread>("AccessibilityBridgeTest");
  auto thread_task_runner = thread->GetTaskRunner();
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);

  fml::AutoResetWaitableEvent latch;
  thread_task_runner->PostTask([&] {
    auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
        /*delegate=*/test_delegate,
        /*platform_views_controller=*/nil,
        /*task_runners=*/runners,
        /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());

    id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
    FlutterPlatformViewsController* flutterPlatformViewsController =
        [[FlutterPlatformViewsController alloc] init];

    OCMStub([mockFlutterViewController platformViewsController])
        .andReturn(flutterPlatformViewsController);
    platform_view->SetOwnerViewController(mockFlutterViewController);

    platform_view->SetSemanticsEnabled(true);
    XCTAssertNotEqual(test_delegate.set_semantics_enabled_calls, 0);

    // Deleting PlatformViewIOS should not call OnPlatformViewSetSemanticsEnabled
    test_delegate.set_semantics_enabled_calls = 0;
    platform_view.reset();
    XCTAssertEqual(test_delegate.set_semantics_enabled_calls, 0);

    latch.Signal();
  });
  latch.Wait();
}

- (void)testResetsAccessibilityElementsOnHotRestart {
  flutter::MockDelegate mock_delegate;
  auto thread = std::make_unique<fml::Thread>("AccessibilityBridgeTest");
  auto thread_task_runner = thread->GetTaskRunner();
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  UIView* flutterView = [[UIView alloc] init];
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  OCMStub([mockFlutterViewController viewIfLoaded]).andReturn(flutterView);

  fml::AutoResetWaitableEvent latch;
  thread_task_runner->PostTask([&] {
    auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
        /*delegate=*/mock_delegate,
        /*platform_views_controller=*/nil,
        /*task_runners=*/runners,
        /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());

    platform_view->SetOwnerViewController(mockFlutterViewController);
    platform_view->SetSemanticsEnabled(true);
    platform_view->SetSemanticsTreeEnabled(true);

    UpdateRootSemantics(platform_view->GetAccessibilityBridge(), "hot restart");
    XCTAssertNotNil(flutterView.accessibilityElements);

    platform_view->OnPreEngineRestart();
    XCTAssertNil(flutterView.accessibilityElements);

    latch.Signal();
  });
  latch.Wait();
}

- (void)testWeakViewController {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());

  std::unique_ptr<flutter::AccessibilityBridge> bridge;
  @autoreleasepool {
    id mockFlutterView = OCMClassMock([FlutterView class]);
    id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
    StubLoadedView(mockFlutterViewController, mockFlutterView);

    bridge = std::make_unique<flutter::AccessibilityBridge>(
        /*view_controller=*/mockFlutterViewController,
        /*platform_view=*/platform_view.get(),
        /*platform_views_controller=*/nil);
    XCTAssertTrue(bridge.get());
    XCTAssertNotNil(bridge->view());
  }
  XCTAssertNil(bridge->view());
}

- (void)testSemanticsObjectAndContainerAccessAfterBridgeDestruction {
  flutter::MockDelegate mock_delegate;
  auto thread_task_runner = CreateNewThread("AccessibilityBridgeTest");
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());
  id mockEngine = OCMClassMock([FlutterEngine class]);
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  FlutterView* flutterView = [[FlutterView alloc] initWithDelegate:mockEngine
                                                            opaque:YES
                                                   enableWideGamut:NO];
  OCMStub([mockFlutterViewController view]).andReturn(flutterView);
  // `~AccessibilityBridge` calls `clearState`, which reads `viewIfLoaded` on the view
  // controller; stub it so `bridge.reset()` below doesn't hit an unstubbed selector.
  OCMStub([mockFlutterViewController viewIfLoaded]).andReturn(flutterView);

  auto bridge = std::make_unique<flutter::AccessibilityBridge>(
      /*view_controller=*/mockFlutterViewController,
      /*platform_view=*/platform_view.get(),
      /*platform_views_controller=*/nil);

  flutter::SemanticsNodeUpdates nodes;
  flutter::SemanticsNode root_node;
  root_node.id = kRootNodeId;
  root_node.label = "root";
  root_node.childrenInTraversalOrder = {1};
  root_node.childrenInHitTestOrder = {1};

  flutter::SemanticsNode child_node;
  child_node.id = 1;
  child_node.label = "child";
  nodes[root_node.id] = root_node;
  nodes[child_node.id] = child_node;

  flutter::CustomAccessibilityActionUpdates actions;
  bridge->UpdateSemantics(/*nodes=*/nodes, /*actions=*/actions);

  NSArray* accessibilityElements = flutterView.accessibilityElements;
  XCTAssertEqual([accessibilityElements count], 1u);
  SemanticsObjectContainer* rootContainer = accessibilityElements[0];
  XCTAssertNotNil(rootContainer);
  SemanticsObject* rootObject = rootContainer.semanticsObject;
  XCTAssertNotNil(rootObject);

  // Destroy the AccessibilityBridge instance. VoiceOver runtime may still hold references
  // to SemanticsObject and SemanticsObjectContainer.
  bridge.reset();

  XCTAssertNil([rootContainer accessibilityContainer]);

  // Verify calling actions, geometry, and hit-testing methods post-destruction does not crash
  // or access freed memory.
  XCTAssertFalse([rootObject accessibilityActivate]);
  XCTAssertTrue(CGPointEqualToPoint([rootObject accessibilityActivationPoint], CGPointZero));
  XCTAssertTrue(CGRectEqualToRect([rootObject accessibilityFrame], CGRectZero));
  XCTAssertNil([rootObject _accessibilityHitTest:CGPointZero withEvent:nil]);
}

- (void)testAccessibilityChannelCallbackAfterBridgeDestruction {
  flutter::MockDelegate mock_delegate;
  // PlatformViewIOS/AccessibilityBridge need to be called on the platform thread.
  // Since the platform thread and UI thread are merged; we use the test's main thread.
  fml::MessageLoop::EnsureInitializedForCurrentThread();
  auto thread_task_runner = fml::MessageLoop::GetCurrent().GetTaskRunner();
  flutter::TaskRunners runners(/*label=*/self.name.UTF8String,
                               /*platform=*/thread_task_runner,
                               /*raster=*/thread_task_runner,
                               /*ui=*/thread_task_runner,
                               /*io=*/thread_task_runner);
  auto platform_view = std::make_unique<flutter::PlatformViewIOS>(
      /*delegate=*/mock_delegate,
      /*platform_views_controller=*/nil,
      /*task_runners=*/runners,
      /*is_gpu_disabled_sync_switch=*/std::make_shared<fml::SyncSwitch>());

  id mockEngine = OCMClassMock([FlutterEngine class]);
  id mockFlutterViewController = OCMClassMock([FlutterViewController class]);
  id mockBinaryMessenger = OCMProtocolMock(@protocol(FlutterBinaryMessenger));

  OCMStub([mockFlutterViewController engine]).andReturn(mockEngine);
  OCMStub([mockEngine binaryMessenger]).andReturn(mockBinaryMessenger);

  // AccessibilityBridge destructor calls clearState, which reads viewIfLoaded on the view
  // controller. Stub it so bridge.reset() below doesn't hit an unstubbed selector.
  OCMStub([mockFlutterViewController viewIfLoaded]).andReturn(nil);

  // Prevent SetOwnerViewController from taking the attachView path, which touches the real
  // view/CALayer/IOSSurface mechanics and isn't relevant here, since we only care about the channel
  // handler.
  OCMStub([mockFlutterViewController isViewLoaded]).andReturn(NO);

  __block FlutterBinaryMessageHandler capturedHandler = nil;
  OCMStub([mockBinaryMessenger setMessageHandlerOnChannel:@"flutter/accessibility"
                                     binaryMessageHandler:[OCMArg checkWithBlock:^BOOL(id obj) {
                                       if (obj) {
                                         capturedHandler = [obj copy];
                                       }
                                       return YES;
                                     }]]);

  platform_view->SetOwnerViewController(mockFlutterViewController);

  auto bridge = std::make_unique<flutter::AccessibilityBridge>(
      /*view_controller=*/mockFlutterViewController,
      /*platform_view=*/platform_view.get(),
      /*platform_views_controller=*/nil);

  XCTAssertNotNil(capturedHandler);
  if (!capturedHandler) {
    return;
  }

  NSDictionary* event = @{@"type" : @"announce", @"data" : @{@"message" : @"test"}};
  NSData* messageData = [[FlutterStandardMessageCodec sharedInstance] encode:event];
  __block int replyCount = 0;
  FlutterBinaryReply reply = ^(NSData* response) {
    XCTAssertNil(response);
    ++replyCount;
  };

  capturedHandler(messageData, reply);
  XCTAssertEqual(replyCount, 1);

  // A message already in flight still needs a reply after bridge destruction.
  bridge.reset();
  capturedHandler(messageData, reply);
  XCTAssertEqual(replyCount, 2);
}

@end

#pragma mark - Parity with FlutterSemanticsUpdate2

namespace {

// The nodes and custom actions of one semantics update.
struct SemanticsUpdateFixture {
  std::vector<flutter::SemanticsNode> nodes;
  std::vector<flutter::CustomAccessibilityAction> actions;
};

// An accessibility bridge whose view has a frame and is in a window.
struct ParityBridgeFixture : BridgeFixture {
  explicit ParityBridgeFixture(const std::string& name) : BridgeFixture(name) {
    AddViewToWindow(CGRectMake(0, 0, 400, 800));
  }
};

flutter::SemanticsTristate ToSemanticsTristate(FlutterTristate state) {
  switch (state) {
    case kFlutterTristateNone:
      return flutter::SemanticsTristate::kNone;
    case kFlutterTristateTrue:
      return flutter::SemanticsTristate::kTrue;
    case kFlutterTristateFalse:
      return flutter::SemanticsTristate::kFalse;
  }
  return flutter::SemanticsTristate::kNone;
}

flutter::SemanticsCheckState ToSemanticsCheckState(FlutterCheckState state) {
  switch (state) {
    case kFlutterCheckStateNone:
      return flutter::SemanticsCheckState::kNone;
    case kFlutterCheckStateTrue:
      return flutter::SemanticsCheckState::kTrue;
    case kFlutterCheckStateFalse:
      return flutter::SemanticsCheckState::kFalse;
    case kFlutterCheckStateMixed:
      return flutter::SemanticsCheckState::kMixed;
  }
  return flutter::SemanticsCheckState::kNone;
}

flutter::SemanticsNode ToSemanticsNode(const FlutterSemanticsNode2& source) {
  flutter::SemanticsNode node;
  node.id = source.id;
  const FlutterSemanticsFlags& flags = *source.flags2;
  node.flags = {
      .isChecked = ToSemanticsCheckState(flags.is_checked),
      .isSelected = ToSemanticsTristate(flags.is_selected),
      .isEnabled = ToSemanticsTristate(flags.is_enabled),
      .isToggled = ToSemanticsTristate(flags.is_toggled),
      .isExpanded = ToSemanticsTristate(flags.is_expanded),
      .isRequired = ToSemanticsTristate(flags.is_required),
      .isFocused = ToSemanticsTristate(flags.is_focused),
      .isButton = flags.is_button,
      .isTextField = flags.is_text_field,
      .isInMutuallyExclusiveGroup = flags.is_in_mutually_exclusive_group,
      .isHeader = flags.is_header,
      .isObscured = flags.is_obscured,
      .scopesRoute = flags.scopes_route,
      .namesRoute = flags.names_route,
      .isHidden = flags.is_hidden,
      .isImage = flags.is_image,
      .isLiveRegion = flags.is_live_region,
      .hasImplicitScrolling = flags.has_implicit_scrolling,
      .isMultiline = flags.is_multiline,
      .isReadOnly = flags.is_read_only,
      .isLink = flags.is_link,
      .isSlider = flags.is_slider,
      .isKeyboardKey = flags.is_keyboard_key,
      .isAccessibilityFocusBlocked = flags.is_accessibility_focus_blocked,
  };
  node.actions = source.actions;
  node.textSelectionBase = source.text_selection_base;
  node.textSelectionExtent = source.text_selection_extent;
  node.scrollChildren = source.scroll_child_count;
  node.scrollIndex = source.scroll_index;
  node.scrollPosition = source.scroll_position;
  node.scrollExtentMax = source.scroll_extent_max;
  node.scrollExtentMin = source.scroll_extent_min;
  node.label = source.label;
  node.hint = source.hint;
  node.value = source.value;
  node.increasedValue = source.increased_value;
  node.decreasedValue = source.decreased_value;
  node.tooltip = source.tooltip;
  node.identifier = source.identifier;
  node.textDirection = source.text_direction;
  node.rect =
      SkRect::MakeLTRB(source.rect.left, source.rect.top, source.rect.right, source.rect.bottom);
  const FlutterTransformation& transform = source.transform;
  node.transform = SkM44(SkMatrix::MakeAll(transform.scaleX, transform.skewX, transform.transX,
                                           transform.skewY, transform.scaleY, transform.transY,
                                           transform.pers0, transform.pers1, transform.pers2));
  node.childrenInTraversalOrder.assign(source.children_in_traversal_order,
                                       source.children_in_traversal_order + source.child_count);
  node.childrenInHitTestOrder.assign(source.children_in_hit_test_order,
                                     source.children_in_hit_test_order + source.child_count);
  node.customAccessibilityActions.assign(
      source.custom_accessibility_actions,
      source.custom_accessibility_actions + source.custom_accessibility_actions_count);
  node.platformViewId = static_cast<int32_t>(source.platform_view_id);
  node.headingLevel = source.heading_level;
  return node;
}

// Converts `nodes` and `actions` to a `FlutterSemanticsUpdate2`, as the engine does for embedders,
// and converts the result back.
//
// `AccessibilityBridge` has no entry point that takes a `FlutterSemanticsUpdate2`.
// This function gives the tests the nodes that such an entry point would receive.
// It does not convert string attributes back.
void ConvertThroughEmbedderUpdate(const flutter::SemanticsNodeUpdates& nodes,
                                  const flutter::CustomAccessibilityActionUpdates& actions,
                                  flutter::SemanticsNodeUpdates* converted_nodes,
                                  flutter::CustomAccessibilityActionUpdates* converted_actions) {
  flutter::EmbedderSemanticsUpdate2 update(flutter::kFlutterImplicitViewId, nodes, actions);
  for (size_t i = 0; i < update.get()->node_count; i++) {
    flutter::SemanticsNode node = ToSemanticsNode(*update.get()->nodes[i]);
    (*converted_nodes)[node.id] = node;
  }
  for (size_t i = 0; i < update.get()->custom_action_count; i++) {
    const FlutterSemanticsCustomAction2& source = *update.get()->custom_actions[i];
    flutter::CustomAccessibilityAction action;
    action.id = source.id;
    action.overrideId = static_cast<int32_t>(source.override_action);
    action.label = source.label;
    action.hint = source.hint;
    (*converted_actions)[action.id] = action;
  }
}

// Returns a description of an accessibility container that does not depend on object addresses.
NSString* DescribeContainer(id container) {
  if (!container) {
    return @"nil";
  }
  if ([container isKindOfClass:[SemanticsObjectContainer class]]) {
    return [NSString stringWithFormat:@"container(%d)",
                                      ((SemanticsObjectContainer*)container).semanticsObject.uid];
  }
  if ([container isKindOfClass:[FlutterSemanticsScrollView class]]) {
    return [NSString stringWithFormat:@"scrollView(%d)",
                                      ((FlutterSemanticsScrollView*)container).semanticsObject.uid];
  }
  return NSStringFromClass([container class]);
}

NSString* DescribeChildren(NSArray<SemanticsObject*>* children) {
  if (!children) {
    return @"nil";
  }
  NSMutableArray<NSString*>* ids = [[NSMutableArray alloc] init];
  for (SemanticsObject* child in children) {
    [ids addObject:[NSString stringWithFormat:@"%d", child.uid]];
  }
  return [NSString stringWithFormat:@"[%@]", [ids componentsJoinedByString:@","]];
}

// Appends a line for `object`, and for each of its descendants in traversal order, to `lines`.
//
// Each line has the state of one object that UIKit can observe.
//
// The container is the one that UIKit reads from the object's native accessibility object. A
// scrollable object that has no children is not a container, and asserts if asked for one.
void AppendSnapshot(SemanticsObject* object, NSMutableArray<NSString*>* lines) {
  NSMutableArray<NSString*>* actionNames = [[NSMutableArray alloc] init];
  for (UIAccessibilityCustomAction* action in object.accessibilityCustomActions) {
    [actionNames addObject:action.name];
  }
  CGRect frame = object.accessibilityFrame;
  id native = object.nativeAccessibility;
  NSString* scroll = @"none";
  if ([native isKindOfClass:[UIScrollView class]]) {
    UIScrollView* scrollView = (UIScrollView*)native;
    scroll = [NSString stringWithFormat:@"{%.2f, %.2f, %.2f, %.2f}", scrollView.contentOffset.x,
                                        scrollView.contentOffset.y, scrollView.contentSize.width,
                                        scrollView.contentSize.height];
  }
  NSString* text = @"none";
  if ([object isKindOfClass:[TextInputSemanticsObject class]]) {
    text =
        [NSString stringWithFormat:@"{focused=%d secure=%d}", object.accessibilityElementIsFocused,
                                   [(id<UITextInputTraits>)object isSecureTextEntry]];
  }
  [lines
      addObject:[NSString
                    stringWithFormat:@"uid=%d class=%@ native=%@ container=%@ element=%d "
                                     @"label=%@ value=%@ hint=%@ traits=0x%llx "
                                     @"frame={%.2f, %.2f, %.2f, %.2f} identifier=%@ "
                                     @"language=%@ actions=[%@] children=%@ hitTest=%@ scroll=%@ "
                                     @"respondsToUserInteraction=%d canBecomeFocused=%d text=%@",
                                     object.uid, NSStringFromClass([object class]),
                                     native == object ? @"self" : NSStringFromClass([native class]),
                                     DescribeContainer([native accessibilityContainer]),
                                     object.isAccessibilityElement, object.accessibilityLabel,
                                     object.accessibilityValue, object.accessibilityHint,
                                     (unsigned long long)object.accessibilityTraits, frame.origin.x,
                                     frame.origin.y, frame.size.width, frame.size.height,
                                     object.accessibilityIdentifier, object.accessibilityLanguage,
                                     [actionNames componentsJoinedByString:@","],
                                     DescribeChildren(object.children),
                                     DescribeChildren(object.childrenInHitTestOrder), scroll,
                                     object.accessibilityRespondsToUserInteraction,
                                     ((id<UIFocusItem>)object).canBecomeFocused, text]];
  for (SemanticsObject* child in object.children) {
    AppendSnapshot(child, lines);
  }
}

// Returns a line for each semantics object in the tree installed on `view`.
NSArray<NSString*>* SnapshotTree(UIView* view) {
  NSMutableArray<NSString*>* lines = [[NSMutableArray alloc] init];
  if (view.accessibilityElements.count > 0) {
    AppendSnapshot(RootSemanticsObject(view), lines);
  }
  return lines;
}

// Performs on `object`, and on each of its descendants, the actions that an assistive technology
// can perform. Appends a line for each object to `lines`.
void AppendInteractions(SemanticsObject* object, NSMutableArray<NSString*>* lines) {
  [object accessibilityElementDidBecomeFocused];
  // A text field is not activated. Activating one makes UIKit load its accessibility support,
  // which takes seconds, and changes the traits and values that UIKit gives to every later test
  // in the process.
  BOOL activated = NO;
  if (![object isKindOfClass:[TextInputSemanticsObject class]]) {
    activated = [object accessibilityActivate];
  }
  [object accessibilityIncrement];
  [object accessibilityDecrement];
  for (UIAccessibilityCustomAction* action in object.accessibilityCustomActions) {
    [object onCustomAccessibilityAction:(FlutterCustomAccessibilityAction*)action];
  }
  [object accessibilityElementDidLoseFocus];
  [lines addObject:[NSString stringWithFormat:@"uid=%d activated=%d", object.uid, activated]];
  for (SemanticsObject* child in object.children) {
    AppendInteractions(child, lines);
  }
}

// Interacts with each semantics object in the tree of `fixture`.
//
// Returns a line for each object, then a line for each semantics action that the bridge dispatched
// to the framework.
NSArray<NSString*>* InteractWithTree(ParityBridgeFixture& fixture) {
  NSMutableArray<NSString*>* lines = [[NSMutableArray alloc] init];
  if (fixture.view.accessibilityElements.count > 0) {
    AppendInteractions(RootSemanticsObject(fixture.view), lines);
  }
  [lines addObjectsFromArray:fixture.delegate.dispatched_actions];
  return lines;
}

// Returns a line for each notification in `notifications`.
//
// Arguments that are semantics objects are described by their node IDs, so that the notifications
// of two bridges can be compared.
NSArray<NSString*>* DescribeNotifications(NSArray<NSDictionary<NSString*, id>*>* notifications) {
  NSMutableArray<NSString*>* lines = [[NSMutableArray alloc] init];
  for (NSDictionary<NSString*, id>* notification in notifications) {
    id argument = notification[@"argument"];
    NSString* description;
    if (argument == [NSNull null]) {
      description = @"nil";
    } else if ([argument isKindOfClass:[NSString class]]) {
      description = [NSString stringWithFormat:@"string(%@)", argument];
    } else if ([argument isKindOfClass:[NSAttributedString class]]) {
      description = [NSString
          stringWithFormat:@"attributedString(%@)", [(NSAttributedString*)argument string]];
    } else if ([argument isKindOfClass:[SemanticsObject class]]) {
      description = [NSString stringWithFormat:@"object(%d)", ((SemanticsObject*)argument).uid];
    } else {
      description = DescribeContainer(argument);
    }
    [lines addObject:[NSString stringWithFormat:@"notification=%@ argument=%@",
                                                notification[@"notification"], description]];
  }
  return lines;
}

// Returns a node with a label and a rect that depends only on `id`.
SemanticsNodeBuilder LabeledNode(int32_t id, std::string label) {
  return SemanticsNodeBuilder(id).Label(std::move(label)).Rect(0, 30 * id, 200, 30);
}

}  // namespace

// Tests that the accessibility tree is the same for a semantics update from the engine, and for
// the same update converted to the embedder API's `FlutterSemanticsUpdate2`.
@interface AccessibilityBridgeParityTest : XCTestCase
@end

@implementation AccessibilityBridgeParityTest

// Sends each update to two bridges: to the first as it is, and to the second after converting it
// to a `FlutterSemanticsUpdate2` and back.
//
// Verifies after each update that both bridges have the same tree, and have posted the same
// notifications. Verifies after the last update that both bridges respond in the same way to
// interactions with each object, and that the trees are still the same afterwards.
- (void)checkParityForUpdates:(std::vector<SemanticsUpdateFixture>)updates {
  ParityBridgeFixture direct(self.name.UTF8String);
  ParityBridgeFixture converted(self.name.UTF8String);
  for (size_t i = 0; i < updates.size(); i++) {
    flutter::SemanticsNodeUpdates nodes;
    for (const flutter::SemanticsNode& node : updates[i].nodes) {
      nodes[node.id] = node;
    }
    flutter::CustomAccessibilityActionUpdates actions;
    for (const flutter::CustomAccessibilityAction& action : updates[i].actions) {
      actions[action.id] = action;
    }
    flutter::SemanticsNodeUpdates convertedNodes;
    flutter::CustomAccessibilityActionUpdates convertedActions;
    ConvertThroughEmbedderUpdate(nodes, actions, &convertedNodes, &convertedActions);

    direct.bridge->UpdateSemantics(/*nodes=*/nodes, /*actions=*/actions);
    converted.bridge->UpdateSemantics(/*nodes=*/convertedNodes, /*actions=*/convertedActions);

    NSArray<NSString*>* directTree = SnapshotTree(direct.view);
    XCTAssertGreaterThan(directTree.count, 0u, @"Update %zu left no tree to compare.", i);
    XCTAssertEqualObjects(SnapshotTree(converted.view), directTree,
                          @"The trees differ after update %zu.", i);
    XCTAssertEqualObjects(DescribeNotifications(converted.notifications),
                          DescribeNotifications(direct.notifications),
                          @"The notifications differ after update %zu.", i);
  }

  XCTAssertEqualObjects(InteractWithTree(converted), InteractWithTree(direct),
                        @"The interactions differ.");
  XCTAssertEqualObjects(SnapshotTree(converted.view), SnapshotTree(direct.view),
                        @"The trees differ after the interactions.");
}

- (void)testSnapshotsOfDifferentTreesDiffer {
  ParityBridgeFixture first(self.name.UTF8String);
  ParityBridgeFixture second(self.name.UTF8String);
  ParityBridgeFixture third(self.name.UTF8String);
  flutter::SemanticsNode root =
      SemanticsNodeBuilder(kRootNodeId).Rect(0, 0, 400, 800).Children({1}).Build();
  UpdateSemantics(first.bridge.get(), {root, LabeledNode(1, "one").Build()});
  UpdateSemantics(second.bridge.get(), {root, LabeledNode(1, "one").Build()});
  UpdateSemantics(third.bridge.get(), {root, LabeledNode(1, "another").Build()});

  NSArray<NSString*>* firstTree = SnapshotTree(first.view);
  XCTAssertEqual(firstTree.count, 2u);
  XCTAssertEqualObjects(SnapshotTree(second.view), firstTree);
  XCTAssertNotEqualObjects(SnapshotTree(third.view), firstTree);
}

- (void)testParityOfFlags {
  using flutter::SemanticsCheckState;
  using flutter::SemanticsTristate;
  std::vector<flutter::SemanticsFlags> flagSets = {
      {},
      {.isChecked = SemanticsCheckState::kTrue},
      {.isChecked = SemanticsCheckState::kFalse},
      {.isChecked = SemanticsCheckState::kMixed},
      {.isSelected = SemanticsTristate::kTrue},
      {.isSelected = SemanticsTristate::kFalse},
      {.isEnabled = SemanticsTristate::kTrue},
      {.isEnabled = SemanticsTristate::kFalse},
      {.isToggled = SemanticsTristate::kTrue},
      {.isToggled = SemanticsTristate::kFalse},
      {.isExpanded = SemanticsTristate::kTrue},
      {.isRequired = SemanticsTristate::kTrue},
      {.isFocused = SemanticsTristate::kTrue},
      {.isFocused = SemanticsTristate::kTrue, .isTextField = true},
      {.isButton = true},
      {.isTextField = true},
      {.isChecked = SemanticsCheckState::kTrue, .isInMutuallyExclusiveGroup = true},
      {.isHeader = true},
      {.isTextField = true, .isObscured = true},
      {.isHidden = true},
      {.isImage = true},
      {.isLiveRegion = true},
      {.hasImplicitScrolling = true},
      {.isMultiline = true},
      {.isTextField = true, .isReadOnly = true},
      {.isLink = true},
      {.isSlider = true},
      {.isKeyboardKey = true},
      {.isAccessibilityFocusBlocked = true},
      {.isSelected = SemanticsTristate::kTrue, .isButton = true},
      {.isEnabled = SemanticsTristate::kFalse, .isToggled = SemanticsTristate::kTrue},
      {.isHeader = true, .isLink = true},
  };

  // Each update has one node for each set of flags.
  // In the second update each node has the flags that the next node had in the first update, so
  // that every node changes its flags.
  std::vector<SemanticsUpdateFixture> updates;
  for (size_t shift = 0; shift < 2; shift++) {
    SemanticsUpdateFixture update;
    std::vector<int32_t> children;
    for (size_t i = 0; i < flagSets.size(); i++) {
      int32_t id = static_cast<int32_t>(i) + 1;
      children.push_back(id);
      update.nodes.push_back(LabeledNode(id, "node " + std::to_string(id))
                                 .Flags(flagSets[(i + shift) % flagSets.size()])
                                 .Actions({flutter::SemanticsAction::kTap})
                                 .Build());
    }
    update.nodes.push_back(
        SemanticsNodeBuilder(kRootNodeId).Rect(0, 0, 400, 800).Children(children).Build());
    updates.push_back(update);
  }
  [self checkParityForUpdates:updates];
}

// A `FlutterSemanticsNode2` has a 3x3 transform. Composing the 3x3 transforms of a node and its
// ancestor gives a different result from composing their 4x4 transforms when both rotate out of
// the plane, so the nodes with perspective or a rotation about the y axis have no such ancestor.
- (void)testParityOfGeometry {
  SkM44 perspective;
  perspective.setRC(3, 0, 0.001f);
  SemanticsUpdateFixture first;
  first.nodes = {
      SemanticsNodeBuilder(kRootNodeId)
          .Rect(0, 0, 800, 1600)
          .Transform(SkM44::Scale(2, 2, 1))
          .Children({1, 3, 4})
          .Build(),
      SemanticsNodeBuilder(1)
          .Label("translated and scaled")
          .Rect(10, 20, 300, 400)
          .Transform(SkM44::Translate(5, 7) * SkM44::Scale(0.5, 0.5, 1))
          .Children({2})
          .Build(),
      SemanticsNodeBuilder(2)
          .Label("rotated")
          .Rect(0, 0, 100, 50)
          .Transform(SkM44::Translate(100, 0) * SkM44::Rotate({0, 0, 1}, M_PI_2))
          .Build(),
      SemanticsNodeBuilder(3)
          .Label("perspective")
          .Rect(20, 500, 200, 100)
          .Transform(perspective)
          .Build(),
      SemanticsNodeBuilder(4)
          .Label("rotated about the y axis")
          .Rect(220, 500, 100, 100)
          .Transform(SkM44::Rotate({0, 1, 0}, 0.6f))
          .Build(),
  };
  // The second update moves node 1, which changes the layout.
  SemanticsUpdateFixture second;
  second.nodes = {
      SemanticsNodeBuilder(1)
          .Label("translated and scaled")
          .Rect(10, 20, 300, 400)
          .Transform(SkM44::Translate(50, 70) * SkM44::Scale(0.5, 0.5, 1))
          .Children({2})
          .Build(),
  };
  [self checkParityForUpdates:{first, second}];
}

- (void)testParityOfTreeChanges {
  flutter::SemanticsNode root =
      SemanticsNodeBuilder(kRootNodeId).Rect(0, 0, 400, 800).Children({1, 2}).Build();
  std::vector<SemanticsUpdateFixture> updates(8);
  // The first tree.
  updates[0].nodes = {
      root,
      LabeledNode(1, "one").Children({3}).Build(),
      LabeledNode(2, "two").Build(),
      LabeledNode(3, "three").Build(),
  };
  // Node 2 gains a child.
  updates[1].nodes = {
      LabeledNode(2, "two").Children({4}).Build(),
      LabeledNode(4, "four").Build(),
  };
  // Node 3 is removed.
  updates[2].nodes = {LabeledNode(1, "one").Build()};
  // Node 4 moves from node 2 to node 1.
  updates[3].nodes = {
      LabeledNode(1, "one").Children({4}).Build(),
      LabeledNode(2, "two").Build(),
  };
  // Node 2 changes type. Its parent is not in the update.
  updates[4].nodes = {
      LabeledNode(2, "two").Flags({.isToggled = flutter::SemanticsTristate::kTrue}).Build(),
  };
  // The root changes, and lists children that are not in the update.
  updates[5].nodes = {
      SemanticsNodeBuilder(kRootNodeId).Label("root").Rect(0, 0, 400, 800).Children({1, 2}).Build(),
  };
  // Node 4 is removed.
  updates[6].nodes = {LabeledNode(1, "one").Build()};
  // A different node reuses the ID 4.
  updates[7].nodes = {
      LabeledNode(2, "two")
          .Flags({.isToggled = flutter::SemanticsTristate::kTrue})
          .Children({4})
          .Build(),
      LabeledNode(4, "another four").Flags({.isButton = true}).Build(),
  };
  [self checkParityForUpdates:updates];
}

- (void)testParityOfRoutes {
  std::vector<SemanticsUpdateFixture> updates(3);
  // One route.
  updates[0].nodes = {
      SemanticsNodeBuilder(kRootNodeId)
          .Rect(0, 0, 400, 800)
          .Flags({.scopesRoute = true})
          .Children({1})
          .Build(),
      LabeledNode(1, "route one")
          .Flags({.scopesRoute = true, .namesRoute = true})
          .Children({2})
          .Build(),
      LabeledNode(2, "content").Build(),
  };
  // A second route is added.
  updates[1].nodes = {
      SemanticsNodeBuilder(kRootNodeId)
          .Rect(0, 0, 400, 800)
          .Flags({.scopesRoute = true})
          .Children({1, 3})
          .Build(),
      LabeledNode(3, "route two").Flags({.scopesRoute = true, .namesRoute = true}).Build(),
  };
  // The second route is removed.
  updates[2].nodes = {
      SemanticsNodeBuilder(kRootNodeId)
          .Rect(0, 0, 400, 800)
          .Flags({.scopesRoute = true})
          .Children({1})
          .Build(),
  };
  [self checkParityForUpdates:updates];
}

- (void)testParityOfCustomActions {
  flutter::SemanticsNode root = SemanticsNodeBuilder(kRootNodeId)
                                    .Rect(0, 0, 400, 800)
                                    .Children({1, 2})
                                    .HitTestChildren({2, 1})
                                    .Build();
  std::vector<SemanticsUpdateFixture> updates(3);
  // Two nodes share an action. One action overrides a standard action.
  updates[0].nodes = {
      root,
      LabeledNode(1, "one").CustomActions({10, 11}).Build(),
      LabeledNode(2, "two").CustomActions({11, 12}).Build(),
  };
  updates[0].actions = {
      MakeCustomAction(10, "ten"),
      MakeCustomAction(11, "eleven"),
      MakeCustomAction(12, "twelve", static_cast<int32_t>(flutter::SemanticsAction::kCopy)),
  };
  // Node 1 loses an action, and the shared action has a new label.
  updates[1].nodes = {LabeledNode(1, "one").CustomActions({11}).Build()};
  updates[1].actions = {MakeCustomAction(11, "another eleven")};
  // Node 2 loses all of its actions.
  updates[2].nodes = {LabeledNode(2, "two").Build()};
  [self checkParityForUpdates:updates];
}

- (void)testParityOfScrolling {
  using flutter::SemanticsAction;
  flutter::SemanticsNode root =
      SemanticsNodeBuilder(kRootNodeId).Rect(0, 0, 400, 800).Children({1, 5}).Build();
  SemanticsNodeBuilder vertical = SemanticsNodeBuilder(1)
                                      .Label("vertical")
                                      .Rect(0, 0, 400, 400)
                                      .Flags({.hasImplicitScrolling = true})
                                      .Actions({SemanticsAction::kScrollUp})
                                      .ScrollExtentMax(600);
  // A scrollable node with no children.
  SemanticsNodeBuilder horizontal = SemanticsNodeBuilder(5)
                                        .Label("horizontal")
                                        .Rect(0, 400, 400, 100)
                                        .Flags({.hasImplicitScrolling = true})
                                        .Actions({SemanticsAction::kScrollLeft})
                                        .ScrollExtentMax(300);
  std::vector<SemanticsUpdateFixture> updates(4);
  updates[0].nodes = {
      root,
      vertical.ScrollPosition(0).Children({2, 3}).Build(),
      LabeledNode(2, "two").Build(),
      LabeledNode(3, "three").Build(),
      horizontal.ScrollPosition(0).Build(),
  };
  // Both nodes scroll, and their children do not change.
  updates[1].nodes = {
      vertical.ScrollPosition(200).Children({2, 3}).Build(),
      horizontal.ScrollPosition(100).Build(),
  };
  // The vertical node scrolls, and a different child comes into view.
  updates[2].nodes = {
      vertical.ScrollPosition(400).Children({3, 4}).Build(),
      LabeledNode(4, "four").Build(),
  };
  // The vertical node has no end.
  updates[3].nodes = {
      vertical.ScrollExtentMax(INFINITY).Children({3, 4}).Build(),
  };
  [self checkParityForUpdates:updates];
}

- (void)testParityOfValues {
  using flutter::SemanticsAction;
  flutter::SemanticsNode root = SemanticsNodeBuilder(kRootNodeId)
                                    .Rect(0, 0, 400, 800)
                                    .Children({1, 2, 3, 4, 5, 6, 7})
                                    .Build();
  flutter::SemanticsNode value = LabeledNode(1, "value").Build();
  value.value = "a value";
  value.hint = "a hint";
  flutter::SemanticsNode tooltip = LabeledNode(2, "tooltip").Build();
  tooltip.tooltip = "a tooltip";
  flutter::SemanticsNode identifier = LabeledNode(3, "identifier").Build();
  identifier.identifier = "an identifier";
  flutter::SemanticsNode heading = LabeledNode(4, "heading").Build();
  heading.headingLevel = 2;
  flutter::SemanticsNode adjustable =
      LabeledNode(5, "adjustable")
          .Flags({.isSlider = true})
          .Actions({SemanticsAction::kIncrease, SemanticsAction::kDecrease})
          .Build();
  adjustable.value = "50%";
  adjustable.increasedValue = "60%";
  adjustable.decreasedValue = "40%";
  flutter::SemanticsNode textField = LabeledNode(6, "text field")
                                         .Flags({.isTextField = true})
                                         .Actions({SemanticsAction::kTap})
                                         .Build();
  textField.value = "some text";
  // A node with a value and no label.
  flutter::SemanticsNode unlabeled = SemanticsNodeBuilder(7).Rect(0, 210, 200, 30).Build();
  unlabeled.value = "only a value";

  SemanticsUpdateFixture first;
  first.nodes = {root, value, tooltip, identifier, heading, adjustable, textField, unlabeled};
  // Each string changes, and the heading is no longer a heading.
  value.value = "another value";
  value.hint = "another hint";
  tooltip.tooltip = "another tooltip";
  identifier.identifier = "another identifier";
  heading.headingLevel = 0;
  adjustable.value = "60%";
  adjustable.increasedValue = "70%";
  adjustable.decreasedValue = "50%";
  textField.value = "some other text";
  unlabeled.value = "";
  SemanticsUpdateFixture second;
  second.nodes = {value, tooltip, identifier, heading, adjustable, textField, unlabeled};
  [self checkParityForUpdates:{first, second}];
}

@end
