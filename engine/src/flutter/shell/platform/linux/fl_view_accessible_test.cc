// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// Included first as it collides with the X11 headers.
#include "flutter/shell/platform/linux/testing/linux_test.h"
#include "gtest/gtest.h"

#include <string>
#include <vector>

#include "flutter/shell/platform/embedder/test_utils/proc_table_replacement.h"
#include "flutter/shell/platform/linux/fl_accessible_node.h"
#include "flutter/shell/platform/linux/fl_engine_private.h"
#include "flutter/shell/platform/linux/fl_view_accessible.h"
#include "flutter/shell/platform/linux/public/flutter_linux/fl_engine.h"
#include "flutter/shell/platform/linux/testing/mock_gtk.h"
#include "flutter/shell/platform/linux/testing/mock_signal_handler.h"

class FlViewAccessibleTest : public flutter::testing::LinuxTest {};

TEST_F(FlViewAccessibleTest, BuildTree) {
  g_autoptr(FlViewAccessible) accessible = fl_view_accessible_new(engine, 456);

  int32_t children[] = {111, 222};
  FlutterSemanticsFlags flags = {};
  FlutterSemanticsNode2 root_node = {.id = 0,
                                     .label = "root",
                                     .child_count = 2,
                                     .children_in_traversal_order = children,
                                     .flags2 = &flags,
                                     .identifier = ""};
  FlutterSemanticsNode2 child1_node = {
      .id = 111, .label = "child 1", .flags2 = &flags, .heading_level = 1};
  FlutterSemanticsNode2 child2_node = {
      .id = 222, .label = "child 2", .flags2 = &flags};
  FlutterSemanticsNode2* nodes[3] = {&root_node, &child1_node, &child2_node};
  FlutterSemanticsUpdate2 update = {.node_count = 3, .nodes = nodes};
  fl_view_accessible_handle_update_semantics(accessible, &update, 1);

  AtkObject* root_object =
      atk_object_ref_accessible_child(ATK_OBJECT(accessible), 0);
  EXPECT_STREQ(atk_object_get_name(root_object), "root");
  EXPECT_EQ(atk_object_get_index_in_parent(root_object), 0);
  EXPECT_EQ(atk_object_get_n_accessible_children(root_object), 2);

  AtkObject* child1_object = atk_object_ref_accessible_child(root_object, 0);
  EXPECT_STREQ(atk_object_get_name(child1_object), "child 1");
  EXPECT_EQ(atk_object_get_parent(child1_object), root_object);
  EXPECT_EQ(atk_object_get_index_in_parent(child1_object), 0);
  EXPECT_EQ(atk_object_get_n_accessible_children(child1_object), 0);
  EXPECT_EQ(atk_object_get_role(child1_object), ATK_ROLE_HEADING);

  AtkObject* child2_object = atk_object_ref_accessible_child(root_object, 1);
  EXPECT_STREQ(atk_object_get_name(child2_object), "child 2");
  EXPECT_EQ(atk_object_get_parent(child2_object), root_object);
  EXPECT_EQ(atk_object_get_index_in_parent(child2_object), 1);
  EXPECT_EQ(atk_object_get_n_accessible_children(child2_object), 0);
}

TEST_F(FlViewAccessibleTest, CustomActions) {
  g_autoptr(FlViewAccessible) accessible = fl_view_accessible_new(engine, 456);

  int32_t node_actions[] = {1, 2, 3};
  FlutterSemanticsFlags flags = {};
  FlutterSemanticsNode2 root_node = {
      .id = 0,
      .actions = static_cast<FlutterSemanticsAction>(
          kFlutterSemanticsActionTap | kFlutterSemanticsActionCustomAction),
      .label = "Message",
      .custom_accessibility_actions_count = 3,
      .custom_accessibility_actions = node_actions,
      .flags2 = &flags};
  FlutterSemanticsNode2* nodes[1] = {&root_node};
  // Matches what the engine sends for CustomSemanticsAction and
  // CustomSemanticsAction.overridingAction.
  FlutterSemanticsCustomAction2 open = {
      .id = 1,
      .override_action = kFlutterSemanticsActionTap,
      .label = "",
      .hint = "Open message"};
  FlutterSemanticsCustomAction2 reply = {
      .id = 2,
      .override_action = static_cast<FlutterSemanticsAction>(-1),
      .label = "Reply",
      .hint = ""};
  FlutterSemanticsCustomAction2 archive = {
      .id = 3,
      .override_action = static_cast<FlutterSemanticsAction>(-1),
      .label = "Archive",
      .hint = ""};
  FlutterSemanticsCustomAction2* custom_actions[3] = {&open, &reply, &archive};
  FlutterSemanticsUpdate2 update = {.node_count = 1,
                                    .nodes = nodes,
                                    .custom_action_count = 3,
                                    .custom_actions = custom_actions};
  fl_view_accessible_handle_update_semantics(accessible, &update, 1);

  g_autoptr(AtkObject) root_object =
      atk_object_ref_accessible_child(ATK_OBJECT(accessible), 0);
  EXPECT_EQ(atk_action_get_n_actions(ATK_ACTION(root_object)), 3);
  EXPECT_STREQ(atk_action_get_name(ATK_ACTION(root_object), 0), "Tap");
  EXPECT_STREQ(atk_action_get_description(ATK_ACTION(root_object), 0),
               "Open message");
  EXPECT_STREQ(atk_action_get_name(ATK_ACTION(root_object), 1), "Reply");
  EXPECT_STREQ(atk_action_get_name(ATK_ACTION(root_object), 2), "Archive");

  // Custom actions are remembered from previous updates.
  FlutterSemanticsUpdate2 update2 = {.node_count = 1, .nodes = nodes};
  node_actions[0] = 3;
  root_node.custom_accessibility_actions_count = 1;
  fl_view_accessible_handle_update_semantics(accessible, &update2, 1);
  EXPECT_EQ(atk_action_get_n_actions(ATK_ACTION(root_object)), 2);
  EXPECT_STREQ(atk_action_get_name(ATK_ACTION(root_object), 0), "Tap");
  EXPECT_EQ(atk_action_get_description(ATK_ACTION(root_object), 0), nullptr);
  EXPECT_STREQ(atk_action_get_name(ATK_ACTION(root_object), 1), "Archive");
}

static void announcement_cb(FlViewAccessible* accessible,
                            const gchar* message,
                            std::vector<std::string>* announcements) {
  announcements->push_back(message);
}

static void notification_cb(FlViewAccessible* accessible,
                            const gchar* message,
                            gint politeness,
                            std::vector<std::string>* announcements) {
  announcements->push_back(message);
}

// Records announcements made by [accessible] into [announcements]. Returns
// FALSE if ATK doesn't support announcements.
static gboolean record_announcements(FlViewAccessible* accessible,
                                     std::vector<std::string>* announcements) {
  if (atk_get_major_version() == 2 && atk_get_minor_version() >= 50) {
    g_signal_connect(accessible, "notification", G_CALLBACK(notification_cb),
                     announcements);
  } else if (atk_get_major_version() == 2 && atk_get_minor_version() >= 46) {
    g_signal_connect(accessible, "announcement", G_CALLBACK(announcement_cb),
                     announcements);
  } else {
    return FALSE;
  }
  return TRUE;
}

// Checks live regions are announced when they appear or their label changes.
TEST_F(FlViewAccessibleTest, LiveRegion) {
  g_autoptr(FlViewAccessible) accessible = fl_view_accessible_new(engine, 456);
  std::vector<std::string> announcements;
  if (!record_announcements(accessible, &announcements)) {
    GTEST_SKIP() << "ATK doesn't support announcements";
  }

  int32_t children[] = {111};
  FlutterSemanticsFlags root_flags = {};
  FlutterSemanticsFlags live_flags = {.is_live_region = true};
  FlutterSemanticsNode2 root_node = {.id = 0,
                                     .label = "",
                                     .child_count = 1,
                                     .children_in_traversal_order = children,
                                     .flags2 = &root_flags};
  FlutterSemanticsNode2 live_node = {
      .id = 111, .label = "Saved", .flags2 = &live_flags};
  FlutterSemanticsNode2* nodes[2] = {&root_node, &live_node};
  FlutterSemanticsUpdate2 update = {.node_count = 2, .nodes = nodes};
  fl_view_accessible_handle_update_semantics(accessible, &update, 1);
  EXPECT_EQ(announcements, std::vector<std::string>{"Saved"});

  // Unchanged labels are not announced again.
  fl_view_accessible_handle_update_semantics(accessible, &update, 1);
  EXPECT_EQ(announcements.size(), 1u);

  live_node.label = "Deleted";
  fl_view_accessible_handle_update_semantics(accessible, &update, 1);
  EXPECT_EQ(announcements, (std::vector<std::string>{"Saved", "Deleted"}));
}

// Checks label changes outside live regions are not announced.
TEST_F(FlViewAccessibleTest, NonLiveRegionNotAnnounced) {
  g_autoptr(FlViewAccessible) accessible = fl_view_accessible_new(engine, 456);
  std::vector<std::string> announcements;
  if (!record_announcements(accessible, &announcements)) {
    GTEST_SKIP() << "ATK doesn't support announcements";
  }

  int32_t children[] = {111};
  FlutterSemanticsFlags flags = {};
  FlutterSemanticsNode2 root_node = {.id = 0,
                                     .label = "",
                                     .child_count = 1,
                                     .children_in_traversal_order = children,
                                     .flags2 = &flags};
  FlutterSemanticsNode2 title_node = {
      .id = 111, .label = "Title", .flags2 = &flags};
  FlutterSemanticsNode2* nodes[2] = {&root_node, &title_node};
  FlutterSemanticsUpdate2 update = {.node_count = 2, .nodes = nodes};
  fl_view_accessible_handle_update_semantics(accessible, &update, 1);

  title_node.label = "New title";
  fl_view_accessible_handle_update_semantics(accessible, &update, 1);
  EXPECT_TRUE(announcements.empty());
}

// Checks a snackbar with an action, as produced by the Material SnackBar
// widget, is announced once and its action remains available.
TEST_F(FlViewAccessibleTest, SnackBar) {
  g_autoptr(FlViewAccessible) accessible = fl_view_accessible_new(engine, 456);
  std::vector<std::string> announcements;
  if (!record_announcements(accessible, &announcements)) {
    GTEST_SKIP() << "ATK doesn't support announcements";
  }

  int32_t root_children[] = {111};
  FlutterSemanticsFlags flags = {};
  FlutterSemanticsNode2 root_node = {
      .id = 0,
      .label = "",
      .child_count = 1,
      .children_in_traversal_order = root_children,
      .flags2 = &flags};
  FlutterSemanticsNode2 page_node = {
      .id = 111, .label = "Inbox", .flags2 = &flags};
  FlutterSemanticsNode2* nodes[2] = {&root_node, &page_node};
  FlutterSemanticsUpdate2 update = {.node_count = 2, .nodes = nodes};
  fl_view_accessible_handle_update_semantics(accessible, &update, 1);
  EXPECT_TRUE(announcements.empty());

  // Show the snackbar, a live region containing the message with a button
  // child for the action.
  int32_t root_children2[] = {111, 222};
  root_node.child_count = 2;
  root_node.children_in_traversal_order = root_children2;
  int32_t snackbar_children[] = {333};
  FlutterSemanticsFlags snackbar_flags = {.is_live_region = true};
  FlutterSemanticsNode2 snackbar_node = {
      .id = 222,
      .actions = kFlutterSemanticsActionDismiss,
      .label = "Draft deleted",
      .child_count = 1,
      .children_in_traversal_order = snackbar_children,
      .flags2 = &snackbar_flags};
  FlutterSemanticsFlags button_flags = {.is_enabled = kFlutterTristateTrue,
                                        .is_focused = kFlutterTristateFalse,
                                        .is_button = true};
  FlutterSemanticsNode2 button_node = {
      .id = 333,
      .actions = static_cast<FlutterSemanticsAction>(
          kFlutterSemanticsActionTap | kFlutterSemanticsActionFocus),
      .label = "Undo",
      .flags2 = &button_flags};
  FlutterSemanticsNode2* nodes2[3] = {&root_node, &snackbar_node, &button_node};
  FlutterSemanticsUpdate2 update2 = {.node_count = 3, .nodes = nodes2};
  fl_view_accessible_handle_update_semantics(accessible, &update2, 1);
  EXPECT_EQ(announcements, std::vector<std::string>{"Draft deleted"});

  // Focusing the action doesn't announce the snackbar again.
  button_flags.is_focused = kFlutterTristateTrue;
  FlutterSemanticsNode2* nodes3[2] = {&snackbar_node, &button_node};
  FlutterSemanticsUpdate2 update3 = {.node_count = 2, .nodes = nodes3};
  fl_view_accessible_handle_update_semantics(accessible, &update3, 1);
  EXPECT_EQ(announcements.size(), 1u);

  g_autoptr(AtkObject) root_object =
      atk_object_ref_accessible_child(ATK_OBJECT(accessible), 0);
  g_autoptr(AtkObject) snackbar_object =
      atk_object_ref_accessible_child(root_object, 1);
  g_autoptr(AtkObject) button_object =
      atk_object_ref_accessible_child(snackbar_object, 0);
  EXPECT_STREQ(atk_object_get_name(button_object), "Undo");
  EXPECT_EQ(atk_object_get_role(button_object), ATK_ROLE_PUSH_BUTTON);
  EXPECT_STREQ(atk_action_get_name(ATK_ACTION(button_object), 0), "Tap");
}

// Checks the topmost child is found at a point when children overlap.
TEST_F(FlViewAccessibleTest, HitTest) {
  g_autoptr(FlViewAccessible) accessible = fl_view_accessible_new(engine, 456);

  // The dialog is last in traversal order but first in hit test order, as it
  // is drawn over the page.
  int32_t traversal_order[] = {111, 222};
  int32_t hit_test_order[] = {222, 111};
  FlutterSemanticsFlags flags = {};
  FlutterSemanticsNode2 root_node = {
      .id = 0,
      .label = "root",
      .rect = {0, 0, 100, 100},
      .transform = {1, 0, 0, 0, 1, 0, 0, 0, 1},
      .child_count = 2,
      .children_in_traversal_order = traversal_order,
      .children_in_hit_test_order = hit_test_order,
      .flags2 = &flags};
  FlutterSemanticsNode2 page_node = {.id = 111,
                                     .label = "page",
                                     .rect = {0, 0, 100, 100},
                                     .transform = {1, 0, 0, 0, 1, 0, 0, 0, 1},
                                     .flags2 = &flags};
  FlutterSemanticsNode2 dialog_node = {.id = 222,
                                       .label = "dialog",
                                       .rect = {25, 25, 75, 75},
                                       .transform = {1, 0, 0, 0, 1, 0, 0, 0, 1},
                                       .flags2 = &flags};
  FlutterSemanticsNode2* nodes[3] = {&root_node, &page_node, &dialog_node};
  FlutterSemanticsUpdate2 update = {.node_count = 3, .nodes = nodes};
  fl_view_accessible_handle_update_semantics(accessible, &update, 1);

  g_autoptr(AtkObject) root_object =
      atk_object_ref_accessible_child(ATK_OBJECT(accessible), 0);

  g_autoptr(AtkObject) dialog_object = atk_component_ref_accessible_at_point(
      ATK_COMPONENT(root_object), 50, 50, ATK_XY_PARENT);
  ASSERT_NE(dialog_object, nullptr);
  EXPECT_STREQ(atk_object_get_name(dialog_object), "dialog");

  g_autoptr(AtkObject) page_object = atk_component_ref_accessible_at_point(
      ATK_COMPONENT(root_object), 10, 10, ATK_XY_PARENT);
  ASSERT_NE(page_object, nullptr);
  EXPECT_STREQ(atk_object_get_name(page_object), "page");

  EXPECT_EQ(atk_component_ref_accessible_at_point(ATK_COMPONENT(root_object),
                                                  150, 150, ATK_XY_PARENT),
            nullptr);
}

TEST_F(FlViewAccessibleTest, Slider) {
  g_autoptr(FlViewAccessible) accessible = fl_view_accessible_new(engine, 456);

  int32_t children[] = {111};
  FlutterSemanticsFlags root_flags = {};
  FlutterSemanticsFlags slider_flags = {.is_slider = true};
  FlutterSemanticsNode2 root_node = {.id = 0,
                                     .child_count = 1,
                                     .children_in_traversal_order = children,
                                     .flags2 = &root_flags};
  FlutterSemanticsNode2 slider_node = {
      .id = 111, .value = "25%", .flags2 = &slider_flags};
  FlutterSemanticsNode2* nodes[2] = {&root_node, &slider_node};
  FlutterSemanticsUpdate2 update = {.node_count = 2, .nodes = nodes};
  fl_view_accessible_handle_update_semantics(accessible, &update);

  AtkObject* root_object =
      atk_object_ref_accessible_child(ATK_OBJECT(accessible), 0);
  EXPECT_FALSE(ATK_IS_VALUE(root_object));

  AtkObject* slider_object = atk_object_ref_accessible_child(root_object, 0);
  EXPECT_EQ(atk_object_get_role(slider_object), ATK_ROLE_SLIDER);
  ASSERT_TRUE(ATK_IS_VALUE(slider_object));
  gdouble value;
  g_autofree gchar* text = nullptr;
  atk_value_get_value_and_text(ATK_VALUE(slider_object), &value, &text);
  EXPECT_EQ(value, 25);
  EXPECT_STREQ(text, "25%");

  int changed_count = 0, notify_count = 0;
  g_signal_connect_swapped(slider_object, "value-changed",
                           G_CALLBACK(+[](int* count) { (*count)++; }),
                           &changed_count);
  g_signal_connect_swapped(slider_object, "notify::accessible-value",
                           G_CALLBACK(+[](int* count) { (*count)++; }),
                           &notify_count);

  slider_node.value = "50%";
  slider_node.min_value = "20";
  slider_node.max_value = "60";
  FlutterSemanticsNode2* changed_nodes[1] = {&slider_node};
  FlutterSemanticsUpdate2 changed_update = {.node_count = 1,
                                            .nodes = changed_nodes};
  fl_view_accessible_handle_update_semantics(accessible, &changed_update);
  EXPECT_EQ(changed_count, 1);
  EXPECT_EQ(notify_count, 1);

  g_clear_pointer(&text, g_free);
  atk_value_get_value_and_text(ATK_VALUE(slider_object), &value, &text);
  EXPECT_EQ(value, 40);
  EXPECT_STREQ(text, "50%");
  AtkRange* range = atk_value_get_range(ATK_VALUE(slider_object));
  ASSERT_NE(range, nullptr);
  EXPECT_EQ(atk_range_get_lower_limit(range), 20);
  EXPECT_EQ(atk_range_get_upper_limit(range), 60);
  atk_range_free(range);

  fl_view_accessible_handle_update_semantics(accessible, &changed_update);
  EXPECT_EQ(changed_count, 1);
  EXPECT_EQ(notify_count, 1);
}

TEST_F(FlViewAccessibleTest, TextFieldValue) {
  g_autoptr(FlViewAccessible) accessible = fl_view_accessible_new(engine, 456);

  FlutterSemanticsFlags flags = {.is_text_field = true};
  FlutterSemanticsNode2 text_field_node = {
      .id = 0, .value = "Flutter", .flags2 = &flags};
  FlutterSemanticsNode2* nodes[1] = {&text_field_node};
  FlutterSemanticsUpdate2 update = {.node_count = 1, .nodes = nodes};
  fl_view_accessible_handle_update_semantics(accessible, &update);

  AtkObject* text_field =
      atk_object_ref_accessible_child(ATK_OBJECT(accessible), 0);
  ASSERT_TRUE(ATK_IS_TEXT(text_field));
  g_autofree gchar* text = atk_text_get_text(ATK_TEXT(text_field), 0, -1);
  EXPECT_STREQ(text, "Flutter");
}

TEST_F(FlViewAccessibleTest, AddRemoveChildren) {
  g_autoptr(FlViewAccessible) accessible = fl_view_accessible_new(engine, 456);

  FlutterSemanticsFlags flags = {};
  FlutterSemanticsNode2 root_node = {
      .id = 0, .label = "root", .child_count = 0, .flags2 = &flags};
  FlutterSemanticsNode2* nodes[1] = {&root_node};
  FlutterSemanticsUpdate2 update = {.node_count = 1, .nodes = nodes};
  fl_view_accessible_handle_update_semantics(accessible, &update, 1);

  AtkObject* root_object =
      atk_object_ref_accessible_child(ATK_OBJECT(accessible), 0);
  EXPECT_EQ(atk_object_get_n_accessible_children(root_object), 0);

  // add child1
  AtkObject* child1_object = nullptr;
  FlutterSemanticsNode2 child1_node = {
      .id = 111, .label = "child 1", .flags2 = &flags};
  {
    flutter::testing::MockSignalHandler2<gint, AtkObject*> child1_added(
        root_object, "children-changed::add");
    EXPECT_SIGNAL2(child1_added, ::testing::Eq(0), ::testing::A<AtkObject*>())
        .WillOnce(::testing::SaveArg<1>(&child1_object));

    int32_t children[] = {111};
    root_node.child_count = 1;
    root_node.children_in_traversal_order = children;
    FlutterSemanticsNode2* nodes[2] = {&root_node, &child1_node};
    FlutterSemanticsUpdate2 update = {.node_count = 2, .nodes = nodes};
    fl_view_accessible_handle_update_semantics(accessible, &update, 1);
  }

  EXPECT_EQ(atk_object_get_n_accessible_children(root_object), 1);
  EXPECT_EQ(atk_object_ref_accessible_child(root_object, 0), child1_object);

  EXPECT_STREQ(atk_object_get_name(child1_object), "child 1");
  EXPECT_EQ(atk_object_get_parent(child1_object), root_object);
  EXPECT_EQ(atk_object_get_index_in_parent(child1_object), 0);
  EXPECT_EQ(atk_object_get_n_accessible_children(child1_object), 0);

  // add child2
  AtkObject* child2_object = nullptr;
  FlutterSemanticsNode2 child2_node = {
      .id = 222, .label = "child 2", .flags2 = &flags};
  {
    flutter::testing::MockSignalHandler2<gint, AtkObject*> child2_added(
        root_object, "children-changed::add");
    EXPECT_SIGNAL2(child2_added, ::testing::Eq(1), ::testing::A<AtkObject*>())
        .WillOnce(::testing::SaveArg<1>(&child2_object));

    int32_t children[] = {111, 222};
    root_node.child_count = 2;
    root_node.children_in_traversal_order = children;
    FlutterSemanticsNode2* nodes[3] = {&root_node, &child1_node, &child2_node};
    FlutterSemanticsUpdate2 update = {.node_count = 3, .nodes = nodes};
    fl_view_accessible_handle_update_semantics(accessible, &update, 1);
  }

  EXPECT_EQ(atk_object_get_n_accessible_children(root_object), 2);
  EXPECT_EQ(atk_object_ref_accessible_child(root_object, 0), child1_object);
  EXPECT_EQ(atk_object_ref_accessible_child(root_object, 1), child2_object);

  EXPECT_STREQ(atk_object_get_name(child1_object), "child 1");
  EXPECT_EQ(atk_object_get_parent(child1_object), root_object);
  EXPECT_EQ(atk_object_get_index_in_parent(child1_object), 0);
  EXPECT_EQ(atk_object_get_n_accessible_children(child1_object), 0);

  EXPECT_STREQ(atk_object_get_name(child2_object), "child 2");
  EXPECT_EQ(atk_object_get_parent(child2_object), root_object);
  EXPECT_EQ(atk_object_get_index_in_parent(child2_object), 1);
  EXPECT_EQ(atk_object_get_n_accessible_children(child2_object), 0);

  // remove child1
  {
    flutter::testing::MockSignalHandler2<gint, AtkObject*> child1_removed(
        root_object, "children-changed::remove");
    EXPECT_SIGNAL2(child1_removed, ::testing::Eq(0),
                   ::testing::Eq(child1_object));

    const int32_t children[] = {222};
    root_node.child_count = 1;
    root_node.children_in_traversal_order = children;
    FlutterSemanticsNode2* nodes[3] = {&root_node, &child2_node};
    FlutterSemanticsUpdate2 update = {.node_count = 2, .nodes = nodes};
    fl_view_accessible_handle_update_semantics(accessible, &update, 1);
  }

  EXPECT_EQ(atk_object_get_n_accessible_children(root_object), 1);
  EXPECT_EQ(atk_object_ref_accessible_child(root_object, 0), child2_object);

  EXPECT_STREQ(atk_object_get_name(child2_object), "child 2");
  EXPECT_EQ(atk_object_get_parent(child2_object), root_object);
  EXPECT_EQ(atk_object_get_index_in_parent(child2_object), 0);
  EXPECT_EQ(atk_object_get_n_accessible_children(child2_object), 0);

  // remove child2
  {
    flutter::testing::MockSignalHandler2<gint, AtkObject*> child2_removed(
        root_object, "children-changed::remove");
    EXPECT_SIGNAL2(child2_removed, ::testing::Eq(0),
                   ::testing::Eq(child2_object));

    root_node.child_count = 0;
    FlutterSemanticsNode2* nodes[1] = {&root_node};
    FlutterSemanticsUpdate2 update = {.node_count = 1, .nodes = nodes};
    fl_view_accessible_handle_update_semantics(accessible, &update, 1);
  }

  EXPECT_EQ(atk_object_get_n_accessible_children(root_object), 0);
}

// An assistive technology that reads the tree without registering for events
// enables semantics. Embedding the view does not.
TEST_F(FlViewAccessibleTest, ReadingEnablesSemantics) {
  StartEngine();

  int calls = 0;
  fl_engine_get_embedder_api(engine)->UpdateSemanticsEnabled = MOCK_ENGINE_PROC(
      UpdateSemanticsEnabled, ([&calls](auto engine, bool enabled) {
        EXPECT_TRUE(enabled);
        calls++;
        return kSuccess;
      }));

  g_autoptr(FlViewAccessible) accessible = fl_view_accessible_new(engine, 456);

  // The ATK bridge counts the children when it embeds the view.
  atk_object_get_n_accessible_children(ATK_OBJECT(accessible));
  EXPECT_EQ(calls, 0);

  atk_object_get_role(ATK_OBJECT(accessible));
  EXPECT_GT(calls, 0);
}

// Checks children are re-ordered to match the traversal order, and new children
// are inserted at their traversal position.
TEST_F(FlViewAccessibleTest, ReorderChildren) {
  g_autoptr(FlViewAccessible) accessible = fl_view_accessible_new(engine, 456);

  FlutterSemanticsFlags flags = {};
  int32_t children1[] = {111, 222, 333};
  FlutterSemanticsNode2 root_node = {.id = 0,
                                     .label = "root",
                                     .child_count = 3,
                                     .children_in_traversal_order = children1,
                                     .flags2 = &flags};
  FlutterSemanticsNode2 child1_node = {
      .id = 111, .label = "child 1", .flags2 = &flags};
  FlutterSemanticsNode2 child2_node = {
      .id = 222, .label = "child 2", .flags2 = &flags};
  FlutterSemanticsNode2 child3_node = {
      .id = 333, .label = "child 3", .flags2 = &flags};
  FlutterSemanticsNode2 child4_node = {
      .id = 444, .label = "child 4", .flags2 = &flags};
  FlutterSemanticsNode2* nodes1[4] = {&root_node, &child1_node, &child2_node,
                                      &child3_node};
  FlutterSemanticsUpdate2 update1 = {.node_count = 4, .nodes = nodes1};
  fl_view_accessible_handle_update_semantics(accessible, &update1, 1);

  AtkObject* root_object =
      atk_object_ref_accessible_child(ATK_OBJECT(accessible), 0);

  auto check_children = [root_object](std::vector<const char*> names) {
    ASSERT_EQ(atk_object_get_n_accessible_children(root_object),
              static_cast<gint>(names.size()));
    for (size_t i = 0; i < names.size(); i++) {
      g_autoptr(AtkObject) child =
          atk_object_ref_accessible_child(root_object, i);
      EXPECT_STREQ(atk_object_get_name(child), names[i]);
      EXPECT_EQ(atk_object_get_index_in_parent(child), static_cast<gint>(i));
    }
  };
  check_children({"child 1", "child 2", "child 3"});

  // Reverse.
  int32_t children2[] = {333, 222, 111};
  root_node.children_in_traversal_order = children2;
  FlutterSemanticsNode2* nodes2[1] = {&root_node};
  FlutterSemanticsUpdate2 update2 = {.node_count = 1, .nodes = nodes2};
  fl_view_accessible_handle_update_semantics(accessible, &update2, 1);
  check_children({"child 3", "child 2", "child 1"});

  // Insert at the start.
  int32_t children3[] = {444, 333, 222, 111};
  root_node.child_count = 4;
  root_node.children_in_traversal_order = children3;
  {
    flutter::testing::MockSignalHandler2<gint, AtkObject*> child4_added(
        root_object, "children-changed::add");
    EXPECT_SIGNAL2(child4_added, ::testing::Eq(0), ::testing::A<AtkObject*>());

    FlutterSemanticsNode2* nodes3[2] = {&root_node, &child4_node};
    FlutterSemanticsUpdate2 update3 = {.node_count = 2, .nodes = nodes3};
    fl_view_accessible_handle_update_semantics(accessible, &update3, 1);
  }
  check_children({"child 4", "child 3", "child 2", "child 1"});
}

TEST_F(FlViewAccessibleTest, RemovedNodesAreFreed) {
  g_autoptr(FlViewAccessible) accessible = fl_view_accessible_new(engine, 456);

  FlutterSemanticsFlags flags = {};
  int32_t root_children[] = {111, 222};
  int32_t child1_children[] = {333};
  FlutterSemanticsNode2 root_node = {
      .id = 0,
      .child_count = 2,
      .children_in_traversal_order = root_children,
      .flags2 = &flags};
  FlutterSemanticsNode2 child1_node = {
      .id = 111,
      .child_count = 1,
      .children_in_traversal_order = child1_children,
      .flags2 = &flags};
  FlutterSemanticsNode2 child2_node = {.id = 222, .flags2 = &flags};
  FlutterSemanticsNode2 grandchild_node = {.id = 333, .flags2 = &flags};
  FlutterSemanticsNode2* nodes[4] = {&root_node, &child1_node, &child2_node,
                                     &grandchild_node};
  FlutterSemanticsUpdate2 update = {.node_count = 4, .nodes = nodes};
  fl_view_accessible_handle_update_semantics(accessible, &update, 1);

  g_autoptr(AtkObject) root_object =
      atk_object_ref_accessible_child(ATK_OBJECT(accessible), 0);
  AtkObject* child1_object = atk_object_ref_accessible_child(root_object, 0);
  AtkObject* grandchild_object =
      atk_object_ref_accessible_child(child1_object, 0);
  AtkObject* child2_object = atk_object_ref_accessible_child(root_object, 1);
  g_object_unref(child1_object);
  g_object_unref(grandchild_object);
  g_object_unref(child2_object);
  g_object_add_weak_pointer(G_OBJECT(child2_object),
                            reinterpret_cast<gpointer*>(&child2_object));
  g_object_add_weak_pointer(G_OBJECT(child1_object),
                            reinterpret_cast<gpointer*>(&child1_object));
  g_object_add_weak_pointer(G_OBJECT(grandchild_object),
                            reinterpret_cast<gpointer*>(&grandchild_object));

  // Remove child1 and move the grandchild under child2.
  int32_t new_root_children[] = {222};
  int32_t child2_children[] = {333};
  root_node.child_count = 1;
  root_node.children_in_traversal_order = new_root_children;
  child2_node.child_count = 1;
  child2_node.children_in_traversal_order = child2_children;
  FlutterSemanticsNode2* nodes2[2] = {&root_node, &child2_node};
  FlutterSemanticsUpdate2 update2 = {.node_count = 2, .nodes = nodes2};
  fl_view_accessible_handle_update_semantics(accessible, &update2, 1);

  EXPECT_EQ(child1_object, nullptr);
  ASSERT_NE(grandchild_object, nullptr);
  EXPECT_EQ(atk_object_get_parent(grandchild_object), child2_object);

  // Remove the grandchild.
  child2_node.child_count = 0;
  FlutterSemanticsNode2* nodes3[1] = {&child2_node};
  FlutterSemanticsUpdate2 update3 = {.node_count = 1, .nodes = nodes3};
  fl_view_accessible_handle_update_semantics(accessible, &update3, 1);

  EXPECT_EQ(grandchild_object, nullptr);

  // Add another child to the root.
  int32_t root_children2[] = {222, 444};
  root_node.child_count = 2;
  root_node.children_in_traversal_order = root_children2;
  FlutterSemanticsNode2 child3_node = {.id = 444, .flags2 = &flags};
  FlutterSemanticsNode2* nodes4[2] = {&root_node, &child3_node};
  FlutterSemanticsUpdate2 update4 = {.node_count = 2, .nodes = nodes4};
  fl_view_accessible_handle_update_semantics(accessible, &update4, 1);

  AtkObject* child3_object = atk_object_ref_accessible_child(root_object, 1);
  g_object_unref(child3_object);
  g_object_add_weak_pointer(G_OBJECT(child3_object),
                            reinterpret_cast<gpointer*>(&child3_object));

  // Move child3 under child2 while removing child2 from the tree.
  int32_t child2_children2[] = {444};
  root_node.child_count = 0;
  child2_node.child_count = 1;
  child2_node.children_in_traversal_order = child2_children2;
  FlutterSemanticsNode2* nodes5[2] = {&root_node, &child2_node};
  FlutterSemanticsUpdate2 update5 = {.node_count = 2, .nodes = nodes5};
  fl_view_accessible_handle_update_semantics(accessible, &update5, 1);

  EXPECT_EQ(child2_object, nullptr);
  EXPECT_EQ(child3_object, nullptr);
}

// Checks removed nodes are marked as defunct.
TEST_F(FlViewAccessibleTest, RemovedNodesAreDefunct) {
  ::testing::NiceMock<flutter::testing::MockGtk> mock_gtk;
  g_autoptr(FlViewAccessible) accessible = fl_view_accessible_new(engine, 456);

  FlutterSemanticsFlags flags = {};
  int32_t root_children[] = {111};
  FlutterSemanticsNode2 root_node = {
      .id = 0,
      .child_count = 1,
      .children_in_traversal_order = root_children,
      .flags2 = &flags};
  FlutterSemanticsNode2 child_node = {.id = 111, .flags2 = &flags};
  FlutterSemanticsNode2* nodes[2] = {&root_node, &child_node};
  FlutterSemanticsUpdate2 update = {.node_count = 2, .nodes = nodes};
  fl_view_accessible_handle_update_semantics(accessible, &update, 1);

  g_autoptr(AtkObject) root_object =
      atk_object_ref_accessible_child(ATK_OBJECT(accessible), 0);
  g_autoptr(AtkObject) child_object =
      atk_object_ref_accessible_child(root_object, 0);
  g_autoptr(AtkStateSet) state_set = atk_object_ref_state_set(child_object);
  EXPECT_FALSE(atk_state_set_contains_state(state_set, ATK_STATE_DEFUNCT));

  root_node.child_count = 0;
  FlutterSemanticsNode2* nodes2[1] = {&root_node};
  FlutterSemanticsUpdate2 update2 = {.node_count = 1, .nodes = nodes2};
  EXPECT_CALL(mock_gtk, atk_object_notify_state_change(
                            child_object, ATK_STATE_DEFUNCT, TRUE));
  fl_view_accessible_handle_update_semantics(accessible, &update2, 1);

  g_autoptr(AtkStateSet) removed_state_set =
      atk_object_ref_state_set(child_object);
  EXPECT_TRUE(
      atk_state_set_contains_state(removed_state_set, ATK_STATE_DEFUNCT));
  EXPECT_FALSE(
      atk_state_set_contains_state(removed_state_set, ATK_STATE_VISIBLE));
  g_autoptr(AtkStateSet) root_state_set = atk_object_ref_state_set(root_object);
  EXPECT_FALSE(atk_state_set_contains_state(root_state_set, ATK_STATE_DEFUNCT));
}

// Screen readers find content by its location on screen. When at-spi2-atk
// embeds a plug it replaces the extents lookup with a D-Bus call that can't
// work for an in-process plug. Check the content still reports the extents of
// the widget containing it.
TEST_F(FlViewAccessibleTest, ExtentsMatchParentAfterAtSpiEmbed) {
  g_autoptr(FlViewAccessible) accessible = fl_view_accessible_new(engine, 456);
  g_autoptr(FlAccessibleNode) parent = fl_accessible_node_new(engine, 456, 0);
  fl_accessible_node_set_extents(parent, 10, 20, 30, 40);
  atk_object_set_parent(ATK_OBJECT(accessible), ATK_OBJECT(parent));

  // Simulate at-spi2-atk embedding.
  AtkComponentIface* iface = ATK_COMPONENT_GET_IFACE(accessible);
  iface->get_extents = [](AtkComponent* component, gint* x, gint* y,
                          gint* width, gint* height, AtkCoordType coord_type) {
    *x = *y = *width = *height = -1;
  };
  atk_object_get_n_accessible_children(ATK_OBJECT(accessible));

  gint x, y, width, height;
  atk_component_get_extents(ATK_COMPONENT(accessible), &x, &y, &width, &height,
                            ATK_XY_SCREEN);
  EXPECT_EQ(x, 10);
  EXPECT_EQ(y, 20);
  EXPECT_EQ(width, 30);
  EXPECT_EQ(height, 40);
}

TEST_F(FlViewAccessibleTest, ParentRectOriginDoesNotOffsetChildExtents) {
  g_autoptr(FlViewAccessible) accessible = fl_view_accessible_new(engine, 456);

  int32_t root_children[] = {1};
  int32_t group_children[] = {2};
  FlutterSemanticsFlags flags = {};
  FlutterSemanticsNode2 root_node = {
      .id = 0,
      .label = "root",
      .rect = {0, 0, 800, 600},
      .transform = {1, 0, 0, 0, 1, 0, 0, 0, 1},
      .child_count = 1,
      .children_in_traversal_order = root_children,
      .flags2 = &flags,
      .identifier = ""};
  FlutterSemanticsNode2 group_node = {
      .id = 1,
      .label = "group",
      .rect = {0, 50, 200, 250},
      .transform = {1, 0, 0, 0, 1, 100, 0, 0, 1},
      .child_count = 1,
      .children_in_traversal_order = group_children,
      .flags2 = &flags,
      .identifier = ""};
  FlutterSemanticsNode2 child_node = {
      .id = 2,
      .label = "child",
      .rect = {0, 0, 200, 100},
      .transform = {1, 0, 0, 0, 1, 100, 0, 0, 1},
      .flags2 = &flags,
      .identifier = ""};
  FlutterSemanticsNode2* nodes[3] = {&root_node, &group_node, &child_node};
  FlutterSemanticsUpdate2 update = {.node_count = 3, .nodes = nodes};
  fl_view_accessible_handle_update_semantics(accessible, &update, 1);

  g_autoptr(AtkObject) root_object =
      atk_object_ref_accessible_child(ATK_OBJECT(accessible), 0);
  g_autoptr(AtkObject) group_object =
      atk_object_ref_accessible_child(root_object, 0);
  g_autoptr(AtkObject) child_object =
      atk_object_ref_accessible_child(group_object, 0);

  gint x = 0, y = 0, width = 0, height = 0;
  atk_component_get_extents(ATK_COMPONENT(group_object), &x, &y, &width,
                            &height, ATK_XY_WINDOW);
  EXPECT_EQ(x, 0);
  EXPECT_EQ(y, 150);
  EXPECT_EQ(width, 200);
  EXPECT_EQ(height, 200);

  atk_component_get_extents(ATK_COMPONENT(child_object), &x, &y, &width,
                            &height, ATK_XY_WINDOW);
  EXPECT_EQ(x, 0);
  EXPECT_EQ(y, 200);
  EXPECT_EQ(width, 200);
  EXPECT_EQ(height, 100);
}

TEST_F(FlViewAccessibleTest, ExtentsScaledByScaleFactor) {
  g_autoptr(FlViewAccessible) accessible = fl_view_accessible_new(engine, 456);

  int32_t root_children[] = {1, 2};
  int32_t group_children[] = {3, 4};
  FlutterSemanticsFlags flags = {};
  FlutterSemanticsNode2 root_node = {
      .id = 0,
      .label = "root",
      .rect = {0, 0, 1600, 1200},
      .transform = {1, 0, 0, 0, 1, 0, 0, 0, 1},
      .child_count = 2,
      .children_in_traversal_order = root_children,
      .flags2 = &flags,
      .identifier = ""};
  FlutterSemanticsNode2 button_node = {
      .id = 1,
      .label = "button",
      .rect = {0, 0, 400, 80},
      .transform = {2, 0, 0, 0, 2, 400, 0, 0, 1},
      .flags2 = &flags,
      .identifier = ""};
  FlutterSemanticsNode2 group_node = {
      .id = 2,
      .label = "group",
      .rect = {0, 50, 200, 250},
      .transform = {2, 0, 0, 0, 2, 200, 0, 0, 1},
      .child_count = 2,
      .children_in_traversal_order = group_children,
      .flags2 = &flags,
      .identifier = ""};
  FlutterSemanticsNode2 child_node = {
      .id = 3,
      .label = "child",
      .rect = {0, 0, 200, 100},
      .transform = {1, 0, 0, 0, 1, 100, 0, 0, 1},
      .flags2 = &flags,
      .identifier = ""};
  FlutterSemanticsNode2 scaled_child_node = {
      .id = 4,
      .label = "scaled child",
      .rect = {0, 0, 100, 40},
      .transform = {1.5, 0, 0, 0, 1.5, 0, 0, 0, 1},
      .flags2 = &flags,
      .identifier = ""};
  FlutterSemanticsNode2* nodes[5] = {&root_node, &button_node, &group_node,
                                     &child_node, &scaled_child_node};
  FlutterSemanticsUpdate2 update = {.node_count = 5, .nodes = nodes};
  fl_view_accessible_handle_update_semantics(accessible, &update, 2);

  g_autoptr(AtkObject) root_object =
      atk_object_ref_accessible_child(ATK_OBJECT(accessible), 0);
  g_autoptr(AtkObject) button_object =
      atk_object_ref_accessible_child(root_object, 0);
  g_autoptr(AtkObject) group_object =
      atk_object_ref_accessible_child(root_object, 1);
  g_autoptr(AtkObject) child_object =
      atk_object_ref_accessible_child(group_object, 0);
  g_autoptr(AtkObject) scaled_child_object =
      atk_object_ref_accessible_child(group_object, 1);

  gint x = 0, y = 0, width = 0, height = 0;
  atk_component_get_extents(ATK_COMPONENT(root_object), &x, &y, &width, &height,
                            ATK_XY_WINDOW);
  EXPECT_EQ(x, 0);
  EXPECT_EQ(y, 0);
  EXPECT_EQ(width, 800);
  EXPECT_EQ(height, 600);

  atk_component_get_extents(ATK_COMPONENT(button_object), &x, &y, &width,
                            &height, ATK_XY_WINDOW);
  EXPECT_EQ(x, 0);
  EXPECT_EQ(y, 200);
  EXPECT_EQ(width, 400);
  EXPECT_EQ(height, 80);

  atk_component_get_extents(ATK_COMPONENT(button_object), &x, &y, &width,
                            &height, ATK_XY_PARENT);
  EXPECT_EQ(x, 0);
  EXPECT_EQ(y, 200);
  EXPECT_EQ(width, 400);
  EXPECT_EQ(height, 80);

  atk_component_get_extents(ATK_COMPONENT(group_object), &x, &y, &width,
                            &height, ATK_XY_WINDOW);
  EXPECT_EQ(x, 0);
  EXPECT_EQ(y, 150);
  EXPECT_EQ(width, 200);
  EXPECT_EQ(height, 200);

  atk_component_get_extents(ATK_COMPONENT(child_object), &x, &y, &width,
                            &height, ATK_XY_WINDOW);
  EXPECT_EQ(x, 0);
  EXPECT_EQ(y, 200);
  EXPECT_EQ(width, 200);
  EXPECT_EQ(height, 100);

  atk_component_get_extents(ATK_COMPONENT(child_object), &x, &y, &width,
                            &height, ATK_XY_PARENT);
  EXPECT_EQ(x, 0);
  EXPECT_EQ(y, 50);
  EXPECT_EQ(width, 200);
  EXPECT_EQ(height, 100);

  // Widget-level transforms are preserved while device scale factor is removed.
  atk_component_get_extents(ATK_COMPONENT(scaled_child_object), &x, &y, &width,
                            &height, ATK_XY_WINDOW);
  EXPECT_EQ(x, 0);
  EXPECT_EQ(y, 100);
  EXPECT_EQ(width, 150);
  EXPECT_EQ(height, 60);

  // Parent view extents are already in GTK logical coordinates and must not be
  // divided by the scale factor.
  g_autoptr(FlAccessibleNode) view_parent =
      fl_accessible_node_new(engine, 456, 0);
  fl_accessible_node_set_extents(view_parent, 10, 30, 800, 600);
  atk_object_set_parent(ATK_OBJECT(accessible), ATK_OBJECT(view_parent));

  atk_component_get_extents(ATK_COMPONENT(button_object), &x, &y, &width,
                            &height, ATK_XY_WINDOW);
  EXPECT_EQ(x, 10);
  EXPECT_EQ(y, 230);
  EXPECT_EQ(width, 400);
  EXPECT_EQ(height, 80);

  atk_component_get_extents(ATK_COMPONENT(button_object), &x, &y, &width,
                            &height, ATK_XY_SCREEN);
  EXPECT_EQ(x, 10);
  EXPECT_EQ(y, 230);
  EXPECT_EQ(width, 400);
  EXPECT_EQ(height, 80);

  atk_component_get_extents(ATK_COMPONENT(root_object), &x, &y, &width, &height,
                            ATK_XY_PARENT);
  EXPECT_EQ(x, 0);
  EXPECT_EQ(y, 0);
  EXPECT_EQ(width, 800);
  EXPECT_EQ(height, 600);

  // Subsequent updates apply the new scale factor (e.g. moving to a 1x
  // display).
  root_node.rect = {0, 0, 800, 600};
  button_node.transform = {1, 0, 0, 0, 1, 200, 0, 0, 1};
  FlutterSemanticsNode2* updated_nodes[2] = {&root_node, &button_node};
  FlutterSemanticsUpdate2 scale_1_update = {.node_count = 2,
                                            .nodes = updated_nodes};
  fl_view_accessible_handle_update_semantics(accessible, &scale_1_update, 1);

  atk_component_get_extents(ATK_COMPONENT(button_object), &x, &y, &width,
                            &height, ATK_XY_WINDOW);
  EXPECT_EQ(x, 10);
  EXPECT_EQ(y, 230);
  EXPECT_EQ(width, 400);
  EXPECT_EQ(height, 80);
}

TEST_F(FlViewAccessibleTest, ExtentsScaledOddPhysicalCoordinatesRound) {
  g_autoptr(FlViewAccessible) accessible = fl_view_accessible_new(engine, 456);

  int32_t root_children[] = {1};
  FlutterSemanticsFlags flags = {};
  FlutterSemanticsNode2 root_node = {
      .id = 0,
      .label = "root",
      .rect = {0, 0, 1600, 1200},
      .transform = {1, 0, 0, 0, 1, 0, 0, 0, 1},
      .child_count = 1,
      .children_in_traversal_order = root_children,
      .flags2 = &flags,
      .identifier = ""};
  FlutterSemanticsNode2 child_node = {.id = 1,
                                      .label = "child",
                                      .rect = {1, 3, 102, 54},
                                      .transform = {1, 0, 0, 0, 1, 0, 0, 0, 1},
                                      .flags2 = &flags,
                                      .identifier = ""};
  FlutterSemanticsNode2* nodes[2] = {&root_node, &child_node};
  FlutterSemanticsUpdate2 update = {.node_count = 2, .nodes = nodes};
  fl_view_accessible_handle_update_semantics(accessible, &update, 2);

  g_autoptr(AtkObject) root_object =
      atk_object_ref_accessible_child(ATK_OBJECT(accessible), 0);
  g_autoptr(AtkObject) child_object =
      atk_object_ref_accessible_child(root_object, 0);

  gint x = 0, y = 0, width = 0, height = 0;
  atk_component_get_extents(ATK_COMPONENT(child_object), &x, &y, &width,
                            &height, ATK_XY_WINDOW);
  EXPECT_EQ(x, 1);
  EXPECT_EQ(y, 2);
  EXPECT_EQ(width, 50);
  EXPECT_EQ(height, 25);
}

TEST_F(FlViewAccessibleTest, OffscreenParentExtentsPreservesMinInt) {
  g_autoptr(FlViewAccessible) accessible = fl_view_accessible_new(engine, 456);

  int32_t root_children[] = {1, 2};
  FlutterSemanticsFlags flags = {};
  FlutterSemanticsNode2 root_node = {
      .id = 0,
      .label = "root",
      .rect = {0, 0, 1600, 1200},
      .transform = {1, 0, 0, 0, 1, 0, 0, 0, 1},
      .child_count = 2,
      .children_in_traversal_order = root_children,
      .flags2 = &flags,
      .identifier = ""};
  FlutterSemanticsNode2 button_node = {
      .id = 1,
      .label = "button",
      .rect = {0, 0, 400, 80},
      .transform = {2, 0, 0, 0, 2, 400, 0, 0, 1},
      .flags2 = &flags,
      .identifier = ""};
  FlutterSemanticsNode2 negative_node = {
      .id = 2,
      .label = "negative",
      .rect = {-20, -40, 80, 20},
      .transform = {1, 0, 0, 0, 1, 0, 0, 0, 1},
      .flags2 = &flags,
      .identifier = ""};
  FlutterSemanticsNode2* nodes[3] = {&root_node, &button_node, &negative_node};
  FlutterSemanticsUpdate2 update = {.node_count = 3, .nodes = nodes};
  fl_view_accessible_handle_update_semantics(accessible, &update, 2);

  g_autoptr(FlAccessibleNode) view_parent =
      fl_accessible_node_new(engine, 456, 0);
  fl_accessible_node_set_extents(view_parent, G_MININT, G_MININT, 800, 600);
  atk_object_set_parent(ATK_OBJECT(accessible), ATK_OBJECT(view_parent));

  g_autoptr(AtkObject) root_object =
      atk_object_ref_accessible_child(ATK_OBJECT(accessible), 0);
  g_autoptr(AtkObject) button_object =
      atk_object_ref_accessible_child(root_object, 0);
  g_autoptr(AtkObject) negative_object =
      atk_object_ref_accessible_child(root_object, 1);

  gint x = 0, y = 0, width = 0, height = 0;
  for (AtkCoordType coord_type : {ATK_XY_WINDOW, ATK_XY_SCREEN}) {
    atk_component_get_extents(ATK_COMPONENT(button_object), &x, &y, &width,
                              &height, coord_type);
    EXPECT_EQ(x, G_MININT);
    EXPECT_EQ(y, G_MININT);
    EXPECT_EQ(width, 400);
    EXPECT_EQ(height, 80);

    atk_component_get_extents(ATK_COMPONENT(negative_object), &x, &y, &width,
                              &height, coord_type);
    EXPECT_EQ(x, G_MININT);
    EXPECT_EQ(y, G_MININT);
    EXPECT_EQ(width, 50);
    EXPECT_EQ(height, 30);
  }

  atk_component_get_extents(ATK_COMPONENT(button_object), &x, &y, &width,
                            &height, ATK_XY_PARENT);
  EXPECT_EQ(x, 0);
  EXPECT_EQ(y, 200);
  EXPECT_EQ(width, 400);
  EXPECT_EQ(height, 80);

  atk_component_get_extents(ATK_COMPONENT(negative_object), &x, &y, &width,
                            &height, ATK_XY_PARENT);
  EXPECT_EQ(x, -10);
  EXPECT_EQ(y, -20);
  EXPECT_EQ(width, 50);
  EXPECT_EQ(height, 30);
}
