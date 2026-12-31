// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// Included first as it collides with the X11 headers.
#include "flutter/shell/platform/linux/testing/linux_test.h"
#include "gtest/gtest.h"

#include <vector>

#include "flutter/shell/platform/embedder/test_utils/proc_table_replacement.h"
#include "flutter/shell/platform/linux/fl_accessible_node.h"
#include "flutter/shell/platform/linux/fl_engine_private.h"
#include "flutter/shell/platform/linux/public/flutter_linux/fl_standard_message_codec.h"
#include "flutter/shell/platform/linux/testing/mock_gtk.h"

class FlAccessibleNodeTest : public flutter::testing::LinuxTest {
 protected:
  ::testing::NiceMock<flutter::testing::MockGtk> mock_gtk;
};

// Checks can build a tree of nodes.
TEST_F(FlAccessibleNodeTest, BuildTree) {
  int64_t view_id = 123;
  g_autoptr(FlAccessibleNode) root = fl_accessible_node_new(engine, view_id, 0);
  g_autoptr(FlAccessibleNode) child1 =
      fl_accessible_node_new(engine, view_id, 1);
  fl_accessible_node_set_parent(child1, ATK_OBJECT(root), 0);
  g_autoptr(FlAccessibleNode) child2 =
      fl_accessible_node_new(engine, view_id, 1);
  fl_accessible_node_set_parent(child2, ATK_OBJECT(root), 1);
  g_autoptr(GPtrArray) children =
      g_ptr_array_new_with_free_func(g_object_unref);
  g_ptr_array_add(children, g_object_ref(child1));
  g_ptr_array_add(children, g_object_ref(child2));
  fl_accessible_node_set_children(root, children);

  EXPECT_EQ(atk_object_get_n_accessible_children(ATK_OBJECT(root)), 2);
  EXPECT_EQ(atk_object_get_index_in_parent(ATK_OBJECT(root)), 0);
  g_autoptr(AtkObject) c1 =
      atk_object_ref_accessible_child(ATK_OBJECT(root), 0);
  EXPECT_EQ(ATK_OBJECT(child1), c1);
  g_autoptr(AtkObject) c2 =
      atk_object_ref_accessible_child(ATK_OBJECT(root), 1);
  EXPECT_EQ(ATK_OBJECT(child2), c2);
  EXPECT_EQ(atk_object_get_parent(ATK_OBJECT(root)), nullptr);

  EXPECT_EQ(atk_object_get_parent(ATK_OBJECT(child1)), ATK_OBJECT(root));
  EXPECT_EQ(atk_object_get_index_in_parent(ATK_OBJECT(child1)), 0);
  EXPECT_EQ(atk_object_get_n_accessible_children(ATK_OBJECT(child1)), 0);

  EXPECT_EQ(atk_object_get_parent(ATK_OBJECT(child2)), ATK_OBJECT(root));
  EXPECT_EQ(atk_object_get_index_in_parent(ATK_OBJECT(child2)), 1);
  EXPECT_EQ(atk_object_get_n_accessible_children(ATK_OBJECT(child2)), 0);
}

// Checks node name is exposed to ATK.
TEST_F(FlAccessibleNodeTest, SetName) {
  g_autoptr(FlAccessibleNode) node = fl_accessible_node_new(engine, 123, 0);
  fl_accessible_node_set_name(node, "test");
  EXPECT_STREQ(atk_object_get_name(ATK_OBJECT(node)), "test");
}

TEST_F(FlAccessibleNodeTest, SetDescription) {
  g_autoptr(FlAccessibleNode) node = fl_accessible_node_new(engine, 123, 0);
  fl_accessible_node_set_description(node, "");

  int changed_count = 0;
  g_signal_connect_swapped(node, "property-change::accessible-description",
                           G_CALLBACK(+[](int* count) { (*count)++; }),
                           &changed_count);

  fl_accessible_node_set_description(node, "test");
  EXPECT_STREQ(atk_object_get_description(ATK_OBJECT(node)), "test");
  EXPECT_EQ(changed_count, 1);
  fl_accessible_node_set_description(node, "test");
  EXPECT_EQ(changed_count, 1);
}

static void name_changed_cb(AtkObject* object,
                            AtkPropertyValues* values,
                            int* count) {
  (*count)++;
}

// Checks name changes are notified.
TEST_F(FlAccessibleNodeTest, NameChanged) {
  g_autoptr(FlAccessibleNode) node = fl_accessible_node_new(engine, 123, 0);

  int changed_count = 0;
  g_signal_connect(node, "property-change::accessible-name",
                   G_CALLBACK(name_changed_cb), &changed_count);

  fl_accessible_node_set_name(node, "1 item");
  EXPECT_EQ(changed_count, 0);
  fl_accessible_node_set_name(node, "1 item");
  EXPECT_EQ(changed_count, 0);
  fl_accessible_node_set_name(node, "2 items");
  EXPECT_EQ(changed_count, 1);
  EXPECT_STREQ(atk_object_get_name(ATK_OBJECT(node)), "2 items");
}

// Checks node extents are exposed to ATK.
TEST_F(FlAccessibleNodeTest, SetExtents) {
  g_autoptr(FlAccessibleNode) node = fl_accessible_node_new(engine, 123, 0);
  fl_accessible_node_set_extents(node, 1, 2, 3, 4);
  gint x, y, width, height;
  atk_component_get_extents(ATK_COMPONENT(node), &x, &y, &width, &height,
                            ATK_XY_PARENT);
  EXPECT_EQ(x, 1);
  EXPECT_EQ(y, 2);
  EXPECT_EQ(width, 3);
  EXPECT_EQ(height, 4);
}

// Checks the Flutter focused flag are mapped to ATK flags.
TEST_F(FlAccessibleNodeTest, FocusedFlags) {
  g_autoptr(FlAccessibleNode) node = fl_accessible_node_new(engine, 123, 0);

  FlutterSemanticsFlags flags1 = {};
  flags1.is_focused = kFlutterTristateNone;
  fl_accessible_node_set_flags(node, &flags1);
  AtkStateSet* state1 = atk_object_ref_state_set(ATK_OBJECT(node));
  EXPECT_FALSE(atk_state_set_contains_state(state1, ATK_STATE_FOCUSABLE));
  EXPECT_FALSE(atk_state_set_contains_state(state1, ATK_STATE_FOCUSED));
  g_object_unref(state1);

  FlutterSemanticsFlags flags2 = {};
  flags2.is_focused = kFlutterTristateFalse;
  EXPECT_CALL(mock_gtk, atk_object_notify_state_change(
                            ::testing::_, ATK_STATE_FOCUSABLE, TRUE));
  fl_accessible_node_set_flags(node, &flags2);
  AtkStateSet* state2 = atk_object_ref_state_set(ATK_OBJECT(node));
  EXPECT_TRUE(atk_state_set_contains_state(state2, ATK_STATE_FOCUSABLE));
  EXPECT_FALSE(atk_state_set_contains_state(state2, ATK_STATE_FOCUSED));
  g_object_unref(state2);

  FlutterSemanticsFlags flags3 = {};
  flags3.is_focused = kFlutterTristateTrue;
  EXPECT_CALL(mock_gtk, atk_object_notify_state_change(
                            ::testing::_, ATK_STATE_FOCUSED, TRUE));
  fl_accessible_node_set_flags(node, &flags3);
  AtkStateSet* state3 = atk_object_ref_state_set(ATK_OBJECT(node));
  EXPECT_TRUE(atk_state_set_contains_state(state3, ATK_STATE_FOCUSABLE));
  EXPECT_TRUE(atk_state_set_contains_state(state3, ATK_STATE_FOCUSED));
  g_object_unref(state3);
}

// Checks the Flutter checked and toggled flags are mapped to ATK flags.
TEST_F(FlAccessibleNodeTest, CheckedAndToggledFlags) {
  g_autoptr(FlAccessibleNode) node = fl_accessible_node_new(engine, 123, 0);

  FlutterSemanticsFlags flags1 = {};
  flags1.is_checked = kFlutterCheckStateNone;
  flags1.is_toggled = kFlutterTristateNone;
  fl_accessible_node_set_flags(node, &flags1);
  AtkStateSet* state1 = atk_object_ref_state_set(ATK_OBJECT(node));
  EXPECT_FALSE(atk_state_set_contains_state(state1, ATK_STATE_CHECKABLE));
  EXPECT_FALSE(atk_state_set_contains_state(state1, ATK_STATE_CHECKED));
  g_object_unref(state1);

  FlutterSemanticsFlags flags2 = {};
  flags2.is_checked = kFlutterCheckStateFalse;
  flags2.is_toggled = kFlutterTristateFalse;
  EXPECT_CALL(mock_gtk, atk_object_notify_state_change(
                            ::testing::_, ATK_STATE_CHECKABLE, TRUE));
  fl_accessible_node_set_flags(node, &flags2);
  AtkStateSet* state2 = atk_object_ref_state_set(ATK_OBJECT(node));
  EXPECT_TRUE(atk_state_set_contains_state(state2, ATK_STATE_CHECKABLE));
  EXPECT_FALSE(atk_state_set_contains_state(state2, ATK_STATE_CHECKED));
  g_object_unref(state2);

  FlutterSemanticsFlags flags3 = {};
  flags3.is_checked = kFlutterCheckStateTrue;
  flags3.is_toggled = kFlutterTristateTrue;
  EXPECT_CALL(mock_gtk, atk_object_notify_state_change(
                            ::testing::_, ATK_STATE_CHECKED, TRUE));
  fl_accessible_node_set_flags(node, &flags3);
  AtkStateSet* state3 = atk_object_ref_state_set(ATK_OBJECT(node));
  EXPECT_TRUE(atk_state_set_contains_state(state3, ATK_STATE_CHECKABLE));
  EXPECT_TRUE(atk_state_set_contains_state(state3, ATK_STATE_CHECKED));
  g_object_unref(state3);

  FlutterSemanticsFlags flags4 = {};
  flags4.is_checked = kFlutterCheckStateTrue;
  flags4.is_toggled = kFlutterTristateNone;
  fl_accessible_node_set_flags(node, &flags4);
  AtkStateSet* state4 = atk_object_ref_state_set(ATK_OBJECT(node));
  EXPECT_TRUE(atk_state_set_contains_state(state4, ATK_STATE_CHECKABLE));
  EXPECT_TRUE(atk_state_set_contains_state(state4, ATK_STATE_CHECKED));
  g_object_unref(state4);

  FlutterSemanticsFlags flags5 = {};
  flags5.is_checked = kFlutterCheckStateNone;
  flags5.is_toggled = kFlutterTristateTrue;
  fl_accessible_node_set_flags(node, &flags5);
  AtkStateSet* state5 = atk_object_ref_state_set(ATK_OBJECT(node));
  EXPECT_TRUE(atk_state_set_contains_state(state5, ATK_STATE_CHECKABLE));
  EXPECT_TRUE(atk_state_set_contains_state(state5, ATK_STATE_CHECKED));
  g_object_unref(state5);
}

TEST_F(FlAccessibleNodeTest, MixedCheckState) {
  g_autoptr(FlAccessibleNode) node = fl_accessible_node_new(engine, 123, 0);
  AtkObject* accessible = ATK_OBJECT(node);

  FlutterSemanticsFlags flags = {};
  flags.is_checked = kFlutterCheckStateFalse;
  fl_accessible_node_set_flags(node, &flags);

  EXPECT_CALL(mock_gtk, atk_object_notify_state_change(
                            accessible, ATK_STATE_INDETERMINATE, TRUE));
  flags.is_checked = kFlutterCheckStateMixed;
  fl_accessible_node_set_flags(node, &flags);
  fl_accessible_node_set_flags(node, &flags);
  AtkStateSet* mixed_state = atk_object_ref_state_set(accessible);
  EXPECT_TRUE(atk_state_set_contains_state(mixed_state, ATK_STATE_CHECKABLE));
  EXPECT_TRUE(
      atk_state_set_contains_state(mixed_state, ATK_STATE_INDETERMINATE));
  EXPECT_FALSE(atk_state_set_contains_state(mixed_state, ATK_STATE_CHECKED));
  g_object_unref(mixed_state);

  EXPECT_CALL(mock_gtk, atk_object_notify_state_change(
                            accessible, ATK_STATE_CHECKED, TRUE));
  EXPECT_CALL(mock_gtk, atk_object_notify_state_change(
                            accessible, ATK_STATE_INDETERMINATE, FALSE));
  flags.is_checked = kFlutterCheckStateTrue;
  fl_accessible_node_set_flags(node, &flags);
  AtkStateSet* checked_state = atk_object_ref_state_set(accessible);
  EXPECT_TRUE(atk_state_set_contains_state(checked_state, ATK_STATE_CHECKED));
  EXPECT_FALSE(
      atk_state_set_contains_state(checked_state, ATK_STATE_INDETERMINATE));
  g_object_unref(checked_state);

  EXPECT_CALL(mock_gtk, atk_object_notify_state_change(
                            accessible, ATK_STATE_INDETERMINATE, TRUE));
  EXPECT_CALL(mock_gtk, atk_object_notify_state_change(
                            accessible, ATK_STATE_CHECKED, FALSE));
  flags.is_checked = kFlutterCheckStateMixed;
  fl_accessible_node_set_flags(node, &flags);
  AtkStateSet* mixed_again_state = atk_object_ref_state_set(accessible);
  EXPECT_TRUE(
      atk_state_set_contains_state(mixed_again_state, ATK_STATE_INDETERMINATE));
  EXPECT_FALSE(
      atk_state_set_contains_state(mixed_again_state, ATK_STATE_CHECKED));
  g_object_unref(mixed_again_state);

  EXPECT_CALL(mock_gtk, atk_object_notify_state_change(
                            accessible, ATK_STATE_INDETERMINATE, FALSE));
  flags.is_checked = kFlutterCheckStateFalse;
  fl_accessible_node_set_flags(node, &flags);
  AtkStateSet* unchecked_state = atk_object_ref_state_set(accessible);
  EXPECT_FALSE(
      atk_state_set_contains_state(unchecked_state, ATK_STATE_INDETERMINATE));
  EXPECT_FALSE(
      atk_state_set_contains_state(unchecked_state, ATK_STATE_CHECKED));
  g_object_unref(unchecked_state);
}

// Checks the Flutter selected flag is mapped to ATK flags.
TEST_F(FlAccessibleNodeTest, SelectedFlags) {
  g_autoptr(FlAccessibleNode) node = fl_accessible_node_new(engine, 123, 0);

  FlutterSemanticsFlags flags1 = {};
  flags1.is_selected = kFlutterTristateNone;
  fl_accessible_node_set_flags(node, &flags1);
  AtkStateSet* state1 = atk_object_ref_state_set(ATK_OBJECT(node));
  EXPECT_FALSE(atk_state_set_contains_state(state1, ATK_STATE_SELECTED));
  g_object_unref(state1);

  FlutterSemanticsFlags flags2 = {};
  flags2.is_selected = kFlutterTristateFalse;
  fl_accessible_node_set_flags(node, &flags2);
  AtkStateSet* state2 = atk_object_ref_state_set(ATK_OBJECT(node));
  EXPECT_FALSE(atk_state_set_contains_state(state2, ATK_STATE_SELECTED));
  g_object_unref(state2);

  FlutterSemanticsFlags flags3 = {};
  flags3.is_selected = kFlutterTristateTrue;
  EXPECT_CALL(mock_gtk, atk_object_notify_state_change(
                            ::testing::_, ATK_STATE_SELECTED, TRUE));
  fl_accessible_node_set_flags(node, &flags3);
  AtkStateSet* state3 = atk_object_ref_state_set(ATK_OBJECT(node));
  EXPECT_TRUE(atk_state_set_contains_state(state3, ATK_STATE_SELECTED));
  g_object_unref(state3);
}

// MOCK_ENGINE_PROC is leaky by design
// NOLINTBEGIN(clang-analyzer-core.StackAddressEscape)
TEST_F(FlAccessibleNodeTest, Selection) {
  StartEngine();

  std::vector<int64_t> tapped_ids;
  fl_engine_get_embedder_api(engine)->SendSemanticsAction = MOCK_ENGINE_PROC(
      SendSemanticsAction,
      ([&tapped_ids](auto engine, const FlutterSendSemanticsActionInfo* info) {
        EXPECT_EQ(info->action, kFlutterSemanticsActionTap);
        tapped_ids.push_back(info->node_id);
        return kSuccess;
      }));

  g_autoptr(FlAccessibleNode) tabs = fl_accessible_node_new(engine, 123, 0);
  g_autoptr(GPtrArray) children =
      g_ptr_array_new_with_free_func(g_object_unref);
  FlutterTristate selected[] = {kFlutterTristateFalse, kFlutterTristateTrue,
                                kFlutterTristateNone};
  for (int i = 0; i < 3; i++) {
    FlAccessibleNode* child = fl_accessible_node_new(engine, 123, i + 1);
    FlutterSemanticsFlags flags = {};
    flags.is_selected = selected[i];
    fl_accessible_node_set_flags(child, &flags);
    fl_accessible_node_set_parent(child, ATK_OBJECT(tabs), i);
    g_ptr_array_add(children, child);
  }
  fl_accessible_node_set_children(tabs, children);

  AtkSelection* selection = ATK_SELECTION(tabs);
  EXPECT_EQ(atk_selection_get_selection_count(selection), 1);
  EXPECT_FALSE(atk_selection_is_child_selected(selection, 0));
  EXPECT_TRUE(atk_selection_is_child_selected(selection, 1));
  EXPECT_FALSE(atk_selection_is_child_selected(selection, 2));
  g_autoptr(AtkObject) selected_child =
      atk_selection_ref_selection(selection, 0);
  EXPECT_EQ(selected_child, g_ptr_array_index(children, 1));
  EXPECT_EQ(atk_selection_ref_selection(selection, 1), nullptr);

  // Selecting taps the child.
  EXPECT_TRUE(atk_selection_add_selection(selection, 0));
  EXPECT_EQ(tapped_ids, std::vector<int64_t>{1});
  // Already selected.
  EXPECT_TRUE(atk_selection_add_selection(selection, 1));
  // Not selectable.
  EXPECT_FALSE(atk_selection_add_selection(selection, 2));
  EXPECT_EQ(tapped_ids.size(), 1u);

  // Selection changes are notified on the parent.
  int changed_count = 0;
  g_signal_connect_swapped(tabs, "selection-changed",
                           G_CALLBACK(+[](int* count) { (*count)++; }),
                           &changed_count);
  FlutterSemanticsFlags flags = {};
  flags.is_selected = kFlutterTristateTrue;
  fl_accessible_node_set_flags(
      FL_ACCESSIBLE_NODE(g_ptr_array_index(children, 0)), &flags);
  EXPECT_EQ(changed_count, 1);
  EXPECT_EQ(atk_selection_get_selection_count(selection), 2);
}
// NOLINTEND(clang-analyzer-core.StackAddressEscape)

// Checks the Flutter expanded flag is mapped to ATK flags.
TEST_F(FlAccessibleNodeTest, ExpandedFlags) {
  g_autoptr(FlAccessibleNode) node = fl_accessible_node_new(engine, 123, 0);

  FlutterSemanticsFlags flags1 = {};
  flags1.is_expanded = kFlutterTristateNone;
  fl_accessible_node_set_flags(node, &flags1);
  AtkStateSet* state1 = atk_object_ref_state_set(ATK_OBJECT(node));
  EXPECT_FALSE(atk_state_set_contains_state(state1, ATK_STATE_EXPANDABLE));
  EXPECT_FALSE(atk_state_set_contains_state(state1, ATK_STATE_EXPANDED));
  g_object_unref(state1);

  FlutterSemanticsFlags flags2 = {};
  flags2.is_expanded = kFlutterTristateFalse;
  EXPECT_CALL(mock_gtk, atk_object_notify_state_change(
                            ::testing::_, ATK_STATE_EXPANDABLE, TRUE));
  fl_accessible_node_set_flags(node, &flags2);
  AtkStateSet* state2 = atk_object_ref_state_set(ATK_OBJECT(node));
  EXPECT_TRUE(atk_state_set_contains_state(state2, ATK_STATE_EXPANDABLE));
  EXPECT_FALSE(atk_state_set_contains_state(state2, ATK_STATE_EXPANDED));
  g_object_unref(state2);

  FlutterSemanticsFlags flags3 = {};
  flags3.is_expanded = kFlutterTristateTrue;
  EXPECT_CALL(mock_gtk, atk_object_notify_state_change(
                            ::testing::_, ATK_STATE_EXPANDED, TRUE));
  fl_accessible_node_set_flags(node, &flags3);
  AtkStateSet* state3 = atk_object_ref_state_set(ATK_OBJECT(node));
  EXPECT_TRUE(atk_state_set_contains_state(state3, ATK_STATE_EXPANDABLE));
  EXPECT_TRUE(atk_state_set_contains_state(state3, ATK_STATE_EXPANDED));
  g_object_unref(state3);

  EXPECT_CALL(mock_gtk, atk_object_notify_state_change(
                            ::testing::_, ATK_STATE_EXPANDED, FALSE));
  fl_accessible_node_set_flags(node, &flags2);
  AtkStateSet* state4 = atk_object_ref_state_set(ATK_OBJECT(node));
  EXPECT_TRUE(atk_state_set_contains_state(state4, ATK_STATE_EXPANDABLE));
  EXPECT_FALSE(atk_state_set_contains_state(state4, ATK_STATE_EXPANDED));
  g_object_unref(state4);
}

// Checks the Flutter enabled flag is mapped to ATK flags.
TEST_F(FlAccessibleNodeTest, EnabledFlags) {
  g_autoptr(FlAccessibleNode) node = fl_accessible_node_new(engine, 123, 0);

  // Nodes without an enabled state are treated as enabled.
  FlutterSemanticsFlags flags1 = {};
  flags1.is_enabled = kFlutterTristateNone;
  fl_accessible_node_set_flags(node, &flags1);
  AtkStateSet* state1 = atk_object_ref_state_set(ATK_OBJECT(node));
  EXPECT_TRUE(atk_state_set_contains_state(state1, ATK_STATE_SENSITIVE));
  EXPECT_TRUE(atk_state_set_contains_state(state1, ATK_STATE_ENABLED));
  g_object_unref(state1);

  FlutterSemanticsFlags flags2 = {};
  flags2.is_enabled = kFlutterTristateFalse;
  EXPECT_CALL(mock_gtk, atk_object_notify_state_change(
                            ::testing::_, ATK_STATE_SENSITIVE, FALSE));
  EXPECT_CALL(mock_gtk, atk_object_notify_state_change(
                            ::testing::_, ATK_STATE_ENABLED, FALSE));
  fl_accessible_node_set_flags(node, &flags2);
  AtkStateSet* state2 = atk_object_ref_state_set(ATK_OBJECT(node));
  EXPECT_FALSE(atk_state_set_contains_state(state2, ATK_STATE_SENSITIVE));
  EXPECT_FALSE(atk_state_set_contains_state(state2, ATK_STATE_ENABLED));
  g_object_unref(state2);

  FlutterSemanticsFlags flags3 = {};
  flags3.is_enabled = kFlutterTristateTrue;
  EXPECT_CALL(mock_gtk, atk_object_notify_state_change(
                            ::testing::_, ATK_STATE_SENSITIVE, TRUE));
  EXPECT_CALL(mock_gtk, atk_object_notify_state_change(
                            ::testing::_, ATK_STATE_ENABLED, TRUE));
  fl_accessible_node_set_flags(node, &flags3);
  AtkStateSet* state3 = atk_object_ref_state_set(ATK_OBJECT(node));
  EXPECT_TRUE(atk_state_set_contains_state(state3, ATK_STATE_SENSITIVE));
  EXPECT_TRUE(atk_state_set_contains_state(state3, ATK_STATE_ENABLED));
  g_object_unref(state3);
}

// Checks the Flutter obscured flag is mapped to ATK flags.
TEST_F(FlAccessibleNodeTest, ObscuredFlags) {
  g_autoptr(FlAccessibleNode) node = fl_accessible_node_new(engine, 123, 0);

  FlutterSemanticsFlags flags1 = {};
  flags1.is_obscured = true;
  fl_accessible_node_set_flags(node, &flags1);
  AtkStateSet* state1 = atk_object_ref_state_set(ATK_OBJECT(node));
  EXPECT_FALSE(atk_state_set_contains_state(state1, ATK_STATE_SHOWING));
  g_object_unref(state1);

  FlutterSemanticsFlags flags2 = {};
  flags2.is_obscured = false;
  EXPECT_CALL(mock_gtk, atk_object_notify_state_change(
                            ::testing::_, ATK_STATE_SHOWING, TRUE));
  fl_accessible_node_set_flags(node, &flags2);
  AtkStateSet* state2 = atk_object_ref_state_set(ATK_OBJECT(node));
  EXPECT_TRUE(atk_state_set_contains_state(state2, ATK_STATE_SHOWING));
  g_object_unref(state2);
}

// Checks the Flutter hidden flag is mapped to ATK flags.
TEST_F(FlAccessibleNodeTest, HiddenFlags) {
  g_autoptr(FlAccessibleNode) node = fl_accessible_node_new(engine, 123, 0);

  FlutterSemanticsFlags flags1 = {};
  flags1.is_hidden = true;
  fl_accessible_node_set_flags(node, &flags1);
  AtkStateSet* state1 = atk_object_ref_state_set(ATK_OBJECT(node));
  EXPECT_FALSE(atk_state_set_contains_state(state1, ATK_STATE_VISIBLE));
  g_object_unref(state1);

  FlutterSemanticsFlags flags2 = {};
  flags2.is_hidden = false;
  EXPECT_CALL(mock_gtk, atk_object_notify_state_change(
                            ::testing::_, ATK_STATE_VISIBLE, TRUE));
  fl_accessible_node_set_flags(node, &flags2);
  AtkStateSet* state2 = atk_object_ref_state_set(ATK_OBJECT(node));
  EXPECT_TRUE(atk_state_set_contains_state(state2, ATK_STATE_VISIBLE));
  g_object_unref(state2);
}

// Checks the Flutter read only flag is mapped to ATK flags.
TEST_F(FlAccessibleNodeTest, ReadOnlyFlags) {
  g_autoptr(FlAccessibleNode) node = fl_accessible_node_new(engine, 123, 0);

  FlutterSemanticsFlags flags1 = {};
  flags1.is_read_only = false;
  fl_accessible_node_set_flags(node, &flags1);
  AtkStateSet* state1 = atk_object_ref_state_set(ATK_OBJECT(node));
  EXPECT_FALSE(atk_state_set_contains_state(state1, ATK_STATE_READ_ONLY));
  g_object_unref(state1);

  FlutterSemanticsFlags flags2 = {};
  flags2.is_read_only = true;
  EXPECT_CALL(mock_gtk, atk_object_notify_state_change(
                            ::testing::_, ATK_STATE_READ_ONLY, TRUE));
  fl_accessible_node_set_flags(node, &flags2);
  AtkStateSet* state2 = atk_object_ref_state_set(ATK_OBJECT(node));
  EXPECT_TRUE(atk_state_set_contains_state(state2, ATK_STATE_READ_ONLY));
  g_object_unref(state2);
}

// Checks the Flutter text field flag is mapped to ATK flags.
TEST_F(FlAccessibleNodeTest, TextFieldFlags) {
  g_autoptr(FlAccessibleNode) node = fl_accessible_node_new(engine, 123, 0);

  FlutterSemanticsFlags flags1 = {};
  flags1.is_text_field = false;
  fl_accessible_node_set_flags(node, &flags1);
  AtkStateSet* state1 = atk_object_ref_state_set(ATK_OBJECT(node));
  EXPECT_FALSE(atk_state_set_contains_state(state1, ATK_STATE_EDITABLE));
  g_object_unref(state1);

  FlutterSemanticsFlags flags2 = {};
  flags2.is_text_field = true;
  EXPECT_CALL(mock_gtk, atk_object_notify_state_change(
                            ::testing::_, ATK_STATE_EDITABLE, TRUE));
  EXPECT_CALL(mock_gtk, atk_object_notify_state_change(
                            ::testing::_, ATK_STATE_SINGLE_LINE, TRUE));
  fl_accessible_node_set_flags(node, &flags2);
  AtkStateSet* state2 = atk_object_ref_state_set(ATK_OBJECT(node));
  EXPECT_TRUE(atk_state_set_contains_state(state2, ATK_STATE_EDITABLE));
  EXPECT_TRUE(atk_state_set_contains_state(state2, ATK_STATE_SINGLE_LINE));
  EXPECT_FALSE(atk_state_set_contains_state(state2, ATK_STATE_MULTI_LINE));
  g_object_unref(state2);

  FlutterSemanticsFlags flags3 = {};
  flags3.is_text_field = true;
  flags3.is_multiline = true;
  EXPECT_CALL(mock_gtk, atk_object_notify_state_change(
                            ::testing::_, ATK_STATE_SINGLE_LINE, FALSE));
  EXPECT_CALL(mock_gtk, atk_object_notify_state_change(
                            ::testing::_, ATK_STATE_MULTI_LINE, TRUE));
  fl_accessible_node_set_flags(node, &flags3);
  AtkStateSet* state3 = atk_object_ref_state_set(ATK_OBJECT(node));
  EXPECT_FALSE(atk_state_set_contains_state(state3, ATK_STATE_SINGLE_LINE));
  EXPECT_TRUE(atk_state_set_contains_state(state3, ATK_STATE_MULTI_LINE));
  g_object_unref(state3);
}

TEST_F(FlAccessibleNodeTest, RequiredFlags) {
  g_autoptr(FlAccessibleNode) node = fl_accessible_node_new(engine, 123, 0);

  FlutterSemanticsFlags flags1 = {};
  flags1.is_required = kFlutterTristateFalse;
  fl_accessible_node_set_flags(node, &flags1);
  AtkStateSet* state1 = atk_object_ref_state_set(ATK_OBJECT(node));
  EXPECT_FALSE(atk_state_set_contains_state(state1, ATK_STATE_REQUIRED));
  g_object_unref(state1);

  FlutterSemanticsFlags flags2 = {};
  flags2.is_required = kFlutterTristateTrue;
  EXPECT_CALL(mock_gtk, atk_object_notify_state_change(
                            ::testing::_, ATK_STATE_REQUIRED, TRUE));
  fl_accessible_node_set_flags(node, &flags2);
  AtkStateSet* state2 = atk_object_ref_state_set(ATK_OBJECT(node));
  EXPECT_TRUE(atk_state_set_contains_state(state2, ATK_STATE_REQUIRED));
  g_object_unref(state2);
}

// Checks Flutter flags are mapped to appropriate ATK roles.
TEST_F(FlAccessibleNodeTest, GetRole) {
  g_autoptr(FlAccessibleNode) node = fl_accessible_node_new(engine, 123, 0);

  FlutterSemanticsFlags flags1 = {};
  flags1.is_button = true;
  fl_accessible_node_set_flags(node, &flags1);
  EXPECT_EQ(atk_object_get_role(ATK_OBJECT(node)), ATK_ROLE_PUSH_BUTTON);

  FlutterSemanticsFlags flags2 = {};
  flags2.is_checked = kFlutterCheckStateFalse;
  fl_accessible_node_set_flags(node, &flags2);
  EXPECT_EQ(atk_object_get_role(ATK_OBJECT(node)), ATK_ROLE_CHECK_BOX);

  FlutterSemanticsFlags flags3 = {};
  flags3.is_checked = kFlutterCheckStateFalse;
  flags3.is_in_mutually_exclusive_group = true;
  fl_accessible_node_set_flags(node, &flags3);
  EXPECT_EQ(atk_object_get_role(ATK_OBJECT(node)), ATK_ROLE_RADIO_BUTTON);

  FlutterSemanticsFlags flags4 = {};
  flags4.is_toggled = kFlutterTristateFalse;
  fl_accessible_node_set_flags(node, &flags4);
  EXPECT_EQ(atk_object_get_role(ATK_OBJECT(node)), ATK_ROLE_TOGGLE_BUTTON);

  FlutterSemanticsFlags flags5 = {};
  flags5.is_text_field = true;
  fl_accessible_node_set_flags(node, &flags5);
  EXPECT_EQ(atk_object_get_role(ATK_OBJECT(node)), ATK_ROLE_ENTRY);

  FlutterSemanticsFlags flags6 = {};
  flags6.is_text_field = true;
  flags6.is_obscured = true;
  fl_accessible_node_set_flags(node, &flags6);
  EXPECT_EQ(atk_object_get_role(ATK_OBJECT(node)), ATK_ROLE_PASSWORD_TEXT);

  FlutterSemanticsFlags flags7 = {};
  flags7.is_header = true;
  fl_accessible_node_set_flags(node, &flags7);
  EXPECT_EQ(atk_object_get_role(ATK_OBJECT(node)), ATK_ROLE_HEADER);
}

TEST_F(FlAccessibleNodeTest, LabelRole) {
  g_autoptr(FlAccessibleNode) node = fl_accessible_node_new(engine, 123, 0);
  FlutterSemanticsFlags flags = {};
  fl_accessible_node_set_flags(node, &flags);
  EXPECT_EQ(atk_object_get_role(ATK_OBJECT(node)), ATK_ROLE_PANEL);

  fl_accessible_node_set_name(node, "Hello");
  EXPECT_EQ(atk_object_get_role(ATK_OBJECT(node)), ATK_ROLE_LABEL);

  // Nodes with children are containers.
  g_autoptr(FlAccessibleNode) child = fl_accessible_node_new(engine, 123, 1);
  g_autoptr(GPtrArray) children = g_ptr_array_new();
  g_ptr_array_add(children, child);
  fl_accessible_node_set_children(node, children);
  EXPECT_EQ(atk_object_get_role(ATK_OBJECT(node)), ATK_ROLE_PANEL);
}

TEST_F(FlAccessibleNodeTest, ScrollPaneRole) {
  g_autoptr(FlAccessibleNode) node = fl_accessible_node_new(engine, 123, 0);
  FlutterSemanticsFlags flags = {};
  flags.has_implicit_scrolling = true;
  fl_accessible_node_set_flags(node, &flags);
  EXPECT_EQ(atk_object_get_role(ATK_OBJECT(node)), ATK_ROLE_SCROLL_PANE);
}

// Checks the heading level is exposed as a role and "level" attribute.
TEST_F(FlAccessibleNodeTest, HeadingLevel) {
  g_autoptr(FlAccessibleNode) node = fl_accessible_node_new(engine, 123, 0);

  AtkAttributeSet* attributes = atk_object_get_attributes(ATK_OBJECT(node));
  EXPECT_EQ(attributes, nullptr);
  EXPECT_EQ(atk_object_get_role(ATK_OBJECT(node)), ATK_ROLE_PANEL);

  fl_accessible_node_set_heading_level(node, 2);
  EXPECT_EQ(atk_object_get_role(ATK_OBJECT(node)), ATK_ROLE_HEADING);
  attributes = atk_object_get_attributes(ATK_OBJECT(node));
  ASSERT_EQ(g_slist_length(attributes), 1u);
  AtkAttribute* attribute = static_cast<AtkAttribute*>(attributes->data);
  EXPECT_STREQ(attribute->name, "level");
  EXPECT_STREQ(attribute->value, "2");
  atk_attribute_set_free(attributes);

  fl_accessible_node_set_heading_level(node, 0);
  EXPECT_EQ(atk_object_get_role(ATK_OBJECT(node)), ATK_ROLE_PANEL);
  attributes = atk_object_get_attributes(ATK_OBJECT(node));
  EXPECT_EQ(attributes, nullptr);
}

// Checks live regions are exposed as ATK attributes.
TEST_F(FlAccessibleNodeTest, LiveRegion) {
  g_autoptr(FlAccessibleNode) node = fl_accessible_node_new(engine, 123, 0);

  AtkAttributeSet* attributes = atk_object_get_attributes(ATK_OBJECT(node));
  EXPECT_EQ(attributes, nullptr);

  FlutterSemanticsFlags flags = {.is_live_region = true};
  fl_accessible_node_set_flags(node, &flags);
  attributes = atk_object_get_attributes(ATK_OBJECT(node));
  int live_count = 0;
  for (AtkAttributeSet* a = attributes; a != nullptr; a = a->next) {
    AtkAttribute* attribute = static_cast<AtkAttribute*>(a->data);
    if (g_str_equal(attribute->name, "live") ||
        g_str_equal(attribute->name, "container-live")) {
      EXPECT_STREQ(attribute->value, "polite");
      live_count++;
    }
  }
  EXPECT_EQ(live_count, 2);
  atk_attribute_set_free(attributes);
}

// Checks the identifier is exposed as an "id" attribute.
TEST_F(FlAccessibleNodeTest, Identifier) {
  g_autoptr(FlAccessibleNode) node = fl_accessible_node_new(engine, 123, 0);

  fl_accessible_node_set_identifier(node, "submit-button");
  AtkAttributeSet* attributes = atk_object_get_attributes(ATK_OBJECT(node));
  ASSERT_EQ(g_slist_length(attributes), 1u);
  AtkAttribute* attribute = static_cast<AtkAttribute*>(attributes->data);
  EXPECT_STREQ(attribute->name, "id");
  EXPECT_STREQ(attribute->value, "submit-button");
  atk_attribute_set_free(attributes);

  fl_accessible_node_set_identifier(node, "");
  EXPECT_EQ(atk_object_get_attributes(ATK_OBJECT(node)), nullptr);

  fl_accessible_node_set_identifier(node, nullptr);
  EXPECT_EQ(atk_object_get_attributes(ATK_OBJECT(node)), nullptr);
}

// Checks images are exposed through the AtkImage interface.
TEST_F(FlAccessibleNodeTest, Image) {
  g_autoptr(FlAccessibleNode) node = fl_accessible_node_new(engine, 123, 0);
  fl_accessible_node_set_name(node, "Flutter logo");
  fl_accessible_node_set_extents(node, 10, 20, 30, 40);

  AtkImage* image = ATK_IMAGE(node);
  EXPECT_STREQ(atk_image_get_image_description(image), "Flutter logo");
  gint width, height;
  atk_image_get_image_size(image, &width, &height);
  EXPECT_EQ(width, 30);
  EXPECT_EQ(height, 40);
  gint x, y;
  atk_image_get_image_position(image, &x, &y, ATK_XY_PARENT);
  EXPECT_EQ(x, 10);
  EXPECT_EQ(y, 20);
}

// Checks the node's name is exposed through the AtkText interface so that
// screen readers can read the text content of objects such as headings.
TEST_F(FlAccessibleNodeTest, ExposesTextViaAtkText) {
  g_autoptr(FlAccessibleNode) node = fl_accessible_node_new(engine, 123, 0);
  fl_accessible_node_set_name(node, "Section One");

  EXPECT_EQ(atk_text_get_character_count(ATK_TEXT(node)), 11);

  g_autofree gchar* text = atk_text_get_text(ATK_TEXT(node), 0, -1);
  EXPECT_STREQ(text, "Section One");

  g_autofree gchar* substring = atk_text_get_text(ATK_TEXT(node), 0, 7);
  EXPECT_STREQ(substring, "Section");

  EXPECT_EQ(atk_text_get_character_at_offset(ATK_TEXT(node), 0), gunichar('S'));

  EXPECT_EQ(atk_text_get_caret_offset(ATK_TEXT(node)), -1);
  EXPECT_EQ(atk_text_get_n_selections(ATK_TEXT(node)), 0);

  gint start_offset = -1;
  gint end_offset = -1;
  g_autofree gchar* selection =
      atk_text_get_selection(ATK_TEXT(node), 0, &start_offset, &end_offset);
  EXPECT_EQ(selection, nullptr);
  EXPECT_EQ(start_offset, 0);
  EXPECT_EQ(end_offset, 0);

  start_offset = -1;
  end_offset = -1;
  g_autofree gchar* text_at_offset = atk_text_get_string_at_offset(
      ATK_TEXT(node), 0, ATK_TEXT_GRANULARITY_CHAR, &start_offset, &end_offset);
  EXPECT_STREQ(text_at_offset, "S");
  EXPECT_EQ(start_offset, 0);
  EXPECT_EQ(end_offset, 1);

  start_offset = -1;
  end_offset = -1;
  g_autofree gchar* text_at_line_offset = atk_text_get_string_at_offset(
      ATK_TEXT(node), 0, ATK_TEXT_GRANULARITY_LINE, &start_offset, &end_offset);
  EXPECT_STREQ(text_at_line_offset, "Section One");
  EXPECT_EQ(start_offset, 0);
  EXPECT_EQ(end_offset, 11);

  start_offset = -1;
  end_offset = -1;
  g_autofree gchar* text_out_of_bounds = atk_text_get_string_at_offset(
      ATK_TEXT(node), 100, ATK_TEXT_GRANULARITY_CHAR, &start_offset,
      &end_offset);
  EXPECT_EQ(text_out_of_bounds, nullptr);
  EXPECT_EQ(start_offset, 0);
  EXPECT_EQ(end_offset, 0);
}

// Checks Flutter actions are mapped to the appropriate ATK actions.
TEST_F(FlAccessibleNodeTest, SetActions) {
  g_autoptr(FlAccessibleNode) node = fl_accessible_node_new(engine, 123, 0);
  fl_accessible_node_set_actions(
      node,
      static_cast<FlutterSemanticsAction>(kFlutterSemanticsActionTap |
                                          kFlutterSemanticsActionLongPress),
      nullptr, 0);

  EXPECT_EQ(atk_action_get_n_actions(ATK_ACTION(node)), 2);
  EXPECT_STREQ(atk_action_get_name(ATK_ACTION(node), 0), "Tap");
  EXPECT_STREQ(atk_action_get_name(ATK_ACTION(node), 1), "LongPress");
}

// MOCK_ENGINE_PROC is leaky by design
// NOLINTBEGIN(clang-analyzer-core.StackAddressEscape)
TEST_F(FlAccessibleNodeTest, GrabFocusAndScrollTo) {
  StartEngine();

  std::vector<FlutterSemanticsAction> actions;
  fl_engine_get_embedder_api(engine)->SendSemanticsAction = MOCK_ENGINE_PROC(
      SendSemanticsAction,
      ([&actions](auto engine, const FlutterSendSemanticsActionInfo* info) {
        actions.push_back(info->action);
        return kSuccess;
      }));

  g_autoptr(FlAccessibleNode) node = fl_accessible_node_new(engine, 123, 0);

  // Focus is unsupported, but show on screen is always sent as Flutter
  // forwards it to a scrollable ancestor.
  EXPECT_FALSE(atk_component_grab_focus(ATK_COMPONENT(node)));
  EXPECT_TRUE(
      atk_component_scroll_to(ATK_COMPONENT(node), ATK_SCROLL_ANYWHERE));
  EXPECT_EQ(actions, (std::vector<FlutterSemanticsAction>{
                         kFlutterSemanticsActionShowOnScreen}));

  actions.clear();
  fl_accessible_node_set_actions(node, kFlutterSemanticsActionFocus, nullptr,
                                 0);
  EXPECT_TRUE(atk_component_grab_focus(ATK_COMPONENT(node)));
  EXPECT_EQ(
      actions,
      (std::vector<FlutterSemanticsAction>{kFlutterSemanticsActionFocus}));
}

TEST_F(FlAccessibleNodeTest, SetCustomActions) {
  StartEngine();

  FlutterSemanticsAction sent_action = static_cast<FlutterSemanticsAction>(0);
  int64_t sent_id = -1;
  fl_engine_get_embedder_api(engine)->SendSemanticsAction = MOCK_ENGINE_PROC(
      SendSemanticsAction,
      ([&sent_action, &sent_id](auto engine,
                                const FlutterSendSemanticsActionInfo* info) {
        sent_action = info->action;
        if (info->data_length > 0) {
          g_autoptr(GBytes) data = g_bytes_new(info->data, info->data_length);
          g_autoptr(FlStandardMessageCodec) codec =
              fl_standard_message_codec_new();
          g_autoptr(FlValue) value = fl_message_codec_decode_message(
              FL_MESSAGE_CODEC(codec), data, nullptr);
          sent_id = fl_value_get_int(value);
        }
        return kSuccess;
      }));

  g_autoptr(FlAccessibleNode) node = fl_accessible_node_new(engine, 123, 0);
  FlutterSemanticsCustomAction2 pin = {
      .id = 7,
      .override_action = kFlutterSemanticsActionLongPress,
      .label = "",
      .hint = "Pin"};
  FlutterSemanticsCustomAction2 archive = {
      .id = 8,
      .override_action = static_cast<FlutterSemanticsAction>(-1),
      .label = "Archive"};
  const FlutterSemanticsCustomAction2* custom_actions[] = {&pin, &archive};
  fl_accessible_node_set_actions(
      node,
      static_cast<FlutterSemanticsAction>(kFlutterSemanticsActionTap |
                                          kFlutterSemanticsActionLongPress |
                                          kFlutterSemanticsActionCustomAction),
      custom_actions, 2);

  // Overrides describe the standard action, rather than adding an action.
  EXPECT_EQ(atk_action_get_n_actions(ATK_ACTION(node)), 3);
  EXPECT_STREQ(atk_action_get_name(ATK_ACTION(node), 0), "Tap");
  EXPECT_EQ(atk_action_get_description(ATK_ACTION(node), 0), nullptr);
  EXPECT_STREQ(atk_action_get_name(ATK_ACTION(node), 1), "LongPress");
  EXPECT_STREQ(atk_action_get_description(ATK_ACTION(node), 1), "Pin");
  EXPECT_STREQ(atk_action_get_name(ATK_ACTION(node), 2), "Archive");
  EXPECT_STREQ(atk_action_get_description(ATK_ACTION(node), 2), "Archive");

  EXPECT_TRUE(atk_action_do_action(ATK_ACTION(node), 2));
  EXPECT_EQ(sent_action, kFlutterSemanticsActionCustomAction);
  EXPECT_EQ(sent_id, 8);

  EXPECT_TRUE(atk_action_do_action(ATK_ACTION(node), 1));
  EXPECT_EQ(sent_action, kFlutterSemanticsActionLongPress);

  EXPECT_FALSE(atk_action_do_action(ATK_ACTION(node), 3));
}
// NOLINTEND(clang-analyzer-core.StackAddressEscape)

// The AT-SPI bridge can keep nodes alive past engine teardown. Accessing a
// node after its engine is destroyed must not dereference freed memory.
// https://github.com/flutter/flutter/issues/188660
TEST_F(FlAccessibleNodeTest, SurvivesEngineDestruction) {
  g_autoptr(FlDartProject) project = fl_dart_project_new();
  FlEngine* local_engine = fl_engine_new(project);
  g_autoptr(FlAccessibleNode) node =
      fl_accessible_node_new(local_engine, 123, 0);
  fl_accessible_node_set_actions(node, kFlutterSemanticsActionTap, nullptr, 0);

  // Destroy the engine while the node is still alive.
  g_object_unref(local_engine);

  // Performing an action no longer reaches the engine, but does not crash.
  EXPECT_FALSE(atk_action_do_action(ATK_ACTION(node), 0));
}

// Accessing a node after its parent is destroyed must not dereference freed
// memory.
TEST_F(FlAccessibleNodeTest, SurvivesParentDestruction) {
  FlAccessibleNode* root = fl_accessible_node_new(engine, 123, 0);
  g_autoptr(FlAccessibleNode) child = fl_accessible_node_new(engine, 123, 1);
  fl_accessible_node_set_parent(child, ATK_OBJECT(root), 0);

  // Destroy the parent while the child is still alive.
  g_object_unref(root);

  // The child no longer reports a parent, but does not crash.
  EXPECT_EQ(atk_object_get_parent(ATK_OBJECT(child)), nullptr);
  gint x = 0, y = 0, width = 0, height = 0;
  atk_component_get_extents(ATK_COMPONENT(child), &x, &y, &width, &height,
                            ATK_XY_SCREEN);
}

TEST_F(FlAccessibleNodeTest, ParentCoordinatesDoNotAddAncestorOrigin) {
  g_autoptr(FlAccessibleNode) parent = fl_accessible_node_new(engine, 456, 0);
  g_autoptr(FlAccessibleNode) child = fl_accessible_node_new(engine, 456, 1);
  fl_accessible_node_set_extents(parent, 0, 0, 300, 200);
  FlutterTransformation parent_transform = {1, 0, 70, 0, 1, 90, 0, 0, 1};
  fl_accessible_node_set_transform(parent, &parent_transform);
  fl_accessible_node_set_extents(child, 11, 13, 60, 40);
  fl_accessible_node_set_parent(child, ATK_OBJECT(parent), 0);
  gint x, y, width, height;
  atk_component_get_extents(ATK_COMPONENT(child), &x, &y, &width, &height,
                            ATK_XY_PARENT);
  EXPECT_EQ(x, 11);
  EXPECT_EQ(y, 13);
  EXPECT_EQ(width, 60);
  EXPECT_EQ(height, 40);
}

// Checks that a parent's rect origin does not offset child extents, while
// parent transforms do.
TEST_F(FlAccessibleNodeTest, ParentRectOriginDoesNotOffsetChildExtents) {
  g_autoptr(FlAccessibleNode) parent = fl_accessible_node_new(engine, 123, 0);
  fl_accessible_node_set_extents(parent, 10, 50, 200, 200);
  FlutterTransformation parent_transform = {1, 0, 0, 0, 1, 100, 0, 0, 1};
  fl_accessible_node_set_transform(parent, &parent_transform);

  g_autoptr(FlAccessibleNode) child = fl_accessible_node_new(engine, 123, 1);
  fl_accessible_node_set_extents(child, 0, 0, 200, 100);
  FlutterTransformation child_transform = {1, 0, 0, 0, 1, 100, 0, 0, 1};
  fl_accessible_node_set_transform(child, &child_transform);
  fl_accessible_node_set_parent(child, ATK_OBJECT(parent), 0);

  gint x = 0, y = 0, width = 0, height = 0;
  atk_component_get_extents(ATK_COMPONENT(parent), &x, &y, &width, &height,
                            ATK_XY_WINDOW);
  EXPECT_EQ(x, 10);
  EXPECT_EQ(y, 150);
  EXPECT_EQ(width, 200);
  EXPECT_EQ(height, 200);

  atk_component_get_extents(ATK_COMPONENT(child), &x, &y, &width, &height,
                            ATK_XY_WINDOW);
  EXPECT_EQ(x, 0);
  EXPECT_EQ(y, 200);
  EXPECT_EQ(width, 200);
  EXPECT_EQ(height, 100);

  // ATK_XY_PARENT returns coordinates relative to the immediate parent's
  // bounding box origin: child (0, 200) minus parent (10, 150).
  atk_component_get_extents(ATK_COMPONENT(child), &x, &y, &width, &height,
                            ATK_XY_PARENT);
  EXPECT_EQ(x, -10);
  EXPECT_EQ(y, 50);
  EXPECT_EQ(width, 200);
  EXPECT_EQ(height, 100);
}
