// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// Included first as it collides with the X11 headers.
#include "flutter/shell/platform/linux/testing/linux_test.h"
#include "gtest/gtest.h"

#include <vector>

#include "flutter/shell/platform/embedder/test_utils/proc_table_replacement.h"
#include "flutter/shell/platform/linux/fl_accessible_slider.h"
#include "flutter/shell/platform/linux/fl_engine_private.h"

// MOCK_ENGINE_PROC is leaky by design
// NOLINTBEGIN(clang-analyzer-core.StackAddressEscape)

class FlAccessibleSliderTest : public flutter::testing::LinuxTest {};

static void check_value(FlAccessibleNode* node,
                        gdouble expected_value,
                        const gchar* expected_text,
                        gdouble expected_minimum,
                        gdouble expected_maximum) {
  gdouble value;
  g_autofree gchar* text = nullptr;
  atk_value_get_value_and_text(ATK_VALUE(node), &value, &text);
  EXPECT_EQ(value, expected_value);
  EXPECT_STREQ(text, expected_text);
  AtkRange* range = atk_value_get_range(ATK_VALUE(node));
  EXPECT_EQ(atk_range_get_lower_limit(range), expected_minimum);
  EXPECT_EQ(atk_range_get_upper_limit(range), expected_maximum);
  atk_range_free(range);
}

TEST_F(FlAccessibleSliderTest, GetValue) {
  g_autoptr(FlAccessibleNode) node = fl_accessible_slider_new(engine, 123, 1);

  check_value(node, 0, "", 0, 0);

  fl_accessible_node_set_value(node, "42%");
  check_value(node, 42, "42%", 0, 100);

  fl_accessible_node_set_value(node, "3.5");
  check_value(node, 3.5, "3.5", 0, 100);

  fl_accessible_node_set_value(node, "250");
  check_value(node, 250, "250", 0, 250);

  fl_accessible_node_set_value(node, "-5");
  check_value(node, -5, "-5", -5, 100);

  fl_accessible_node_set_value(node, "Loud");
  check_value(node, 0, "Loud", 0, 0);
}

TEST_F(FlAccessibleSliderTest, ValueChangedSignal) {
  g_autoptr(FlAccessibleNode) node = fl_accessible_slider_new(engine, 123, 1);

  int changed_count = 0;
  g_signal_connect_swapped(node, "value-changed",
                           G_CALLBACK(+[](int* count) { (*count)++; }),
                           &changed_count);

  fl_accessible_node_set_value(node, "10%");
  EXPECT_EQ(changed_count, 1);
  fl_accessible_node_set_value(node, "10%");
  EXPECT_EQ(changed_count, 1);
  fl_accessible_node_set_value(node, "20%");
  EXPECT_EQ(changed_count, 2);
}

TEST_F(FlAccessibleSliderTest, SetValue) {
  StartEngine();

  std::vector<FlutterSemanticsAction> actions;
  fl_engine_get_embedder_api(engine)->SendSemanticsAction = MOCK_ENGINE_PROC(
      SendSemanticsAction,
      ([&actions](auto engine, const FlutterSendSemanticsActionInfo* info) {
        actions.push_back(info->action);
        return kSuccess;
      }));

  g_autoptr(FlAccessibleNode) node = fl_accessible_slider_new(engine, 123, 1);
  fl_accessible_node_set_actions(node, static_cast<FlutterSemanticsAction>(
                                           kFlutterSemanticsActionIncrease |
                                           kFlutterSemanticsActionDecrease));
  fl_accessible_node_set_value(node, "50%");

  // Steps up until the target is reached.
  atk_value_set_value(ATK_VALUE(node), 70);
  EXPECT_EQ(actions, std::vector{kFlutterSemanticsActionIncrease});
  fl_accessible_node_set_value(node, "60%");
  EXPECT_EQ(actions.size(), 2u);
  EXPECT_EQ(actions[1], kFlutterSemanticsActionIncrease);
  fl_accessible_node_set_value(node, "70%");
  EXPECT_EQ(actions.size(), 2u);

  // Steps down, stopping once the target has been passed.
  actions.clear();
  atk_value_set_value(ATK_VALUE(node), 55);
  EXPECT_EQ(actions, std::vector{kFlutterSemanticsActionDecrease});
  fl_accessible_node_set_value(node, "50%");
  EXPECT_EQ(actions.size(), 1u);

  // Setting the current value does nothing.
  actions.clear();
  atk_value_set_value(ATK_VALUE(node), 50);
  EXPECT_TRUE(actions.empty());
}

TEST_F(FlAccessibleSliderTest, SetValueUnsupported) {
  StartEngine();

  std::vector<FlutterSemanticsAction> actions;
  fl_engine_get_embedder_api(engine)->SendSemanticsAction = MOCK_ENGINE_PROC(
      SendSemanticsAction,
      ([&actions](auto engine, const FlutterSendSemanticsActionInfo* info) {
        actions.push_back(info->action);
        return kSuccess;
      }));

  g_autoptr(FlAccessibleNode) node = fl_accessible_slider_new(engine, 123, 1);
  fl_accessible_node_set_actions(node, kFlutterSemanticsActionIncrease);
  fl_accessible_node_set_value(node, "50%");

  // Can't decrease.
  atk_value_set_value(ATK_VALUE(node), 40);
  EXPECT_TRUE(actions.empty());

  // Stops when the value doesn't change.
  atk_value_set_value(ATK_VALUE(node), 70);
  EXPECT_EQ(actions.size(), 1u);
  fl_accessible_node_set_value(node, "50% ");
  EXPECT_EQ(actions.size(), 1u);
}

// NOLINTEND(clang-analyzer-core.StackAddressEscape)
