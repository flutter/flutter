// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#import "flutter/shell/platform/darwin/macos/framework/Source/AccessibilityBridgeMac.h"

#import "flutter/shell/platform/darwin/common/framework/Headers/FlutterMacros.h"
#import "flutter/shell/platform/darwin/macos/framework/Source/FlutterDartProject_Internal.h"
#import "flutter/shell/platform/darwin/macos/framework/Source/FlutterEngine_Internal.h"
#import "flutter/shell/platform/darwin/macos/framework/Source/FlutterViewController_Internal.h"
#include "flutter/shell/platform/embedder/test_utils/proc_table_replacement.h"
#include "flutter/testing/autoreleasepool_test.h"
#include "flutter/testing/testing.h"

FLUTTER_ASSERT_ARC

namespace flutter::testing {

namespace {

class AccessibilityBridgeMacSpy : public AccessibilityBridgeMac {
 public:
  using AccessibilityBridgeMac::OnAccessibilityEvent;

  AccessibilityBridgeMacSpy(__weak FlutterEngine* flutter_engine,
                            __weak FlutterViewController* view_controller)
      : AccessibilityBridgeMac(flutter_engine, view_controller),
        actual_notifications([NSMutableDictionary dictionary]) {}

  NSMutableDictionary<NSAccessibilityNotificationName, id>* actual_notifications;

 private:
  void DispatchMacOSNotification(gfx::NativeViewAccessible native_node,
                                 NSAccessibilityNotificationName mac_notification) override {
    actual_notifications[mac_notification] = native_node;
  }
};

}  // namespace
}  // namespace flutter::testing

@interface AccessibilityBridgeTestViewController : FlutterViewController
- (std::shared_ptr<flutter::AccessibilityBridgeMac>)createAccessibilityBridgeWithEngine:
    (nonnull FlutterEngine*)engine;
@end

@implementation AccessibilityBridgeTestViewController
- (std::shared_ptr<flutter::AccessibilityBridgeMac>)createAccessibilityBridgeWithEngine:
    (nonnull FlutterEngine*)engine {
  return std::make_shared<flutter::testing::AccessibilityBridgeMacSpy>(engine, self);
}
@end

namespace flutter::testing {

namespace {

// Returns an engine configured for the text fixture resource configuration.
FlutterViewController* CreateTestViewController() {
  NSString* fixtures = @(testing::GetFixturesPath());
  FlutterDartProject* project = [[FlutterDartProject alloc]
      initWithAssetsPath:fixtures
             ICUDataPath:[fixtures stringByAppendingString:@"/icudtl.dat"]];
  return [[AccessibilityBridgeTestViewController alloc] initWithProject:project];
}

// Test fixture that instantiates and re-uses a single NSWindow across multiple tests.
//
// Works around: http://www.openradar.me/FB13291861
class AccessibilityBridgeMacWindowTest : public AutoreleasePoolTest {
 public:
  AccessibilityBridgeMacWindowTest() {
    if (!gWindow_) {
      gWindow_ = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 800, 600)
                                             styleMask:NSBorderlessWindowMask
                                               backing:NSBackingStoreBuffered
                                                 defer:NO];
    }
  }

  NSWindow* GetWindow() const { return gWindow_; }

 private:
  static NSWindow* gWindow_;
  FML_DISALLOW_COPY_AND_ASSIGN(AccessibilityBridgeMacWindowTest);
};

NSWindow* AccessibilityBridgeMacWindowTest::gWindow_ = nil;

// Test-specific name for AutoreleasePoolTest fixture.
using AccessibilityBridgeMacTest = AutoreleasePoolTest;

// Returns a semantics node with empty strings and no children or actions.
FlutterSemanticsNode2 CreateSemanticsNode(int32_t id,
                                          const char* label,
                                          FlutterSemanticsFlags* flags) {
  FlutterSemanticsNode2 node = {};
  node.id = id;
  node.flags2 = flags;
  // NOLINTNEXTLINE(clang-analyzer-optin.core.EnumCastOutOfRange)
  node.actions = static_cast<FlutterSemanticsAction>(0);
  node.text_selection_base = -1;
  node.text_selection_extent = -1;
  node.label = label;
  node.hint = "";
  node.value = "";
  node.increased_value = "";
  node.decreased_value = "";
  node.tooltip = "";
  node.child_count = 0;
  node.custom_accessibility_actions_count = 0;
  node.identifier = "";
  return node;
}

// Sends a semantics update for this tree, where |focused_id| is the node that
// has keyboard focus (or -1 for none):
//
//        root (0)
//        /      \
//   button (1)  button (2)
void UpdateTreeWithKeyboardFocus(AccessibilityBridgeMac& bridge, int32_t focused_id) {
  FlutterSemanticsFlags root_flags = FlutterSemanticsFlags{0};
  FlutterSemanticsNode2 root = CreateSemanticsNode(0, "root", &root_flags);
  std::vector<int32_t> children{1, 2};
  root.child_count = children.size();
  root.children_in_traversal_order = children.data();
  root.children_in_hit_test_order = children.data();
  bridge.AddFlutterSemanticsNodeUpdate(root);

  FlutterSemanticsFlags button1_flags = FlutterSemanticsFlags{
      .is_focused = focused_id == 1 ? FlutterTristate::kFlutterTristateTrue
                                    : FlutterTristate::kFlutterTristateFalse,
      .is_button = true,
  };
  bridge.AddFlutterSemanticsNodeUpdate(CreateSemanticsNode(1, "button 1", &button1_flags));

  FlutterSemanticsFlags button2_flags = FlutterSemanticsFlags{
      .is_focused = focused_id == 2 ? FlutterTristate::kFlutterTristateTrue
                                    : FlutterTristate::kFlutterTristateFalse,
      .is_button = true,
  };
  bridge.AddFlutterSemanticsNodeUpdate(CreateSemanticsNode(2, "button 2", &button2_flags));

  bridge.CommitUpdates();
}

}  // namespace

TEST_F(AccessibilityBridgeMacWindowTest, SendsAccessibilityCreateNotificationFlutterViewWindow) {
  FlutterViewController* viewController = CreateTestViewController();
  FlutterEngine* engine = viewController.engine;
  NSWindow* expectedTarget = GetWindow();
  expectedTarget.contentView = viewController.view;

  // Setting up bridge so that the AccessibilityBridgeMacDelegateSpy
  // can query semantics information from.
  engine.semanticsEnabled = YES;
  auto bridge = std::static_pointer_cast<AccessibilityBridgeMacSpy>(
      viewController.accessibilityBridge.lock());
  FlutterSemanticsNode2 root;
  FlutterSemanticsFlags flags = FlutterSemanticsFlags{0};
  root.id = 0;
  root.flags2 = &flags;
  // NOLINTNEXTLINE(clang-analyzer-optin.core.EnumCastOutOfRange)
  root.actions = static_cast<FlutterSemanticsAction>(0);
  root.text_selection_base = -1;
  root.text_selection_extent = -1;
  root.label = "root";
  root.hint = "";
  root.value = "";
  root.increased_value = "";
  root.decreased_value = "";
  root.tooltip = "";
  root.child_count = 0;
  root.custom_accessibility_actions_count = 0;
  root.identifier = "";
  bridge->AddFlutterSemanticsNodeUpdate(root);

  bridge->CommitUpdates();
  auto platform_node_delegate = bridge->GetFlutterPlatformNodeDelegateFromID(0).lock();

  // Creates a targeted event.
  ui::AXTree tree;
  ui::AXNode ax_node(&tree, nullptr, 0, 0);
  ui::AXNodeData node_data;
  node_data.id = 0;
  ax_node.SetData(node_data);
  std::vector<ui::AXEventIntent> intent;
  ui::AXEventGenerator::EventParams event_params(ui::AXEventGenerator::Event::CHILDREN_CHANGED,
                                                 ax::mojom::EventFrom::kNone, intent);
  ui::AXEventGenerator::TargetedEvent targeted_event(&ax_node, event_params);

  bridge->OnAccessibilityEvent(targeted_event);

  ASSERT_EQ(bridge->actual_notifications.count, 1u);
  id target = bridge->actual_notifications[NSAccessibilityCreatedNotification];
  ASSERT_NE(target, nil);
  EXPECT_EQ(target, expectedTarget);
  [engine shutDownEngine];
}

// Flutter used to assume that the accessibility root had ID 0.
// In a multi-view world, each view has its own accessibility root
// with a globally unique node ID.
//
//        node1
//          |
//        node2
TEST_F(AccessibilityBridgeMacWindowTest, NonZeroRootNodeId) {
  FlutterViewController* viewController = CreateTestViewController();
  FlutterEngine* engine = viewController.engine;
  NSWindow* expectedTarget = GetWindow();
  expectedTarget.contentView = viewController.view;

  // Setting up bridge so that the AccessibilityBridgeMacDelegateSpy
  // can query semantics information from.
  engine.semanticsEnabled = YES;
  auto bridge = std::static_pointer_cast<AccessibilityBridgeMacSpy>(
      viewController.accessibilityBridge.lock());

  FlutterSemanticsNode2 node1;
  FlutterSemanticsFlags flags = FlutterSemanticsFlags{0};
  std::vector<int32_t> node1_children{2};
  node1.id = 1;
  node1.flags2 = &flags;
  // NOLINTNEXTLINE(clang-analyzer-optin.core.EnumCastOutOfRange)
  node1.actions = static_cast<FlutterSemanticsAction>(0);
  node1.text_selection_base = -1;
  node1.text_selection_extent = -1;
  node1.label = "node1";
  node1.hint = "";
  node1.value = "";
  node1.increased_value = "";
  node1.decreased_value = "";
  node1.tooltip = "";
  node1.child_count = node1_children.size();
  node1.children_in_traversal_order = node1_children.data();
  node1.children_in_hit_test_order = node1_children.data();
  node1.custom_accessibility_actions_count = 0;
  node1.identifier = "";

  FlutterSemanticsNode2 node2;
  node2.id = 2;
  node2.flags2 = &flags;
  // NOLINTNEXTLINE(clang-analyzer-optin.core.EnumCastOutOfRange)
  node2.actions = static_cast<FlutterSemanticsAction>(0);
  node2.text_selection_base = -1;
  node2.text_selection_extent = -1;
  node2.label = "node2";
  node2.hint = "";
  node2.value = "";
  node2.increased_value = "";
  node2.decreased_value = "";
  node2.tooltip = "";
  node2.child_count = 0;
  node2.custom_accessibility_actions_count = 0;
  node2.identifier = "";

  bridge->AddFlutterSemanticsNodeUpdate(node1);
  bridge->AddFlutterSemanticsNodeUpdate(node2);
  bridge->CommitUpdates();

  // Look up the root node delegate.
  auto root_delegate = bridge->GetFlutterPlatformNodeDelegateFromID(1).lock();
  ASSERT_TRUE(root_delegate);
  ASSERT_EQ(root_delegate->GetChildCount(), 1);

  // Look up the child node delegate.
  auto child_delegate = bridge->GetFlutterPlatformNodeDelegateFromID(2).lock();
  ASSERT_TRUE(child_delegate);
  ASSERT_EQ(child_delegate->GetChildCount(), 0);

  // Ensure a node with ID 0 does not exist.
  auto invalid_delegate = bridge->GetFlutterPlatformNodeDelegateFromID(0).lock();
  ASSERT_FALSE(invalid_delegate);

  [engine shutDownEngine];
}

TEST_F(AccessibilityBridgeMacTest, DoesNotSendAccessibilityCreateNotificationWhenHeadless) {
  FlutterViewController* viewController = CreateTestViewController();
  FlutterEngine* engine = viewController.engine;

  // Setting up bridge so that the AccessibilityBridgeMacDelegateSpy
  // can query semantics information from.
  engine.semanticsEnabled = YES;
  auto bridge = std::static_pointer_cast<AccessibilityBridgeMacSpy>(
      viewController.accessibilityBridge.lock());
  FlutterSemanticsNode2 root;
  FlutterSemanticsFlags flags = FlutterSemanticsFlags{0};
  root.id = 0;
  root.flags2 = &flags;
  // NOLINTNEXTLINE(clang-analyzer-optin.core.EnumCastOutOfRange)
  root.actions = static_cast<FlutterSemanticsAction>(0);
  root.text_selection_base = -1;
  root.text_selection_extent = -1;
  root.label = "root";
  root.hint = "";
  root.value = "";
  root.increased_value = "";
  root.decreased_value = "";
  root.tooltip = "";
  root.child_count = 0;
  root.custom_accessibility_actions_count = 0;
  root.identifier = "";
  bridge->AddFlutterSemanticsNodeUpdate(root);

  bridge->CommitUpdates();
  auto platform_node_delegate = bridge->GetFlutterPlatformNodeDelegateFromID(0).lock();

  // Creates a targeted event.
  ui::AXTree tree;
  ui::AXNode ax_node(&tree, nullptr, 0, 0);
  ui::AXNodeData node_data;
  node_data.id = 0;
  ax_node.SetData(node_data);
  std::vector<ui::AXEventIntent> intent;
  ui::AXEventGenerator::EventParams event_params(ui::AXEventGenerator::Event::CHILDREN_CHANGED,
                                                 ax::mojom::EventFrom::kNone, intent);
  ui::AXEventGenerator::TargetedEvent targeted_event(&ax_node, event_params);

  bridge->OnAccessibilityEvent(targeted_event);

  // Does not send any notification if the engine is headless.
  EXPECT_EQ(bridge->actual_notifications.count, 0u);
  [engine shutDownEngine];
}

TEST_F(AccessibilityBridgeMacTest, DoesNotSendAccessibilityCreateNotificationWhenNoWindow) {
  FlutterViewController* viewController = CreateTestViewController();
  FlutterEngine* engine = viewController.engine;

  // Setting up bridge so that the AccessibilityBridgeMacDelegateSpy
  // can query semantics information from.
  engine.semanticsEnabled = YES;
  auto bridge = std::static_pointer_cast<AccessibilityBridgeMacSpy>(
      viewController.accessibilityBridge.lock());
  FlutterSemanticsNode2 root;
  FlutterSemanticsFlags flags = FlutterSemanticsFlags{0};
  root.id = 0;
  root.flags2 = &flags;
  // NOLINTNEXTLINE(clang-analyzer-optin.core.EnumCastOutOfRange)
  root.actions = static_cast<FlutterSemanticsAction>(0);
  root.text_selection_base = -1;
  root.text_selection_extent = -1;
  root.label = "root";
  root.hint = "";
  root.value = "";
  root.increased_value = "";
  root.decreased_value = "";
  root.tooltip = "";
  root.child_count = 0;
  root.custom_accessibility_actions_count = 0;
  root.identifier = "";
  bridge->AddFlutterSemanticsNodeUpdate(root);

  bridge->CommitUpdates();
  auto platform_node_delegate = bridge->GetFlutterPlatformNodeDelegateFromID(0).lock();

  // Creates a targeted event.
  ui::AXTree tree;
  ui::AXNode ax_node(&tree, nullptr, 0, 0);
  ui::AXNodeData node_data;
  node_data.id = 0;
  ax_node.SetData(node_data);
  std::vector<ui::AXEventIntent> intent;
  ui::AXEventGenerator::EventParams event_params(ui::AXEventGenerator::Event::CHILDREN_CHANGED,
                                                 ax::mojom::EventFrom::kNone, intent);
  ui::AXEventGenerator::TargetedEvent targeted_event(&ax_node, event_params);

  bridge->OnAccessibilityEvent(targeted_event);

  // Does not send any notification if the flutter view is not attached to a NSWindow.
  EXPECT_EQ(bridge->actual_notifications.count, 0u);
  [engine shutDownEngine];
}

// NOLINTBEGIN(clang-analyzer-core.StackAddressEscape)

// Keyboard focus moves (for example with Tab) must move accessibility focus
// too, so that VoiceOver follows it.
// https://github.com/flutter/flutter/issues/191001
TEST_F(AccessibilityBridgeMacWindowTest, KeyboardFocusChangeMovesAccessibilityFocus) {
  FlutterViewController* viewController = CreateTestViewController();
  FlutterEngine* engine = viewController.engine;
  GetWindow().contentView = viewController.view;
  engine.semanticsEnabled = YES;
  auto bridge = std::static_pointer_cast<AccessibilityBridgeMacSpy>(
      viewController.accessibilityBridge.lock());

  std::vector<std::pair<uint64_t, FlutterSemanticsAction>> dispatched_actions;
  engine.embedderAPI.DispatchSemanticsAction = MOCK_ENGINE_PROC(
      DispatchSemanticsAction,
      ([&dispatched_actions](auto engine, uint64_t id, FlutterSemanticsAction action,
                             const uint8_t* data, size_t data_length) {
        dispatched_actions.emplace_back(id, action);
        return kSuccess;
      }));

  UpdateTreeWithKeyboardFocus(*bridge, /*focused_id=*/-1);
  auto root = bridge->GetFlutterPlatformNodeDelegateFromID(0).lock();
  auto button1 = bridge->GetFlutterPlatformNodeDelegateFromID(1).lock();
  auto button2 = bridge->GetFlutterPlatformNodeDelegateFromID(2).lock();
  ASSERT_TRUE(root && button1 && button2);
  EXPECT_EQ(bridge->actual_notifications[NSAccessibilityFocusedUIElementChangedNotification], nil);
  EXPECT_EQ(root->GetFocus(), nil);

  // Keyboard focus moves to button 1.
  [bridge->actual_notifications removeAllObjects];
  UpdateTreeWithKeyboardFocus(*bridge, /*focused_id=*/1);

  EXPECT_EQ(bridge->actual_notifications[NSAccessibilityFocusedUIElementChangedNotification],
            button1->GetNativeViewAccessible());
  EXPECT_EQ(root->GetFocus(), button1->GetNativeViewAccessible());
  EXPECT_EQ([root->GetNativeViewAccessible() accessibilityFocusedUIElement],
            button1->GetNativeViewAccessible());
  EXPECT_TRUE([button1->GetNativeViewAccessible() isAccessibilityFocused]);
  ASSERT_EQ(dispatched_actions.size(), 1u);
  EXPECT_EQ(dispatched_actions[0].first, 1u);
  EXPECT_EQ(dispatched_actions[0].second,
            FlutterSemanticsAction::kFlutterSemanticsActionDidGainAccessibilityFocus);

  // Keyboard focus moves on to button 2.
  [bridge->actual_notifications removeAllObjects];
  dispatched_actions.clear();
  UpdateTreeWithKeyboardFocus(*bridge, /*focused_id=*/2);

  EXPECT_EQ(bridge->actual_notifications[NSAccessibilityFocusedUIElementChangedNotification],
            button2->GetNativeViewAccessible());
  EXPECT_EQ(root->GetFocus(), button2->GetNativeViewAccessible());
  EXPECT_FALSE([button1->GetNativeViewAccessible() isAccessibilityFocused]);
  EXPECT_TRUE([button2->GetNativeViewAccessible() isAccessibilityFocused]);
  ASSERT_EQ(dispatched_actions.size(), 2u);
  EXPECT_EQ(dispatched_actions[0].first, 1u);
  EXPECT_EQ(dispatched_actions[0].second,
            FlutterSemanticsAction::kFlutterSemanticsActionDidLoseAccessibilityFocus);
  EXPECT_EQ(dispatched_actions[1].first, 2u);
  EXPECT_EQ(dispatched_actions[1].second,
            FlutterSemanticsAction::kFlutterSemanticsActionDidGainAccessibilityFocus);

  [engine shutDownEngine];
}

// NOLINTEND(clang-analyzer-core.StackAddressEscape)

// When VoiceOver moves to a node and the framework then gives that node
// keyboard focus, VoiceOver is already there. Another focus notification would
// make it announce the node twice.
TEST_F(AccessibilityBridgeMacWindowTest,
       KeyboardFocusChangeToAccessibilityFocusedNodeDoesNotNotifyAgain) {
  FlutterViewController* viewController = CreateTestViewController();
  FlutterEngine* engine = viewController.engine;
  GetWindow().contentView = viewController.view;
  engine.semanticsEnabled = YES;
  auto bridge = std::static_pointer_cast<AccessibilityBridgeMacSpy>(
      viewController.accessibilityBridge.lock());
  engine.embedderAPI.DispatchSemanticsAction = MOCK_ENGINE_PROC(
      DispatchSemanticsAction, ([](auto engine, uint64_t id, FlutterSemanticsAction action,
                                   const uint8_t* data, size_t data_length) { return kSuccess; }));

  UpdateTreeWithKeyboardFocus(*bridge, /*focused_id=*/-1);
  auto root = bridge->GetFlutterPlatformNodeDelegateFromID(0).lock();
  auto button1 = bridge->GetFlutterPlatformNodeDelegateFromID(1).lock();
  ASSERT_TRUE(root && button1);

  // VoiceOver moves to button 1.
  [button1->GetNativeViewAccessible() setAccessibilityFocused:YES];
  ASSERT_EQ(root->GetFocus(), button1->GetNativeViewAccessible());

  // The framework gives button 1 keyboard focus.
  [bridge->actual_notifications removeAllObjects];
  UpdateTreeWithKeyboardFocus(*bridge, /*focused_id=*/1);

  EXPECT_EQ(bridge->actual_notifications[NSAccessibilityFocusedUIElementChangedNotification], nil);
  EXPECT_EQ(root->GetFocus(), button1->GetNativeViewAccessible());

  [engine shutDownEngine];
}

// Clearing keyboard focus leaves no node to move to. VoiceOver stays where it
// is.
TEST_F(AccessibilityBridgeMacWindowTest, ClearingKeyboardFocusDoesNotNotify) {
  FlutterViewController* viewController = CreateTestViewController();
  FlutterEngine* engine = viewController.engine;
  GetWindow().contentView = viewController.view;
  engine.semanticsEnabled = YES;
  auto bridge = std::static_pointer_cast<AccessibilityBridgeMacSpy>(
      viewController.accessibilityBridge.lock());
  engine.embedderAPI.DispatchSemanticsAction = MOCK_ENGINE_PROC(
      DispatchSemanticsAction, ([](auto engine, uint64_t id, FlutterSemanticsAction action,
                                   const uint8_t* data, size_t data_length) { return kSuccess; }));

  UpdateTreeWithKeyboardFocus(*bridge, /*focused_id=*/1);
  auto root = bridge->GetFlutterPlatformNodeDelegateFromID(0).lock();
  auto button1 = bridge->GetFlutterPlatformNodeDelegateFromID(1).lock();
  ASSERT_TRUE(root && button1);
  ASSERT_EQ(root->GetFocus(), button1->GetNativeViewAccessible());

  [bridge->actual_notifications removeAllObjects];
  UpdateTreeWithKeyboardFocus(*bridge, /*focused_id=*/-1);

  EXPECT_EQ(bridge->actual_notifications[NSAccessibilityFocusedUIElementChangedNotification], nil);
  EXPECT_EQ(root->GetFocus(), button1->GetNativeViewAccessible());

  [engine shutDownEngine];
}

}  // namespace flutter::testing
