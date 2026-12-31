// Copyright 2015 The Chromium Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "ax_platform_node_mac_unittest.h"

#include "ax_platform_node_mac.h"
#include "gtest/gtest.h"
#include "test_ax_node_wrapper.h"
#include "third_party/accessibility/ax/ax_node_data.h"

namespace ui {

AXPlatformNodeMacTest::AXPlatformNodeMacTest() = default;

AXPlatformNodeMacTest::~AXPlatformNodeMacTest() = default;

void AXPlatformNodeMacTest::SetUp() {}

void AXPlatformNodeMacTest::TearDown() {
  // Destroy the tree and make sure we're not leaking any objects.
  DestroyTree();
  TestAXNodeWrapper::SetGlobalIsWebContent(false);
  ASSERT_EQ(0U, AXPlatformNodeBase::GetInstanceCountForTesting());
}

AXPlatformNode* AXPlatformNodeMacTest::AXPlatformNodeFromNode(AXNode* node) {
  const TestAXNodeWrapper* wrapper = TestAXNodeWrapper::GetOrCreate(GetTree(), node);
  return wrapper ? wrapper->ax_platform_node() : nullptr;
}

// Verify that we can get an AXPlatformNodeMac and AXPlatformNodeCocoa from the tree.
TEST_F(AXPlatformNodeMacTest, CanGetCocoaPlatformNodeFromTree) {
  AXNodeData root;
  root.id = 1;
  root.relative_bounds.bounds = gfx::RectF(0, 0, 40, 40);

  Init(root);
  AXNode* root_node = GetRootAsAXNode();
  ASSERT_TRUE(root_node != nullptr);

  AXPlatformNode* platform_node = AXPlatformNodeFromNode(root_node);
  ASSERT_TRUE(platform_node != nullptr);

  AXPlatformNodeCocoa* native_root = platform_node->GetNativeViewAccessible();
  EXPECT_TRUE(native_root != nullptr);
}

// Test that [AXPlatformNodeCocoa accessbilityRangeForPosition:] doesn't crash.
// https://github.com/flutter/flutter/issues/102416
TEST_F(AXPlatformNodeMacTest, AccessibilityRangeForPositionDoesntCrash) {
  AXNodeData root;
  root.id = 1;
  root.relative_bounds.bounds = gfx::RectF(0, 0, 40, 40);

  Init(root);
  AXNode* root_node = GetRootAsAXNode();
  ASSERT_TRUE(root_node != nullptr);

  AXPlatformNode* platform_node = AXPlatformNodeFromNode(root_node);
  ASSERT_TRUE(platform_node != nullptr);

  NSPoint point = NSMakePoint(0, 0);
  AXPlatformNodeCocoa* native_root = platform_node->GetNativeViewAccessible();
  ASSERT_TRUE(native_root != nullptr);

  [native_root accessibilityRangeForPosition:(NSPoint)point];
}

// A disabled button keeps its role and name, and reports that it is not
// enabled; only setters and actions are refused.
// https://github.com/flutter/flutter/issues/197487
TEST_F(AXPlatformNodeMacTest, DisabledNodeAllowsGettersButNotSettersOrActions) {
  AXNodeData root;
  root.id = 1;
  root.role = ax::mojom::Role::kButton;
  root.SetName("Save");
  root.SetRestriction(ax::mojom::Restriction::kDisabled);
  root.AddState(ax::mojom::State::kFocusable);
  root.relative_bounds.bounds = gfx::RectF(0, 0, 40, 40);

  Init(root);
  AXNode* root_node = GetRootAsAXNode();
  ASSERT_TRUE(root_node != nullptr);
  AXPlatformNode* platform_node = AXPlatformNodeFromNode(root_node);
  ASSERT_TRUE(platform_node != nullptr);
  AXPlatformNodeCocoa* native_root = platform_node->GetNativeViewAccessible();
  ASSERT_TRUE(native_root != nullptr);

  EXPECT_TRUE([native_root isAccessibilitySelectorAllowed:@selector(accessibilityRole)]);
  EXPECT_TRUE([native_root isAccessibilitySelectorAllowed:@selector(accessibilityLabel)]);
  EXPECT_TRUE([native_root isAccessibilitySelectorAllowed:@selector(accessibilityTitle)]);
  EXPECT_TRUE([native_root isAccessibilitySelectorAllowed:@selector(isAccessibilityEnabled)]);
  EXPECT_TRUE([[native_root accessibilityRole] isEqualToString:NSAccessibilityButtonRole]);
  EXPECT_TRUE([[native_root accessibilityLabel] isEqualToString:@"Save"]);
  EXPECT_FALSE([native_root isAccessibilityEnabled]);

  EXPECT_FALSE([native_root isAccessibilitySelectorAllowed:@selector(setAccessibilityValue:)]);
  EXPECT_FALSE([native_root isAccessibilitySelectorAllowed:@selector(setAccessibilityFocused:)]);
  EXPECT_FALSE([native_root isAccessibilitySelectorAllowed:@selector(accessibilityPerformPress)]);

  TestAXNodeWrapper::SetNodeFromLastDefaultAction(nullptr);
  [native_root accessibilityPerformAction:NSAccessibilityPressAction];
  EXPECT_EQ(TestAXNodeWrapper::GetNodeFromLastDefaultAction(), nullptr);
}

// A disabled node can still be scrolled into view.
TEST_F(AXPlatformNodeMacTest, DisabledNodeCanBeScrolledIntoView) {
  AXNodeData root;
  root.id = 1;
  root.role = ax::mojom::Role::kButton;
  root.SetName("Save");
  root.SetRestriction(ax::mojom::Restriction::kDisabled);
  root.AddAction(ax::mojom::Action::kScrollToMakeVisible);
  root.relative_bounds.bounds = gfx::RectF(10, 20, 40, 40);

  Init(root);
  AXNode* root_node = GetRootAsAXNode();
  ASSERT_TRUE(root_node != nullptr);
  AXPlatformNode* platform_node = AXPlatformNodeFromNode(root_node);
  ASSERT_TRUE(platform_node != nullptr);
  AXPlatformNodeCocoa* native_root = platform_node->GetNativeViewAccessible();
  ASSERT_TRUE(native_root != nullptr);

  ASSERT_TRUE([[native_root accessibilityActionNames] containsObject:@"AXScrollToVisible"]);
  TestAXNodeWrapper::SetGlobalCoordinateOffset(gfx::Vector2d(0, 0));
  NSRect before = [native_root accessibilityFrame];
  [native_root accessibilityPerformAction:@"AXScrollToVisible"];
  NSRect after = [native_root accessibilityFrame];
  TestAXNodeWrapper::SetGlobalCoordinateOffset(gfx::Vector2d(0, 0));
  EXPECT_FALSE(NSEqualRects(before, after));
}

// The same button, enabled, can still be pressed.
TEST_F(AXPlatformNodeMacTest, EnabledNodeCanBePressed) {
  AXNodeData root;
  root.id = 1;
  root.role = ax::mojom::Role::kButton;
  root.SetName("Save");
  root.relative_bounds.bounds = gfx::RectF(0, 0, 40, 40);

  Init(root);
  AXNode* root_node = GetRootAsAXNode();
  ASSERT_TRUE(root_node != nullptr);
  AXPlatformNode* platform_node = AXPlatformNodeFromNode(root_node);
  ASSERT_TRUE(platform_node != nullptr);
  AXPlatformNodeCocoa* native_root = platform_node->GetNativeViewAccessible();
  ASSERT_TRUE(native_root != nullptr);

  EXPECT_TRUE([native_root isAccessibilityEnabled]);
  EXPECT_TRUE([native_root isAccessibilitySelectorAllowed:@selector(accessibilityPerformPress)]);

  TestAXNodeWrapper::SetNodeFromLastDefaultAction(nullptr);
  [native_root accessibilityPerformAction:NSAccessibilityPressAction];
  EXPECT_EQ(TestAXNodeWrapper::GetNodeFromLastDefaultAction(), root_node);
}

}  // namespace ui
