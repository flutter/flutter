// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux/fl_view_gtk4_accessibility_test.h"

#include "flutter/shell/platform/linux/fl_view_gtk4_accessibility.h"

#include <cstring>

#include "flutter/shell/platform/embedder/test_utils/proc_table_replacement.h"
#include "flutter/shell/platform/linux/fl_engine_private.h"
#include "flutter/shell/platform/linux/fl_gtk4_runtime_api.h"
#include "flutter/shell/platform/linux/fl_view_private.h"
#include "flutter/testing/testing.h"

#include "gtest/gtest.h"

namespace {

TEST_F(FlViewGtk4AccessibilityTest, ConfiguredTreeMatchesRuntime) {
#if defined(FLUTTER_LINUX_GTK4_NATIVE_ACCESSIBILITY_TREE)
  constexpr bool build_has_native_tree = true;
#else
  constexpr bool build_has_native_tree = false;
#endif
  const char* requested = g_getenv("FLUTTER_TEST_GTK4_NATIVE_TREE");
  if (requested != nullptr) {
    EXPECT_EQ(build_has_native_tree, g_strcmp0(requested, "1") == 0);
  }

  // GTK 4.10 is the first runtime that can export the native hierarchy.
  // Check its version independently of the capabilities under test.
  const bool expose_native_tree =
      build_has_native_tree && gtk_check_version(4, 10, 0) == nullptr;
  EXPECT_EQ(fl_view_gtk4_accessibility_native_tree_is_enabled_for_testing(),
            expose_native_tree);

  g_autoptr(FlView) view = fl_view_new(project);
  g_object_ref_sink(view);
  FlutterSemanticsFlags flags = {};
  FlutterSemanticsNode2 root = {};
  root.flags2 = &flags;
  root.label = "Application content";
  FlutterSemanticsNode2* nodes[] = {&root};
  const FlutterSemanticsUpdate2 update = {
      .node_count = G_N_ELEMENTS(nodes),
      .nodes = nodes,
      .view_id = fl_view_get_id(view),
  };
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);

  g_autoptr(GtkAccessible) native_root =
      fl_view_gtk4_accessibility_ref_native_root_for_testing(
          view->accessibility_backend);
  EXPECT_EQ(native_root != nullptr, expose_native_tree);
  EXPECT_EQ(
      gtk_accessible_get_accessible_role(GTK_ACCESSIBLE(view->render_area)),
      expose_native_tree ? GTK_ACCESSIBLE_ROLE_GENERIC
                         : GTK_ACCESSIBLE_ROLE_IMG);
  gtk_test_accessible_assert_property(GTK_ACCESSIBLE(view),
                                      GTK_ACCESSIBLE_PROPERTY_LABEL,
                                      "Application content");
}

TEST_F(FlViewGtk4AccessibilityTest, CheckAndPressStatesFollowControlRole) {
  if (!fl_view_gtk4_accessibility_native_tree_is_enabled_for_testing()) {
    GTEST_SKIP() << "Native GtkAccessible traversal requires GTK 4.10+";
  }
  g_autoptr(FlView) view = fl_view_new(project);
  g_object_ref_sink(view);
  FlutterSemanticsFlags flags = {};
  FlutterSemanticsNode2 root = {};
  root.flags2 = &flags;
  root.label = "Control";
  FlutterSemanticsNode2* nodes[] = {&root};
  FlutterSemanticsUpdate2 update = {};
  update.view_id = fl_view_get_id(view);
  update.node_count = 1;
  update.nodes = nodes;
  const auto check = [&](bool has_checked, GtkAccessibleTristate checked,
                         bool has_pressed, GtkAccessibleTristate pressed) {
    fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                             &update);
    g_autoptr(GtkAccessible) native =
        fl_view_gtk4_accessibility_ref_native_root_for_testing(
            view->accessibility_backend);
    ASSERT_NE(native, nullptr);
    EXPECT_EQ(
        gtk_test_accessible_has_state(native, GTK_ACCESSIBLE_STATE_CHECKED),
        has_checked);
    EXPECT_EQ(
        gtk_test_accessible_has_state(native, GTK_ACCESSIBLE_STATE_PRESSED),
        has_pressed);
    if (has_checked) {
      gtk_test_accessible_assert_state(native, GTK_ACCESSIBLE_STATE_CHECKED,
                                       checked);
    }
    if (has_pressed) {
      gtk_test_accessible_assert_state(native, GTK_ACCESSIBLE_STATE_PRESSED,
                                       pressed);
    }
  };
  check(false, GTK_ACCESSIBLE_TRISTATE_FALSE, false,
        GTK_ACCESSIBLE_TRISTATE_FALSE);
  flags.is_toggled = kFlutterTristateTrue;
  check(false, GTK_ACCESSIBLE_TRISTATE_FALSE, true,
        GTK_ACCESSIBLE_TRISTATE_TRUE);
  flags.is_toggled = kFlutterTristateFalse;
  check(false, GTK_ACCESSIBLE_TRISTATE_FALSE, true,
        GTK_ACCESSIBLE_TRISTATE_FALSE);
  // A checkbox's own checked state wins even with inconsistent toggle flags.
  flags.is_toggled = kFlutterTristateTrue;
  flags.is_checked = kFlutterCheckStateFalse;
  check(true, GTK_ACCESSIBLE_TRISTATE_FALSE, false,
        GTK_ACCESSIBLE_TRISTATE_FALSE);
  flags.is_checked = kFlutterCheckStateMixed;
  check(true, GTK_ACCESSIBLE_TRISTATE_MIXED, false,
        GTK_ACCESSIBLE_TRISTATE_FALSE);
  flags.is_in_mutually_exclusive_group = true;
  flags.is_checked = kFlutterCheckStateTrue;
  check(true, GTK_ACCESSIBLE_TRISTATE_TRUE, false,
        GTK_ACCESSIBLE_TRISTATE_FALSE);
  flags.is_checked = kFlutterCheckStateNone;
  flags.is_toggled = kFlutterTristateNone;
  check(false, GTK_ACCESSIBLE_TRISTATE_FALSE, false,
        GTK_ACCESSIBLE_TRISTATE_FALSE);
}

TEST_F(FlViewGtk4AccessibilityTest, ExplicitFocusStateWorksWithoutActions) {
  if (!fl_view_gtk4_accessibility_native_tree_is_enabled_for_testing()) {
    GTEST_SKIP() << "Native GtkAccessible traversal requires GTK 4.10+";
  }
  g_autoptr(FlView) view = fl_view_new(project);
  g_object_ref_sink(view);
  FlutterSemanticsFlags flags = {};
  FlutterSemanticsNode2 root = {};
  root.flags2 = &flags;
  root.label = "Keyboard focus target";
  FlutterSemanticsNode2* nodes[] = {&root};
  FlutterSemanticsUpdate2 update = {};
  update.view_id = fl_view_get_id(view);
  update.node_count = 1;
  update.nodes = nodes;
  const auto check = [&](bool focusable, bool focused) {
    fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                             &update);
    g_autoptr(GtkAccessible) native =
        fl_view_gtk4_accessibility_ref_native_root_for_testing(
            view->accessibility_backend);
    ASSERT_NE(native, nullptr);
    auto* iface = reinterpret_cast<FlGtkAccessibleInterface4_10*>(
        GTK_ACCESSIBLE_GET_IFACE(native));
    EXPECT_EQ(iface->get_platform_state(
                  native, FL_GTK_ACCESSIBLE_PLATFORM_STATE_FOCUSABLE),
              focusable);
    EXPECT_EQ(iface->get_platform_state(
                  native, FL_GTK_ACCESSIBLE_PLATFORM_STATE_FOCUSED),
              focused);
    EXPECT_EQ(iface->get_platform_state(
                  native, FL_GTK_ACCESSIBLE_PLATFORM_STATE_ACTIVE),
              focused);
  };
  check(false, false);
  flags.is_focused = kFlutterTristateFalse;
  check(true, false);
  flags.is_focused = kFlutterTristateTrue;
  check(true, true);
  flags.is_hidden = true;
  check(false, false);
  flags.is_hidden = false;
  check(true, true);
  flags.is_enabled = kFlutterTristateFalse;
  check(false, false);
  flags.is_enabled = kFlutterTristateTrue;
  flags.is_focused = kFlutterTristateFalse;
  check(true, false);
  flags.is_focused = kFlutterTristateNone;
  check(false, false);
  flags.is_button = true;
  root.actions = kFlutterSemanticsActionTap;
  check(true, false);
  flags.is_hidden = true;
  check(false, false);
}

TEST_F(FlViewGtk4AccessibilityTest, ViewNameUsesOnlyApplicationSemantics) {
  g_autoptr(FlView) view = fl_view_new(project);
  g_object_ref_sink(view);
  fl_view_gtk4_accessibility_update_accessible_name(
      view->accessibility_backend);
  EXPECT_FALSE(gtk_test_accessible_has_property(GTK_ACCESSIBLE(view),
                                                GTK_ACCESSIBLE_PROPERTY_LABEL));

  FlutterSemanticsFlags flags = {};
  FlutterSemanticsNode2 root = {};
  root.flags2 = &flags;
  root.label = "Application content";
  FlutterSemanticsNode2* nodes[] = {&root};
  FlutterSemanticsUpdate2 update = {};
  update.view_id = fl_view_get_id(view);
  update.node_count = 1;
  update.nodes = nodes;
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  gtk_test_accessible_assert_property(GTK_ACCESSIBLE(view),
                                      GTK_ACCESSIBLE_PROPERTY_LABEL,
                                      "Application content");

  root.label = "";
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  EXPECT_FALSE(gtk_test_accessible_has_property(GTK_ACCESSIBLE(view),
                                                GTK_ACCESSIBLE_PROPERTY_LABEL));
}

TEST_F(FlViewGtk4AccessibilityTest,
       StructuralContainersPreserveChildTraversal) {
  if (!fl_view_gtk4_accessibility_native_tree_is_enabled_for_testing()) {
    GTEST_SKIP() << "Native GtkAccessible traversal requires GTK 4.10+";
  }
  g_autoptr(FlView) view = fl_view_new(project);
  g_object_ref_sink(view);
  int32_t children[] = {1};
  FlutterSemanticsFlags flags = {};
  FlutterSemanticsNode2 root = {};
  root.flags2 = &flags;
  root.child_count = 1;
  root.children_in_traversal_order = children;
  FlutterSemanticsNode2 child = {};
  child.id = 1;
  child.label = "Content";
  FlutterSemanticsNode2* nodes[] = {&root, &child};
  FlutterSemanticsUpdate2 update = {};
  update.view_id = fl_view_get_id(view);
  update.node_count = 2;
  update.nodes = nodes;

  for (const char* label : {"", "Related controls", ""}) {
    root.label = label;
    fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                             &update);
    g_autoptr(GtkAccessible) native =
        fl_view_gtk4_accessibility_ref_native_root_for_testing(
            view->accessibility_backend);
    ASSERT_NE(native, nullptr);
    EXPECT_EQ(gtk_accessible_get_accessible_role(native),
              label[0] == '\0' ? GTK_ACCESSIBLE_ROLE_GENERIC
                               : GTK_ACCESSIBLE_ROLE_GROUP);
    g_autoptr(GtkAccessible) native_child =
        fl_gtk_runtime_accessible_get_first_accessible_child(native);
    ASSERT_NE(native_child, nullptr);
    gtk_test_accessible_assert_property(
        native_child, GTK_ACCESSIBLE_PROPERTY_LABEL, "Content");
    EXPECT_EQ(
        gtk_accessible_get_accessible_role(GTK_ACCESSIBLE(view->render_area)),
        GTK_ACCESSIBLE_ROLE_GENERIC);
  }
}

TEST_F(FlViewGtk4AccessibilityTest, ValueOnlyLeafExposesText) {
  if (!fl_view_gtk4_accessibility_native_tree_is_enabled_for_testing()) {
    GTEST_SKIP() << "Native GtkAccessible traversal requires GTK 4.10+";
  }
  g_autoptr(FlView) view = fl_view_new(project);
  g_object_ref_sink(view);
  FlutterSemanticsFlags flags = {};
  FlutterSemanticsNode2 root = {};
  root.flags2 = &flags;
  root.value = "42 results";
  FlutterSemanticsNode2* nodes[] = {&root};
  FlutterSemanticsUpdate2 update = {};
  update.view_id = fl_view_get_id(view);
  update.node_count = 1;
  update.nodes = nodes;
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  g_autoptr(GtkAccessible) native =
      fl_view_gtk4_accessibility_ref_native_root_for_testing(
          view->accessibility_backend);
  ASSERT_NE(native, nullptr);
  EXPECT_EQ(gtk_accessible_get_accessible_role(native),
            GTK_ACCESSIBLE_ROLE_LABEL);
  gtk_test_accessible_assert_property(native, GTK_ACCESSIBLE_PROPERTY_LABEL,
                                      "42 results");

  flags.is_obscured = true;
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  g_autoptr(GtkAccessible) protected_node =
      fl_view_gtk4_accessibility_ref_native_root_for_testing(
          view->accessibility_backend);
  ASSERT_NE(protected_node, nullptr);
  EXPECT_FALSE(gtk_test_accessible_has_property(protected_node,
                                                GTK_ACCESSIBLE_PROPERTY_LABEL));
  EXPECT_FALSE(gtk_test_accessible_has_property(
      protected_node, GTK_ACCESSIBLE_PROPERTY_VALUE_TEXT));
}

TEST_F(FlViewGtk4AccessibilityTest, ButtonRoleTakesPrecedenceOverPresentation) {
  if (!fl_view_gtk4_accessibility_native_tree_is_enabled_for_testing()) {
    GTEST_SKIP() << "Native GtkAccessible traversal requires GTK 4.10+";
  }
  g_autoptr(FlView) view = fl_view_new(project);
  g_object_ref_sink(view);
  FlutterSemanticsFlags flags = {};
  flags.is_button = true;
  FlutterSemanticsNode2 root = {};
  root.flags2 = &flags;
  root.label = "Open photo";
  root.actions = kFlutterSemanticsActionTap;
  FlutterSemanticsNode2* nodes[] = {&root};
  FlutterSemanticsUpdate2 update = {};
  update.view_id = fl_view_get_id(view);
  update.node_count = 1;
  update.nodes = nodes;
  for (bool is_image : {true, false}) {
    flags.is_image = is_image;
    flags.is_header = !is_image;
    fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                             &update);
    g_autoptr(GtkAccessible) native =
        fl_view_gtk4_accessibility_ref_native_root_for_testing(
            view->accessibility_backend);
    ASSERT_NE(native, nullptr);
    EXPECT_EQ(gtk_accessible_get_accessible_role(native),
              GTK_ACCESSIBLE_ROLE_BUTTON);
    gtk_test_accessible_assert_property(native, GTK_ACCESSIBLE_PROPERTY_LABEL,
                                        "Open photo");
  }
}

TEST_F(FlViewGtk4AccessibilityTest, ScrollContainersPreserveRoleAcrossUpdates) {
  if (!fl_view_gtk4_accessibility_native_tree_is_enabled_for_testing()) {
    GTEST_SKIP() << "Native GtkAccessible traversal requires GTK 4.10+";
  }
  g_autoptr(FlView) view = fl_view_new(project);
  g_object_ref_sink(view);
  FlutterSemanticsFlags flags = {};
  FlutterSemanticsNode2 root = {};
  root.flags2 = &flags;
  root.label = "Scroll region";
  FlutterSemanticsNode2 child = {};
  child.id = 1;
  child.label = "Content";
  FlutterSemanticsNode2* nodes[] = {&root, &child};
  FlutterSemanticsUpdate2 update = {};
  update.view_id = fl_view_get_id(view);
  update.node_count = 1;
  update.nodes = nodes;
  const auto apply = [&]() {
    fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                             &update);
    return fl_view_gtk4_accessibility_ref_native_root_for_testing(
        view->accessibility_backend);
  };

  // An ordinary label retains its text role.
  g_autoptr(GtkAccessible) label = apply();
  EXPECT_EQ(gtk_accessible_get_accessible_role(label),
            GTK_ACCESSIBLE_ROLE_LABEL);
  root.actions = kFlutterSemanticsActionTap;
  g_autoptr(GtkAccessible) action_only_control = apply();
  EXPECT_EQ(gtk_accessible_get_accessible_role(action_only_control),
            GTK_ACCESSIBLE_ROLE_BUTTON);
  gtk_test_accessible_assert_property(
      action_only_control, GTK_ACCESSIBLE_PROPERTY_LABEL, "Scroll region");
  root.actions = kFlutterSemanticsActionScrollDown;
  g_autoptr(GtkAccessible) container = apply();
  EXPECT_EQ(gtk_accessible_get_accessible_role(container),
            GTK_ACCESSIBLE_ROLE_GROUP);
  EXPECT_NE(container, label);
  const FlutterSemanticsAction directions[] = {
      kFlutterSemanticsActionScrollUp, kFlutterSemanticsActionScrollLeft,
      kFlutterSemanticsActionScrollRight};
  for (auto direction : directions) {
    root.actions = direction;
    g_autoptr(GtkAccessible) current = apply();
    EXPECT_EQ(current, container);
  }

  // Reaching a boundary can remove directional actions; implicit scrolling
  // still identifies a container. Adding children must not replace it either.
  root.actions = static_cast<FlutterSemanticsAction>(0);
  flags.has_implicit_scrolling = true;
  g_autoptr(GtkAccessible) boundary = apply();
  EXPECT_EQ(boundary, container);
  int32_t child_id = 1;
  root.child_count = 1;
  root.children_in_traversal_order = &child_id;
  update.node_count = 2;
  g_autoptr(GtkAccessible) populated = apply();
  EXPECT_EQ(populated, container);
  g_autoptr(GtkAccessible) native_child =
      fl_gtk_runtime_accessible_get_first_accessible_child(populated);
  ASSERT_NE(native_child, nullptr);

  // Explicit control semantics take precedence over scrolling capability.
  flags.is_text_field = true;
  g_autoptr(GtkAccessible) editor = apply();
  EXPECT_EQ(gtk_accessible_get_accessible_role(editor),
            GTK_ACCESSIBLE_ROLE_TEXT_BOX);
  flags.is_text_field = false;
  flags.is_button = true;
  g_autoptr(GtkAccessible) button = apply();
  EXPECT_EQ(gtk_accessible_get_accessible_role(button),
            GTK_ACCESSIBLE_ROLE_BUTTON);
}

TEST_F(FlViewGtk4AccessibilityTest, OptionalStatesPreserveUndefined) {
  if (!fl_view_gtk4_accessibility_native_tree_is_enabled_for_testing()) {
    GTEST_SKIP() << "Native GtkAccessible traversal requires GTK 4.10+";
  }
  g_autoptr(FlView) view = fl_view_new(project);
  g_object_ref_sink(view);
  FlutterSemanticsFlags flags = {};
  FlutterSemanticsNode2 root = {};
  root.flags2 = &flags;
  FlutterSemanticsNode2* nodes[] = {&root};
  FlutterSemanticsUpdate2 update = {};
  update.view_id = fl_view_get_id(view);
  update.node_count = 1;
  update.nodes = nodes;
  const struct {
    FlutterTristate selected;
    FlutterTristate expanded;
  } cases[] = {
      {kFlutterTristateNone, kFlutterTristateNone},
      {kFlutterTristateFalse, kFlutterTristateNone},
      {kFlutterTristateTrue, kFlutterTristateFalse},
      {kFlutterTristateNone, kFlutterTristateTrue},
      {kFlutterTristateNone, kFlutterTristateNone},
  };
  for (const auto& test : cases) {
    SCOPED_TRACE(testing::Message() << "selected=" << test.selected
                                    << " expanded=" << test.expanded);
    flags.is_selected = test.selected;
    flags.is_expanded = test.expanded;
    fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                             &update);
    g_autoptr(GtkAccessible) native =
        fl_view_gtk4_accessibility_ref_native_root_for_testing(
            view->accessibility_backend);
    ASSERT_NE(native, nullptr);
    const auto check = [&](GtkAccessibleState state, FlutterTristate value) {
      EXPECT_EQ(gtk_test_accessible_has_state(native, state),
                value != kFlutterTristateNone);
      if (value != kFlutterTristateNone) {
        g_autofree gchar* mismatch = gtk_test_accessible_check_state(
            native, state, value == kFlutterTristateTrue);
        EXPECT_EQ(mismatch, nullptr);
      }
    };
    check(GTK_ACCESSIBLE_STATE_SELECTED, test.selected);
    check(GTK_ACCESSIBLE_STATE_EXPANDED, test.expanded);
  }
}

TEST_F(FlViewGtk4AccessibilityTest, TextFieldPropertiesFollowPartialUpdates) {
  if (!fl_view_gtk4_accessibility_native_tree_is_enabled_for_testing()) {
    GTEST_SKIP() << "Native GtkAccessible traversal requires GTK 4.10+";
  }
  g_autoptr(FlView) view = fl_view_new(project);
  g_object_ref_sink(view);
  int32_t children[] = {1};
  FlutterSemanticsNode2 root = {};
  root.child_count = 1;
  root.children_in_traversal_order = children;
  FlutterSemanticsFlags flags = {};
  flags.is_text_field = true;
  FlutterSemanticsNode2 field = {};
  field.id = 1;
  field.flags2 = &flags;
  field.label = "Editor";
  field.value = "First value";
  FlutterSemanticsNode2* nodes[] = {&root, &field};
  FlutterSemanticsUpdate2 update = {};
  update.view_id = fl_view_get_id(view);
  update.node_count = 2;
  update.nodes = nodes;
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  g_autoptr(GtkAccessible) native_root =
      fl_view_gtk4_accessibility_ref_native_root_for_testing(
          view->accessibility_backend);
  g_autoptr(GtkAccessible) original =
      fl_gtk_runtime_accessible_get_first_accessible_child(native_root);
  ASSERT_NE(original, nullptr);
  gtk_test_accessible_assert_property(
      original, GTK_ACCESSIBLE_PROPERTY_MULTI_LINE, FALSE);
  gtk_test_accessible_assert_property(original,
                                      GTK_ACCESSIBLE_PROPERTY_READ_ONLY, FALSE);

  // Only the field is sent again: its parent link and identity must survive.
  update.node_count = 1;
  update.nodes = &nodes[1];
  for (bool multiline : {true, false, true, false}) {
    flags.is_multiline = multiline;
    flags.is_read_only = multiline;
    field.value = multiline ? "Two\nlines" : "Edited value";
    fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                             &update);
    g_autoptr(GtkAccessible) native =
        fl_gtk_runtime_accessible_get_first_accessible_child(native_root);
    ASSERT_EQ(native, original);
    gtk_test_accessible_assert_property(
        native, GTK_ACCESSIBLE_PROPERTY_MULTI_LINE, multiline);
    gtk_test_accessible_assert_property(
        native, GTK_ACCESSIBLE_PROPERTY_READ_ONLY, multiline);
    gtk_test_accessible_assert_property(
        native, GTK_ACCESSIBLE_PROPERTY_VALUE_TEXT, field.value);
  }

  // Leaving text-field semantics must remove field-only properties even if the
  // producer leaves the associated flags set. Recreating it restores defaults.
  flags.is_text_field = false;
  flags.is_multiline = true;
  flags.is_read_only = true;
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  g_autoptr(GtkAccessible) label =
      fl_gtk_runtime_accessible_get_first_accessible_child(native_root);
  ASSERT_NE(label, nullptr);
  EXPECT_FALSE(gtk_test_accessible_has_property(
      label, GTK_ACCESSIBLE_PROPERTY_MULTI_LINE));
  EXPECT_FALSE(gtk_test_accessible_has_property(
      label, GTK_ACCESSIBLE_PROPERTY_READ_ONLY));
  flags = {};
  flags.is_text_field = true;
  field.value = "Recreated";
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  g_autoptr(GtkAccessible) recreated =
      fl_gtk_runtime_accessible_get_first_accessible_child(native_root);
  ASSERT_NE(recreated, nullptr);
  gtk_test_accessible_assert_property(
      recreated, GTK_ACCESSIBLE_PROPERTY_MULTI_LINE, FALSE);
  gtk_test_accessible_assert_property(recreated,
                                      GTK_ACCESSIBLE_PROPERTY_READ_ONLY, FALSE);
  gtk_test_accessible_assert_property(
      recreated, GTK_ACCESSIBLE_PROPERTY_VALUE_TEXT, "Recreated");
}

TEST_F(FlViewGtk4AccessibilityTest,
       DescriptionsClearWhenHintsAndTooltipsChange) {
  if (!fl_view_gtk4_accessibility_native_tree_is_enabled_for_testing()) {
    GTEST_SKIP() << "Native GtkAccessible traversal requires GTK 4.10+";
  }
  g_autoptr(FlView) view = fl_view_new(project);
  g_object_ref_sink(view);
  FlutterSemanticsFlags flags = {};
  flags.is_button = kFlutterTristateTrue;
  FlutterSemanticsNode2 root = {};
  root.flags2 = &flags;
  root.label = "Save";
  FlutterSemanticsNode2* nodes[] = {&root};
  FlutterSemanticsUpdate2 update = {};
  update.view_id = fl_view_get_id(view);
  update.node_count = 1;
  update.nodes = nodes;
  const struct {
    const char* hint;
    const char* tooltip;
    const char* expected;
  } cases[] = {
      {nullptr, nullptr, nullptr},
      {"Save changes", nullptr, "Save changes"},
      {"Save changes", "Ctrl+S", "Save changes\nCtrl+S"},
      {"", "Ctrl+S", "Ctrl+S"},
      {nullptr, "", nullptr},
      {"New hint", "", "New hint"},
      {"", "", nullptr},
  };
  for (const auto& test : cases) {
    root.hint = test.hint;
    root.tooltip = test.tooltip;
    fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                             &update);
    g_autoptr(GtkAccessible) native =
        fl_view_gtk4_accessibility_ref_native_root_for_testing(
            view->accessibility_backend);
    ASSERT_NE(native, nullptr);
    gtk_test_accessible_assert_property(native, GTK_ACCESSIBLE_PROPERTY_LABEL,
                                        "Save");
    if (test.expected == nullptr) {
      EXPECT_FALSE(gtk_test_accessible_has_property(
          native, GTK_ACCESSIBLE_PROPERTY_DESCRIPTION));
    } else {
      gtk_test_accessible_assert_property(
          native, GTK_ACCESSIBLE_PROPERTY_DESCRIPTION, test.expected);
    }
  }
}

TEST_F(FlViewGtk4AccessibilityTest, NativeActionsRespectCurrentSemantics) {
  if (!fl_view_gtk4_accessibility_native_tree_is_enabled_for_testing()) {
    GTEST_SKIP() << "Native GtkAccessible traversal requires GTK 4.10+";
  }
  g_autoptr(FlView) primary_view = fl_view_new(project);
  g_object_ref_sink(primary_view);
  FlEngine* view_engine = fl_view_get_engine(primary_view);
  StartEngine(view_engine);
  g_autoptr(FlView) view = fl_view_new_for_engine(view_engine);
  g_object_ref_sink(view);
  size_t calls = 0;
  FlutterSemanticsAction expected = kFlutterSemanticsActionTap;
  const FlutterViewId view_id = fl_view_get_id(view);
  ASSERT_NE(view_id, 0);
  fl_engine_get_embedder_api(view_engine)->SendSemanticsAction =
      MOCK_ENGINE_PROC(SendSemanticsAction,
                       ([&](auto, const FlutterSendSemanticsActionInfo* info) {
                         EXPECT_EQ(info->view_id, view_id);
                         EXPECT_EQ(info->node_id, 42u);
                         EXPECT_EQ(info->action, expected);
                         EXPECT_EQ(info->data_length, 0u);
                         calls++;
                         return kSuccess;
                       }));
  int32_t children[] = {42};
  FlutterSemanticsNode2 root = {};
  root.child_count = 1;
  root.children_in_traversal_order = children;
  FlutterSemanticsFlags flags = {};
  flags.is_button = true;
  FlutterSemanticsNode2 button = {};
  button.id = 42;
  button.actions = static_cast<FlutterSemanticsAction>(
      kFlutterSemanticsActionTap | kFlutterSemanticsActionLongPress);
  button.flags2 = &flags;
  FlutterSemanticsNode2* nodes[] = {&root, &button};
  FlutterSemanticsUpdate2 update = {};
  update.view_id = view_id;
  update.node_count = 2;
  update.nodes = nodes;
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  g_autoptr(GtkAccessible) native_root =
      fl_view_gtk4_accessibility_ref_native_root_for_testing(
          view->accessibility_backend);
  g_autoptr(GtkAccessible) native_button =
      fl_view_gtk4_accessibility_ref_first_native_child_for_testing(
          native_root);
  ASSERT_TRUE(GTK_IS_WIDGET(native_button));
  GtkWidget* widget = GTK_WIDGET(native_button);
  EXPECT_EQ(gtk_widget_get_parent(widget), view->render_area);
  EXPECT_FALSE(gtk_widget_get_child_visible(widget));
  EXPECT_FALSE(gtk_widget_get_mapped(widget));
  EXPECT_FALSE(gtk_widget_get_can_target(widget));
  EXPECT_TRUE(gtk_widget_activate_action(widget, "flutter.tap", nullptr));
  EXPECT_EQ(calls, 1u);
  expected = kFlutterSemanticsActionLongPress;
  EXPECT_TRUE(
      gtk_widget_activate_action(widget, "flutter.long-press", nullptr));
  EXPECT_EQ(calls, 2u);

  // Action removal, disabled and hidden semantics must all block dispatch.
  button.actions = kFlutterSemanticsActionTap;
  update.node_count = 1;
  update.nodes = &nodes[1];
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  gtk_widget_activate_action(widget, "flutter.long-press", nullptr);
  flags.is_enabled = kFlutterTristateFalse;
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  gtk_widget_activate_action(widget, "flutter.tap", nullptr);
  flags.is_enabled = kFlutterTristateTrue;
  flags.is_hidden = true;
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  gtk_widget_activate_action(widget, "flutter.tap", nullptr);
  EXPECT_EQ(calls, 2u);

  flags.is_hidden = false;
  expected = kFlutterSemanticsActionTap;
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  EXPECT_TRUE(gtk_widget_activate_action(widget, "flutter.tap", nullptr));
  EXPECT_EQ(calls, 3u);
  g_object_run_dispose(G_OBJECT(view));
  gtk_widget_activate_action(widget, "flutter.tap", nullptr);
  EXPECT_EQ(calls, 3u);
}

TEST_F(FlViewGtk4AccessibilityTest,
       ParameterlessActionsRespectCurrentSemantics) {
  if (!fl_view_gtk4_accessibility_native_tree_is_enabled_for_testing()) {
    GTEST_SKIP() << "Native GtkAccessible traversal requires GTK 4.10+";
  }
  g_autoptr(FlView) primary = fl_view_new(project);
  g_object_ref_sink(primary);
  FlEngine* engine = fl_view_get_engine(primary);
  StartEngine(engine);
  g_autoptr(FlView) view = fl_view_new_for_engine(engine);
  g_object_ref_sink(view);
  ASSERT_NE(fl_view_get_id(view), 0);
  const struct {
    const char* name;
    FlutterSemanticsAction action;
  } actions[] = {
      {"flutter.scroll-left", kFlutterSemanticsActionScrollLeft},
      {"flutter.scroll-right", kFlutterSemanticsActionScrollRight},
      {"flutter.scroll-up", kFlutterSemanticsActionScrollUp},
      {"flutter.scroll-down", kFlutterSemanticsActionScrollDown},
      {"flutter.increase", kFlutterSemanticsActionIncrease},
      {"flutter.decrease", kFlutterSemanticsActionDecrease},
      {"flutter.show-on-screen", kFlutterSemanticsActionShowOnScreen},
      {"flutter.dismiss", kFlutterSemanticsActionDismiss},
      {"flutter.focus", kFlutterSemanticsActionFocus},
      {"flutter.expand", kFlutterSemanticsActionExpand},
      {"flutter.collapse", kFlutterSemanticsActionCollapse},
  };
  size_t calls = 0;
  FlutterSemanticsAction expected = kFlutterSemanticsActionScrollLeft;
  fl_engine_get_embedder_api(engine)->SendSemanticsAction =
      MOCK_ENGINE_PROC(SendSemanticsAction,
                       ([&](auto, const FlutterSendSemanticsActionInfo* info) {
                         EXPECT_EQ(info->view_id, fl_view_get_id(view));
                         EXPECT_EQ(info->node_id, 0u);
                         EXPECT_EQ(info->action, expected);
                         EXPECT_EQ(info->data_length, 0u);
                         calls++;
                         return kSuccess;
                       }));
  FlutterSemanticsFlags flags = {};
  // Keep the container role stable while individual scroll actions disappear.
  flags.has_implicit_scrolling = true;
  FlutterSemanticsNode2 root = {};
  root.flags2 = &flags;
  FlutterSemanticsNode2* nodes[] = {&root};
  FlutterSemanticsUpdate2 update = {};
  update.view_id = fl_view_get_id(view);
  update.node_count = 1;
  update.nodes = nodes;
  const auto apply_update = [&]() {
    fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                             &update);
  };
  apply_update();
  g_autoptr(GtkAccessible) native =
      fl_view_gtk4_accessibility_ref_native_root_for_testing(
          view->accessibility_backend);
  ASSERT_TRUE(GTK_IS_WIDGET(native));
  GtkWidget* widget = GTK_WIDGET(native);
  for (const auto& action : actions) {
    SCOPED_TRACE(action.name);
    expected = action.action;
    root.actions = action.action;
    apply_update();
    const size_t before = calls;
    EXPECT_TRUE(gtk_widget_activate_action(widget, action.name, nullptr));
    EXPECT_EQ(calls, before + 1);
    for (const auto& other : actions) {
      if (other.action != action.action) {
        gtk_widget_activate_action(widget, other.name, nullptr);
      }
    }
    root.actions = static_cast<FlutterSemanticsAction>(0);
    apply_update();
    gtk_widget_activate_action(widget, action.name, nullptr);
    root.actions = action.action;
    flags.is_enabled = kFlutterTristateFalse;
    apply_update();
    gtk_widget_activate_action(widget, action.name, nullptr);
    flags.is_enabled = kFlutterTristateTrue;
    flags.is_hidden = true;
    apply_update();
    gtk_widget_activate_action(widget, action.name, nullptr);
    EXPECT_EQ(calls, before + 1);
    flags.is_hidden = false;
  }
  // Re-enable every action before disposal to exercise lifetime gating.
  for (const auto& action : actions) {
    root.actions =
        static_cast<FlutterSemanticsAction>(root.actions | action.action);
  }
  apply_update();
  const size_t before = calls;
  g_object_run_dispose(G_OBJECT(view));
  for (const auto& action : actions) {
    gtk_widget_activate_action(widget, action.name, nullptr);
  }
  EXPECT_EQ(calls, before);
}

TEST_F(FlViewGtk4AccessibilityTest,
       NativeProxyUsesSurfaceLifecycleWithoutLayout) {
  if (!fl_view_gtk4_accessibility_native_tree_is_enabled_for_testing()) {
    GTEST_SKIP() << "Native GtkAccessible traversal requires GTK 4.10+";
  }
  g_autoptr(FlView) view = fl_view_new(project);
  g_object_ref_sink(view);
  GtkWidget* surface = view->render_area;
  int minimum_before = 0;
  int natural_before = 0;
  gtk_widget_measure(surface, GTK_ORIENTATION_HORIZONTAL, -1, &minimum_before,
                     &natural_before, nullptr, nullptr);
  FlutterSemanticsFlags flags = {};
  flags.is_button = true;
  FlutterSemanticsNode2 root = {};
  root.rect.right = 10000;
  root.rect.bottom = 10000;
  root.flags2 = &flags;
  FlutterSemanticsNode2* nodes[] = {&root};
  FlutterSemanticsUpdate2 update = {};
  update.view_id = fl_view_get_id(view);
  update.node_count = 1;
  update.nodes = nodes;
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  g_autoptr(GtkAccessible) native =
      fl_view_gtk4_accessibility_ref_native_root_for_testing(
          view->accessibility_backend);
  ASSERT_NE(native, nullptr);
  GtkWidget* proxy = GTK_WIDGET(native);
  EXPECT_EQ(gtk_widget_get_parent(proxy), surface);
  EXPECT_FALSE(gtk_widget_get_child_visible(proxy));
  EXPECT_FALSE(gtk_widget_get_can_target(proxy));
  EXPECT_FALSE(gtk_widget_get_focusable(proxy));
  EXPECT_FALSE(gtk_widget_get_realized(proxy));
  int minimum_after = 0;
  int natural_after = 0;
  gtk_widget_measure(surface, GTK_ORIENTATION_HORIZONTAL, -1, &minimum_after,
                     &natural_after, nullptr, nullptr);
  EXPECT_EQ(minimum_after, minimum_before);
  EXPECT_EQ(natural_after, natural_before);

  // Exercise the real surface lifecycle without starting Flutter GL rendering.
  // Preserve any presentation wrapper while moving the subtree into a window.
  GtkWidget* presentation = gtk_widget_get_first_child(GTK_WIDGET(view));
  g_object_ref(presentation);
  g_signal_handlers_disconnect_by_data(surface, view);
  gtk_box_remove(GTK_BOX(view), presentation);
  g_autoptr(GtkWindow) window = GTK_WINDOW(gtk_window_new());
  g_object_ref_sink(window);
  gtk_window_set_child(window, presentation);
  gtk_window_present(window);
  EXPECT_TRUE(gtk_widget_get_realized(proxy));
  EXPECT_FALSE(gtk_widget_get_mapped(proxy));
  EXPECT_EQ(gtk_widget_get_width(proxy), 0);
  EXPECT_EQ(gtk_widget_get_height(proxy), 0);
  // Replacement after realization must acquire the same lifecycle immediately.
  flags.is_button = false;
  flags.is_header = true;
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  g_autoptr(GtkAccessible) replacement =
      fl_view_gtk4_accessibility_ref_native_root_for_testing(
          view->accessibility_backend);
  ASSERT_NE(replacement, native);
  EXPECT_EQ(gtk_widget_get_parent(proxy), nullptr);
  EXPECT_FALSE(gtk_widget_get_realized(proxy));
  proxy = GTK_WIDGET(replacement);
  EXPECT_TRUE(gtk_widget_get_realized(proxy));
  EXPECT_FALSE(gtk_widget_get_child_visible(proxy));
  EXPECT_FALSE(gtk_widget_get_mapped(proxy));
  gtk_widget_unrealize(surface);
  EXPECT_FALSE(gtk_widget_get_realized(proxy));
  gtk_widget_realize(surface);
  EXPECT_TRUE(gtk_widget_get_realized(proxy));
  EXPECT_FALSE(gtk_widget_get_mapped(proxy));
  gtk_window_set_child(window, nullptr);
  gtk_box_append(GTK_BOX(view), presentation);
  g_object_unref(presentation);
  gtk_window_destroy(window);

  g_object_run_dispose(G_OBJECT(view));
  EXPECT_EQ(gtk_widget_get_parent(proxy), nullptr);
  EXPECT_FALSE(gtk_widget_get_realized(proxy));
}

TEST_F(FlViewGtk4AccessibilityTest, RemovedSubtreeClearsRetainedLinks) {
  if (!fl_view_gtk4_accessibility_native_tree_is_enabled_for_testing()) {
    GTEST_SKIP() << "Native GtkAccessible traversal requires GTK 4.10+";
  }
  g_autoptr(FlView) view = fl_view_new(project);
  g_object_ref_sink(view);
  int32_t children[] = {1};
  int32_t grandchildren[] = {2, 3};
  FlutterSemanticsNode2 root = {};
  root.child_count = 1;
  root.children_in_traversal_order = children;
  FlutterSemanticsNode2 parent = {};
  parent.id = 1;
  parent.child_count = 2;
  parent.children_in_traversal_order = grandchildren;
  FlutterSemanticsNode2 child = {};
  child.id = 2;
  FlutterSemanticsNode2 sibling = {};
  sibling.id = 3;
  FlutterSemanticsNode2* nodes[] = {&root, &parent, &child, &sibling};
  FlutterSemanticsUpdate2 update = {};
  update.view_id = fl_view_get_id(view);
  update.node_count = 4;
  update.nodes = nodes;
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  g_autoptr(GtkAccessible) native_root =
      fl_view_gtk4_accessibility_ref_native_root_for_testing(
          view->accessibility_backend);
  g_autoptr(GtkAccessible) removed_parent =
      fl_view_gtk4_accessibility_ref_first_native_child_for_testing(
          native_root);
  ASSERT_NE(removed_parent, nullptr);
  g_autoptr(GtkAccessible) retained_child =
      fl_view_gtk4_accessibility_ref_first_native_child_for_testing(
          removed_parent);
  ASSERT_NE(retained_child, nullptr);
  GWeakRef parent_ref;
  g_weak_ref_init(&parent_ref, removed_parent);

  root.child_count = 0;
  root.children_in_traversal_order = nullptr;
  update.node_count = 1;
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  g_autoptr(GtkAccessible) stale_child =
      fl_view_gtk4_accessibility_ref_first_native_child_for_testing(
          removed_parent);
  EXPECT_EQ(stale_child, nullptr);
  g_clear_object(&removed_parent);
  g_autoptr(GObject) surviving_parent = G_OBJECT(g_weak_ref_get(&parent_ref));
  EXPECT_EQ(surviving_parent, nullptr);
  g_weak_ref_clear(&parent_ref);

  auto* iface = reinterpret_cast<FlGtkAccessibleInterface4_10*>(
      GTK_ACCESSIBLE_GET_IFACE(retained_child));
  g_autoptr(GtkAccessible) stale_parent =
      iface->get_accessible_parent(retained_child);
  EXPECT_EQ(stale_parent, nullptr);
  g_autoptr(GtkAccessible) stale_sibling =
      fl_view_gtk4_accessibility_ref_next_native_sibling_for_testing(
          retained_child);
  EXPECT_EQ(stale_sibling, nullptr);
}

TEST_F(FlViewGtk4AccessibilityTest, RemovedParentPreservesReparentedChild) {
  if (!fl_view_gtk4_accessibility_native_tree_is_enabled_for_testing()) {
    GTEST_SKIP() << "Native GtkAccessible traversal requires GTK 4.10+";
  }
  g_autoptr(FlView) view = fl_view_new(project);
  g_object_ref_sink(view);
  int32_t children[] = {1};
  int32_t grandchildren[] = {2};
  FlutterSemanticsNode2 root = {};
  root.child_count = 1;
  root.children_in_traversal_order = children;
  FlutterSemanticsNode2 parent = {};
  parent.id = 1;
  parent.child_count = 1;
  parent.children_in_traversal_order = grandchildren;
  FlutterSemanticsNode2 child = {};
  child.id = 2;
  FlutterSemanticsNode2* nodes[] = {&root, &parent, &child};
  FlutterSemanticsUpdate2 update = {};
  update.view_id = fl_view_get_id(view);
  update.node_count = 3;
  update.nodes = nodes;
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  g_autoptr(GtkAccessible) native_root =
      fl_view_gtk4_accessibility_ref_native_root_for_testing(
          view->accessibility_backend);
  g_autoptr(GtkAccessible) removed_parent =
      fl_view_gtk4_accessibility_ref_first_native_child_for_testing(
          native_root);
  ASSERT_NE(removed_parent, nullptr);
  g_autoptr(GtkAccessible) retained_child =
      fl_view_gtk4_accessibility_ref_first_native_child_for_testing(
          removed_parent);
  ASSERT_NE(retained_child, nullptr);

  root.children_in_traversal_order = grandchildren;
  update.node_count = 1;
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  g_autoptr(GtkAccessible) current_child =
      fl_view_gtk4_accessibility_ref_first_native_child_for_testing(
          native_root);
  EXPECT_EQ(current_child, retained_child);
  g_autoptr(GtkAccessible) stale_child =
      fl_view_gtk4_accessibility_ref_first_native_child_for_testing(
          removed_parent);
  EXPECT_EQ(stale_child, nullptr);
  auto* iface = reinterpret_cast<FlGtkAccessibleInterface4_10*>(
      GTK_ACCESSIBLE_GET_IFACE(retained_child));
  g_autoptr(GtkAccessible) current_parent =
      iface->get_accessible_parent(retained_child);
  EXPECT_EQ(current_parent, native_root);
}

TEST_F(FlViewGtk4AccessibilityTest, ViewDisposalDetachesRetainedNodes) {
  if (!fl_view_gtk4_accessibility_native_tree_is_enabled_for_testing()) {
    GTEST_SKIP() << "Native GtkAccessible traversal requires GTK 4.10+";
  }
  g_autoptr(FlView) view = fl_view_new(project);
  g_object_ref_sink(view);
  int32_t children[] = {1, 2};
  FlutterSemanticsNode2 root = {};
  root.child_count = 2;
  root.children_in_traversal_order = children;
  FlutterSemanticsNode2 child = {};
  child.id = 1;
  FlutterSemanticsNode2 sibling = {};
  sibling.id = 2;
  FlutterSemanticsNode2* nodes[] = {&root, &child, &sibling};
  FlutterSemanticsUpdate2 update = {};
  update.view_id = fl_view_get_id(view);
  update.node_count = 3;
  update.nodes = nodes;
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  g_autoptr(GtkAccessible) retained_root =
      fl_view_gtk4_accessibility_ref_native_root_for_testing(
          view->accessibility_backend);
  g_autoptr(GtkAccessible) retained_child =
      fl_view_gtk4_accessibility_ref_first_native_child_for_testing(
          retained_root);
  ASSERT_NE(retained_child, nullptr);

  g_object_run_dispose(G_OBJECT(view));
  g_clear_object(&view);

  for (GtkAccessible* node : {retained_root, retained_child}) {
    auto* iface = reinterpret_cast<FlGtkAccessibleInterface4_10*>(
        GTK_ACCESSIBLE_GET_IFACE(node));
    g_autoptr(GtkAccessible) parent = iface->get_accessible_parent(node);
    EXPECT_EQ(parent, nullptr);
    g_autoptr(GtkAccessible) first_child =
        iface->get_first_accessible_child(node);
    EXPECT_EQ(first_child, nullptr);
    g_autoptr(GtkAccessible) next = iface->get_next_accessible_sibling(node);
    EXPECT_EQ(next, nullptr);
    EXPECT_FALSE(iface->get_bounds(node, nullptr, nullptr, nullptr, nullptr));
  }
}

TEST_F(FlViewGtk4AccessibilityTest, RoleChangesReplaceAndDetachNativeNodes) {
  if (!fl_view_gtk4_accessibility_native_tree_is_enabled_for_testing()) {
    GTEST_SKIP() << "Native GtkAccessible traversal requires GTK 4.10+";
  }
  g_autoptr(FlView) view = fl_view_new(project);
  g_object_ref_sink(view);
  FlEngine* engine = fl_view_get_engine(view);
  StartEngine(engine);
  size_t calls = 0;
  fl_engine_get_embedder_api(engine)->SendSemanticsAction = MOCK_ENGINE_PROC(
      SendSemanticsAction, ([&](auto, const FlutterSendSemanticsActionInfo*) {
        calls++;
        return kSuccess;
      }));
  int32_t children[] = {1, 2};
  int32_t grandchildren[] = {3};
  FlutterSemanticsFlags root_flags = {};
  FlutterSemanticsFlags child_flags = {};
  child_flags.is_button = true;
  FlutterSemanticsNode2 root = {};
  root.child_count = 2;
  root.children_in_traversal_order = children;
  root.flags2 = &root_flags;
  root.actions = kFlutterSemanticsActionTap;
  FlutterSemanticsNode2 child = {};
  child.id = 1;
  child.child_count = 1;
  child.children_in_traversal_order = grandchildren;
  child.flags2 = &child_flags;
  child.actions = kFlutterSemanticsActionTap;
  FlutterSemanticsNode2 sibling = {};
  sibling.id = 2;
  FlutterSemanticsNode2 grandchild = {};
  grandchild.id = 3;
  FlutterSemanticsNode2* nodes[] = {&root, &child, &sibling, &grandchild};
  FlutterSemanticsUpdate2 update = {};
  update.view_id = fl_view_get_id(view);
  update.node_count = 4;
  update.nodes = nodes;
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  g_autoptr(GtkAccessible) old_root =
      fl_view_gtk4_accessibility_ref_native_root_for_testing(
          view->accessibility_backend);
  g_autoptr(GtkAccessible) old_child =
      fl_gtk_runtime_accessible_get_first_accessible_child(old_root);
  g_autoptr(GtkAccessible) retained_grandchild =
      fl_gtk_runtime_accessible_get_first_accessible_child(old_child);
  g_autoptr(GtkAccessible) retained_sibling =
      fl_view_gtk4_accessibility_ref_next_native_sibling_for_testing(old_child);
  ASSERT_NE(retained_grandchild, nullptr);
  ASSERT_NE(retained_sibling, nullptr);
  gtk_widget_activate_action(GTK_WIDGET(old_child), "flutter.tap", nullptr);
  EXPECT_EQ(calls, 1u);

  // A partial role update replaces only this node, preserving its descendants.
  child_flags.is_button = false;
  child_flags.is_checked = kFlutterCheckStateTrue;
  update.node_count = 1;
  update.nodes = &nodes[1];
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  g_autoptr(GtkAccessible) new_child =
      fl_gtk_runtime_accessible_get_first_accessible_child(old_root);
  ASSERT_NE(new_child, nullptr);
  ASSERT_NE(new_child, old_child);
  EXPECT_EQ(gtk_accessible_get_accessible_role(old_child),
            GTK_ACCESSIBLE_ROLE_BUTTON);
  EXPECT_EQ(gtk_accessible_get_accessible_role(new_child),
            GTK_ACCESSIBLE_ROLE_CHECKBOX);
  g_autoptr(GtkAccessible) new_grandchild =
      fl_gtk_runtime_accessible_get_first_accessible_child(new_child);
  EXPECT_EQ(new_grandchild, retained_grandchild);
  g_autoptr(GtkAccessible) new_sibling =
      fl_view_gtk4_accessibility_ref_next_native_sibling_for_testing(new_child);
  EXPECT_EQ(new_sibling, retained_sibling);
  gtk_widget_activate_action(GTK_WIDGET(old_child), "flutter.tap", nullptr);
  EXPECT_EQ(calls, 1u);
  gtk_widget_activate_action(GTK_WIDGET(new_child), "flutter.tap", nullptr);
  EXPECT_EQ(calls, 2u);

  // Root replacement must also update the render widget's exported child.
  root_flags.is_header = true;
  update.nodes = nodes;
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  g_autoptr(GtkAccessible) new_root =
      fl_view_gtk4_accessibility_ref_native_root_for_testing(
          view->accessibility_backend);
  ASSERT_NE(new_root, nullptr);
  ASSERT_NE(new_root, old_root);
  EXPECT_EQ(gtk_accessible_get_accessible_role(old_root),
            GTK_ACCESSIBLE_ROLE_GENERIC);
  EXPECT_EQ(gtk_accessible_get_accessible_role(new_root),
            GTK_ACCESSIBLE_ROLE_HEADING);
  g_autoptr(GtkAccessible) exported_root =
      fl_gtk_runtime_accessible_get_first_accessible_child(
          GTK_ACCESSIBLE(view->render_area));
  EXPECT_EQ(exported_root, new_root);
  g_autoptr(GtkAccessible) retained_child =
      fl_gtk_runtime_accessible_get_first_accessible_child(new_root);
  EXPECT_EQ(retained_child, new_child);
  auto* child_iface = reinterpret_cast<FlGtkAccessibleInterface4_10*>(
      GTK_ACCESSIBLE_GET_IFACE(new_child));
  g_autoptr(GtkAccessible) parent =
      child_iface->get_accessible_parent(new_child);
  EXPECT_EQ(parent, new_root);
  gtk_widget_activate_action(GTK_WIDGET(old_root), "flutter.tap", nullptr);
  EXPECT_EQ(calls, 2u);

  // A structural batch takes the rebuild path rather than the incremental path.
  children[0] = 2;
  children[1] = 1;
  child_flags.is_in_mutually_exclusive_group = true;
  update.node_count = 2;
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  g_autoptr(GtkAccessible) reordered_first =
      fl_gtk_runtime_accessible_get_first_accessible_child(new_root);
  EXPECT_EQ(reordered_first, retained_sibling);
  g_autoptr(GtkAccessible) radio =
      fl_view_gtk4_accessibility_ref_next_native_sibling_for_testing(
          reordered_first);
  ASSERT_NE(radio, nullptr);
  ASSERT_NE(radio, new_child);
  EXPECT_EQ(gtk_accessible_get_accessible_role(radio),
            GTK_ACCESSIBLE_ROLE_RADIO);
  g_autoptr(GtkAccessible) radio_child =
      fl_gtk_runtime_accessible_get_first_accessible_child(radio);
  EXPECT_EQ(radio_child, retained_grandchild);
  gtk_widget_activate_action(GTK_WIDGET(new_child), "flutter.tap", nullptr);
  EXPECT_EQ(calls, 2u);
  gtk_widget_activate_action(GTK_WIDGET(radio), "flutter.tap", nullptr);
  EXPECT_EQ(calls, 3u);

  for (GtkAccessible* obsolete : {old_root, old_child, new_child}) {
    auto* iface = reinterpret_cast<FlGtkAccessibleInterface4_10*>(
        GTK_ACCESSIBLE_GET_IFACE(obsolete));
    g_autoptr(GtkAccessible) obsolete_parent =
        iface->get_accessible_parent(obsolete);
    g_autoptr(GtkAccessible) obsolete_child =
        iface->get_first_accessible_child(obsolete);
    g_autoptr(GtkAccessible) obsolete_sibling =
        iface->get_next_accessible_sibling(obsolete);
    EXPECT_EQ(obsolete_parent, nullptr);
    EXPECT_EQ(obsolete_child, nullptr);
    EXPECT_EQ(obsolete_sibling, nullptr);
    EXPECT_FALSE(
        iface->get_bounds(obsolete, nullptr, nullptr, nullptr, nullptr));
  }
}

TEST_F(FlViewGtk4AccessibilityTest, BuildsNativeTreeFromSemantics) {
  if (!fl_view_gtk4_accessibility_native_tree_is_enabled_for_testing()) {
    GTEST_SKIP() << "Native GtkAccessible traversal requires GTK 4.10+";
  }

  FlView* view = fl_view_new(project);
  ASSERT_NE(view->accessibility_backend, nullptr);

  int32_t children[] = {1, 2, 3, 4};
  FlutterSemanticsFlags root_flags = {};
  FlutterSemanticsFlags button_flags = {};
  button_flags.is_button = kFlutterTristateTrue;
  button_flags.is_selected = kFlutterTristateTrue;
  FlutterSemanticsFlags toggle_flags = {};
  toggle_flags.is_toggled = kFlutterTristateTrue;
  toggle_flags.is_expanded = kFlutterTristateTrue;
  FlutterSemanticsFlags label_flags = {};
  FlutterSemanticsFlags read_only_text_flags = {};
  read_only_text_flags.is_text_field = true;
  read_only_text_flags.is_read_only = true;
  read_only_text_flags.is_multiline = true;
  FlutterSemanticsNode2 root = {
      .id = 0,
      .label = "root",
      .child_count = 4,
      .children_in_traversal_order = children,
      .flags2 = &root_flags,
  };
  FlutterSemanticsNode2 button = {
      .id = 1,
      .label = "button",
      .rect = {.left = 4, .top = 6, .right = 24, .bottom = 36},
      .flags2 = &button_flags,
  };
  FlutterSemanticsNode2 toggle = {
      .id = 2,
      .label = "toggle",
      .flags2 = &toggle_flags,
  };
  FlutterSemanticsNode2 label = {
      .id = 3,
      .label = "label",
      .flags2 = &label_flags,
  };
  FlutterSemanticsNode2 read_only_text = {
      .id = 4,
      .text_selection_base = 1,
      .text_selection_extent = 4,
      .label = "read-only text",
      .value = "one two",
      .flags2 = &read_only_text_flags,
  };
  FlutterSemanticsNode2* nodes[] = {&root, &button, &toggle, &label,
                                    &read_only_text};
  FlutterSemanticsUpdate2 update = {
      .node_count = 5,
      .nodes = nodes,
      .view_id = fl_view_get_id(view),
  };

  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);

  g_autoptr(GtkAccessible) native_root =
      fl_view_gtk4_accessibility_ref_native_root_for_testing(
          view->accessibility_backend);
  ASSERT_NE(native_root, nullptr);
  EXPECT_EQ(gtk_accessible_get_accessible_role(native_root),
            GTK_ACCESSIBLE_ROLE_GROUP);

  g_autoptr(GtkAccessible) exported_root =
      fl_gtk_runtime_accessible_get_first_accessible_child(
          GTK_ACCESSIBLE(view->render_area));
  EXPECT_EQ(exported_root, native_root);

  g_autoptr(GtkAccessible) first_child =
      fl_view_gtk4_accessibility_ref_first_native_child_for_testing(
          native_root);
  ASSERT_NE(first_child, nullptr);
  EXPECT_EQ(gtk_accessible_get_accessible_role(first_child),
            GTK_ACCESSIBLE_ROLE_BUTTON);

  int x = 0;
  int y = 0;
  int width = 0;
  int height = 0;
  EXPECT_TRUE(fl_view_gtk4_accessibility_get_native_bounds_for_testing(
      first_child, &x, &y, &width, &height));
  EXPECT_EQ(x, 4);
  EXPECT_EQ(y, 6);
  EXPECT_EQ(width, 20);
  EXPECT_EQ(height, 30);

  FlutterSemanticsNode2 updated_button = button;
  updated_button.label = "updated button";
  updated_button.transform.scaleX = 2;
  updated_button.transform.scaleY = 3;
  updated_button.transform.skewX = 0.5;
  updated_button.transform.skewY = 0.25;
  updated_button.transform.transX = 10;
  updated_button.transform.transY = 20;
  FlutterSemanticsNode2* updated_nodes[] = {&updated_button};
  FlutterSemanticsUpdate2 updated_update = {
      .node_count = 1,
      .nodes = updated_nodes,
      .view_id = fl_view_get_id(view),
  };
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &updated_update);

  g_autoptr(GtkAccessible) updated_root =
      fl_view_gtk4_accessibility_ref_native_root_for_testing(
          view->accessibility_backend);
  EXPECT_EQ(updated_root, native_root);
  g_autoptr(GtkAccessible) updated_first_child =
      fl_view_gtk4_accessibility_ref_first_native_child_for_testing(
          updated_root);
  EXPECT_EQ(updated_first_child, first_child);

  EXPECT_TRUE(fl_view_gtk4_accessibility_get_native_bounds_for_testing(
      updated_first_child, &x, &y, &width, &height));
  EXPECT_EQ(x, 21);
  EXPECT_EQ(y, 39);
  EXPECT_EQ(width, 55);
  EXPECT_EQ(height, 95);

  updated_button.transform.pers2 = 2;
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &updated_update);
  EXPECT_TRUE(fl_view_gtk4_accessibility_get_native_bounds_for_testing(
      updated_first_child, &x, &y, &width, &height));
  EXPECT_EQ(x, 10);
  EXPECT_EQ(y, 19);
  EXPECT_EQ(width, 28);
  EXPECT_EQ(height, 48);

  // Changing an ancestor must recompute the descendant's composed bounds.
  root.transform.transX = 100;
  FlutterSemanticsNode2* ancestor_update_nodes[] = {&root, &updated_button};
  FlutterSemanticsUpdate2 ancestor_update = {
      .node_count = 2,
      .nodes = ancestor_update_nodes,
      .view_id = fl_view_get_id(view),
  };
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &ancestor_update);
  EXPECT_TRUE(fl_view_gtk4_accessibility_get_native_bounds_for_testing(
      updated_first_child, &x, &y, &width, &height));
  // The root now starts at x=100. GTK adds that ancestor position itself.
  EXPECT_EQ(x, 10);
  EXPECT_EQ(y, 19);
  EXPECT_EQ(width, 28);
  EXPECT_EQ(height, 48);

  g_autoptr(GtkAccessible) second_child =
      fl_view_gtk4_accessibility_ref_next_native_sibling_for_testing(
          first_child);
  ASSERT_NE(second_child, nullptr);
  EXPECT_EQ(gtk_accessible_get_accessible_role(second_child),
            static_cast<GtkAccessibleRole>(GTK_ACCESSIBLE_ROLE_WINDOW + 1));

  g_autoptr(GtkAccessible) third_child =
      fl_view_gtk4_accessibility_ref_next_native_sibling_for_testing(
          second_child);
  ASSERT_NE(third_child, nullptr);
  EXPECT_EQ(gtk_accessible_get_accessible_role(third_child),
            GTK_ACCESSIBLE_ROLE_LABEL);
  g_autoptr(GtkAccessible) fourth_child =
      fl_view_gtk4_accessibility_ref_next_native_sibling_for_testing(
          third_child);
  ASSERT_NE(fourth_child, nullptr);
  EXPECT_EQ(gtk_accessible_get_accessible_role(fourth_child),
            GTK_ACCESSIBLE_ROLE_TEXT_BOX);
  EXPECT_EQ(fl_view_gtk4_accessibility_ref_next_native_sibling_for_testing(
                fourth_child),
            nullptr);

  if (fl_gtk_runtime_supports_native_accessibility_text()) {
    EXPECT_TRUE(g_type_is_a(G_OBJECT_TYPE(fourth_child),
                            fl_gtk_runtime_accessible_text_get_type()));
    g_autoptr(GBytes) text =
        fl_view_gtk4_accessibility_ref_native_text_for_testing(fourth_child);
    ASSERT_NE(text, nullptr);
    gsize text_length = 0;
    const gchar* text_data =
        static_cast<const gchar*>(g_bytes_get_data(text, &text_length));
    ASSERT_EQ(text_length, std::strlen("one two"));
    EXPECT_EQ(std::memcmp(text_data, "one two", text_length), 0);
  }

  // Reordering and removal must preserve retained objects and repair sibling
  // links even when the children themselves are absent from the update.
  int32_t reordered[] = {2, 1};
  root.child_count = 2;
  root.children_in_traversal_order = reordered;
  FlutterSemanticsNode2* root_only[] = {&root};
  update.node_count = 1;
  update.nodes = root_only;
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  g_autoptr(GtkAccessible) reordered_first =
      fl_view_gtk4_accessibility_ref_first_native_child_for_testing(
          native_root);
  EXPECT_EQ(reordered_first, second_child);
  g_autoptr(GtkAccessible) reordered_second =
      fl_view_gtk4_accessibility_ref_next_native_sibling_for_testing(
          second_child);
  EXPECT_EQ(reordered_second, first_child);
  EXPECT_EQ(fl_view_gtk4_accessibility_ref_next_native_sibling_for_testing(
                first_child),
            nullptr);
}

}  // namespace
