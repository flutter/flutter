// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux/fl_view_gtk4_accessibility_test.h"

#include "flutter/shell/platform/linux/fl_view_gtk4_accessibility.h"

#include "flutter/shell/platform/embedder/test_utils/proc_table_replacement.h"
#include "flutter/shell/platform/linux/fl_engine_private.h"
#include "flutter/shell/platform/linux/fl_gtk4_runtime_api.h"
#include "flutter/shell/platform/linux/fl_view_private.h"
#include "flutter/shell/platform/linux/public/flutter_linux/fl_standard_message_codec.h"
#include "flutter/testing/testing.h"

#include "gtest/gtest.h"

namespace {

// Run with the external AT-SPI client; ordinary unit runs do not require a bus.
TEST_F(FlViewGtk4AccessibilityTest, ExternalAtspiActivation) {
  if (g_strcmp0(g_getenv("FLUTTER_TEST_ATSPI_ACTION"), "1") != 0) {
    GTEST_SKIP() << "Requires an external AT-SPI action client";
  }
  ASSERT_TRUE(fl_view_gtk4_accessibility_native_tree_is_enabled_for_testing());
  g_autoptr(FlView) view = fl_view_new(project);
  g_object_ref_sink(view);
  FlEngine* view_engine = fl_view_get_engine(view);
  StartEngine(view_engine);
  size_t calls = 0;
  const FlutterViewId view_id = fl_view_get_id(view);
  const bool check_focus =
      g_strcmp0(g_getenv("FLUTTER_TEST_ATSPI_FOCUS"), "1") == 0;
  if (check_focus) {
    ASSERT_EQ(gtk_check_version(4, 18, 0), nullptr);
  }
  FlutterSemanticsFlags flags = {};
  flags.is_button = true;
  FlutterSemanticsNode2 button = {};
  button.label = "Flutter AT-SPI activation fixture";
  button.actions = kFlutterSemanticsActionTap;
  button.flags2 = &flags;
  const bool check_text =
      g_strcmp0(g_getenv("FLUTTER_TEST_ATSPI_TEXT"), "1") == 0;
  const bool check_selection =
      g_strcmp0(g_getenv("FLUTTER_TEST_ATSPI_SELECTION"), "1") == 0;
  if (check_selection) {
    ASSERT_TRUE(check_text);
    ASSERT_EQ(gtk_check_version(4, 22, 0), nullptr);
  }
  if (check_text) {
    ASSERT_TRUE(fl_gtk_runtime_supports_native_accessibility_text());
  }
  FlutterSemanticsFlags text_flags = {};
  text_flags.is_text_field = true;
  FlutterSemanticsNode2 text = {};
  text.id = 1;
  text.flags2 = &text_flags;
  text.label = "Flutter AT-SPI text fixture";
  text.value = "A\xF0\x9F\x98\x80 caf\xC3\xA9. Next sentence!\nFinal";
  text.text_selection_base = 1;
  text.text_selection_extent = 3;
  if (check_selection) {
    text.actions = kFlutterSemanticsActionSetSelection;
  }
  const FlutterSemanticsAction cursor_actions[] = {
      kFlutterSemanticsActionMoveCursorForwardByCharacter,
      kFlutterSemanticsActionMoveCursorBackwardByCharacter,
      kFlutterSemanticsActionMoveCursorForwardByWord,
      kFlutterSemanticsActionMoveCursorBackwardByWord,
  };
  for (const auto action : cursor_actions) {
    text.actions = static_cast<FlutterSemanticsAction>(text.actions | action);
  }
  const FlutterSemanticsAction adjustment_actions[] = {
      kFlutterSemanticsActionScrollLeft,   kFlutterSemanticsActionScrollRight,
      kFlutterSemanticsActionScrollUp,     kFlutterSemanticsActionScrollDown,
      kFlutterSemanticsActionIncrease,     kFlutterSemanticsActionDecrease,
      kFlutterSemanticsActionShowOnScreen, kFlutterSemanticsActionDismiss,
      kFlutterSemanticsActionFocus,        kFlutterSemanticsActionExpand,
      kFlutterSemanticsActionCollapse,     kFlutterSemanticsActionCopy,
      kFlutterSemanticsActionCut,          kFlutterSemanticsActionPaste,
  };
  FlutterSemanticsNode2 adjustment = {};
  adjustment.id = 2;
  adjustment.label = "Flutter AT-SPI adjustment fixture";
  for (const auto action : adjustment_actions) {
    adjustment.actions =
        static_cast<FlutterSemanticsAction>(adjustment.actions | action);
  }
  int32_t children[] = {2, 1};
  button.child_count = check_text ? 2 : 1;
  button.children_in_traversal_order = children;
  FlutterSemanticsNode2* nodes[] = {&button, &adjustment, &text};
  FlutterSemanticsUpdate2 update = {};
  update.view_id = view_id;
  update.node_count = check_text ? 3 : 2;
  update.nodes = nodes;
  size_t text_updates = 0;
  size_t selection_calls = 0;
  size_t adjustment_calls = 0;
  size_t cursor_calls = 0;
  const gchar* text_values[] = {
      "New \xF0\x9F\x98\x80 text",
      "New \xF0\x9F\x98\x81 text",
      "New \xF0\x9F\x98\x81 added text",
      "New \xF0\x9F\x98\x81 text",
  };
  fl_engine_get_embedder_api(view_engine)
      ->SendSemanticsAction = MOCK_ENGINE_PROC(
      SendSemanticsAction,
      ([&](auto, const FlutterSendSemanticsActionInfo* info) {
        EXPECT_EQ(info->view_id, view_id);
        if (info->node_id == 1 &&
            info->action != kFlutterSemanticsActionSetSelection) {
          EXPECT_TRUE(check_text);
          EXPECT_LT(cursor_calls, G_N_ELEMENTS(cursor_actions));
          if (cursor_calls < G_N_ELEMENTS(cursor_actions)) {
            EXPECT_EQ(info->action, cursor_actions[cursor_calls]);
          }
          g_autoptr(GBytes) bytes = g_bytes_new(info->data, info->data_length);
          g_autoptr(FlStandardMessageCodec) codec =
              fl_standard_message_codec_new();
          g_autoptr(FlValue) value = fl_message_codec_decode_message(
              FL_MESSAGE_CODEC(codec), bytes, nullptr);
          EXPECT_NE(value, nullptr);
          if (value != nullptr) {
            EXPECT_EQ(fl_value_get_type(value), FL_VALUE_TYPE_BOOL);
            if (fl_value_get_type(value) == FL_VALUE_TYPE_BOOL) {
              EXPECT_FALSE(fl_value_get_bool(value));
            }
          }
          cursor_calls++;
          return kSuccess;
        }
        if (info->node_id == 2) {
          EXPECT_LT(adjustment_calls, G_N_ELEMENTS(adjustment_actions));
          if (adjustment_calls < G_N_ELEMENTS(adjustment_actions)) {
            EXPECT_EQ(info->action, adjustment_actions[adjustment_calls]);
          }
          EXPECT_EQ(info->data_length, 0u);
          adjustment_calls++;
          return kSuccess;
        }
        if (info->action == kFlutterSemanticsActionSetSelection) {
          EXPECT_TRUE(check_selection);
          EXPECT_EQ(info->node_id, 1u);
          EXPECT_LT(selection_calls, 2u);
          g_autoptr(GBytes) bytes = g_bytes_new(info->data, info->data_length);
          g_autoptr(FlStandardMessageCodec) codec =
              fl_standard_message_codec_new();
          g_autoptr(FlValue) value = fl_message_codec_decode_message(
              FL_MESSAGE_CODEC(codec), bytes, nullptr);
          EXPECT_NE(value, nullptr);
          if (value != nullptr) {
            EXPECT_EQ(fl_value_get_int(fl_value_lookup_string(value, "base")),
                      selection_calls == 0 ? 6 : 4);
            EXPECT_EQ(fl_value_get_int(fl_value_lookup_string(value, "extent")),
                      6);
          }
          selection_calls++;
          return kSuccess;
        }
        EXPECT_EQ(info->node_id, 0u);
        EXPECT_EQ(info->action, kFlutterSemanticsActionTap);
        if (check_text && text_updates < 4) {
          text.value = text_values[text_updates++];
          text.text_selection_base = 4;
          text.text_selection_extent = 6;
          fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                                   &update);
          // Repeating the same batch must not emit text events.
          fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                                   &update);
          return kSuccess;
        }
        calls++;
        if (check_focus && calls <= 2) {
          flags.is_focused =
              calls == 1 ? kFlutterTristateTrue : kFlutterTristateFalse;
          fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                                   &update);
          // Neither a geometry-only change nor a repeated
          // batch should duplicate the focus notification.
          button.rect.right++;
          fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                                   &update);
          fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                                   &update);
        } else {
          g_main_loop_quit(loop);
        }
        return kSuccess;
      }));
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);

  // Export the real render widget and native tree without starting GL
  // rendering.
  g_autoptr(GtkWidget) surface = GTK_WIDGET(g_object_ref(view->render_area));
  g_signal_handlers_disconnect_by_data(surface, view);
  gtk_box_remove(GTK_BOX(view), surface);
  g_autoptr(GtkWindow) window = GTK_WINDOW(gtk_window_new());
  g_object_ref_sink(window);
  gtk_window_set_child(window, surface);
  gtk_window_present(window);
  guint timeout = g_timeout_add_seconds(
      15,
      [](gpointer data) -> gboolean {
        g_main_loop_quit(static_cast<GMainLoop*>(data));
        return G_SOURCE_CONTINUE;
      },
      loop);
  g_main_loop_run(loop);
  g_source_remove(timeout);
  EXPECT_EQ(calls, check_focus ? 3u : 1u);
  EXPECT_EQ(text_updates, check_text ? 4u : 0u);
  EXPECT_EQ(selection_calls, check_selection ? 2u : 0u);
  EXPECT_EQ(adjustment_calls, G_N_ELEMENTS(adjustment_actions));
  EXPECT_EQ(cursor_calls, check_text ? G_N_ELEMENTS(cursor_actions) : 0u);
  gtk_window_set_child(window, nullptr);
  gtk_box_append(GTK_BOX(view), surface);
  gtk_window_destroy(window);
}

// Keep a second native view alive while clients query the removed view.
TEST_F(FlViewGtk4AccessibilityTest, ExternalAtspiLifetime) {
  if (g_strcmp0(g_getenv("FLUTTER_TEST_ATSPI_LIFETIME"), "1") != 0) {
    GTEST_SKIP() << "Requires the external AT-SPI lifetime client";
  }
  ASSERT_TRUE(fl_view_gtk4_accessibility_native_tree_is_enabled_for_testing());
  g_autoptr(FlView) view = fl_view_new(project);
  g_object_ref_sink(view);
  FlEngine* engine = fl_view_get_engine(view);
  StartEngine(engine);
  g_autoptr(FlView) control = fl_view_new_for_engine(engine);
  g_object_ref_sink(control);
  const FlutterViewId target_id = fl_view_get_id(view);
  const FlutterViewId control_id = fl_view_get_id(control);
  ASSERT_NE(target_id, control_id);
  FlutterSemanticsFlags flags = {};
  flags.is_button = true;
  flags.is_focused = kFlutterTristateTrue;
  FlutterSemanticsNode2 root = {};
  root.label = "Lifetime root";
  root.rect = {0, 0, 300, 200};
  int32_t root_children[] = {18};
  root.child_count = 1;
  root.children_in_traversal_order = root_children;
  FlutterSemanticsNode2 parent = {};
  parent.id = 18;
  parent.label = "Lifetime old parent";
  parent.rect = {10, 10, 210, 110};
  int32_t child_id = 19;
  parent.child_count = 1;
  parent.children_in_traversal_order = &child_id;
  FlutterSemanticsNode2 child = {};
  child.id = 19;
  child.label = "Lifetime child";
  child.flags2 = &flags;
  child.actions = kFlutterSemanticsActionTap;
  child.rect = {20, 20, 100, 60};
  FlutterSemanticsNode2* nodes[] = {&root, &parent, &child};
  FlutterSemanticsUpdate2 update = {};
  update.view_id = target_id;
  update.node_count = 3;
  update.nodes = nodes;
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  FlutterSemanticsFlags control_flags = {};
  control_flags.is_button = true;
  FlutterSemanticsNode2 controller = {};
  controller.label = "Lifetime controller";
  controller.flags2 = &control_flags;
  controller.actions = kFlutterSemanticsActionTap;
  controller.rect = {0, 0, 120, 80};
  FlutterSemanticsNode2* control_nodes[] = {&controller};
  FlutterSemanticsUpdate2 control_update = {};
  control_update.view_id = control_id;
  control_update.node_count = 1;
  control_update.nodes = control_nodes;
  fl_view_gtk4_accessibility_handle_update(control->accessibility_backend,
                                           &control_update);
  g_autoptr(GtkAccessible) retained_root =
      fl_view_gtk4_accessibility_ref_native_root_for_testing(
          view->accessibility_backend);
  g_autoptr(GtkAccessible) retained_parent =
      fl_gtk_runtime_accessible_get_first_accessible_child(retained_root);
  g_autoptr(GtkAccessible) retained_child =
      fl_gtk_runtime_accessible_get_first_accessible_child(retained_parent);
  ASSERT_NE(retained_child, nullptr);
  g_autoptr(GtkWidget) surface = GTK_WIDGET(g_object_ref(view->render_area));
  g_autoptr(GtkWidget) control_surface =
      GTK_WIDGET(g_object_ref(control->render_area));
  g_signal_handlers_disconnect_by_data(surface, view);
  g_signal_handlers_disconnect_by_data(control_surface, control);
  gtk_box_remove(GTK_BOX(view), surface);
  gtk_box_remove(GTK_BOX(control), control_surface);
  g_autoptr(GtkWindow) window = GTK_WINDOW(gtk_window_new());
  g_object_ref_sink(window);
  g_autoptr(GtkWindow) control_window = GTK_WINDOW(gtk_window_new());
  g_object_ref_sink(control_window);
  gtk_window_set_title(window, "Lifetime target window");
  gtk_window_set_child(window, surface);
  gtk_window_set_child(control_window, control_surface);
  gtk_window_present(window);
  gtk_window_present(control_window);
  ASSERT_TRUE(gtk_widget_get_realized(GTK_WIDGET(retained_child)));
  g_autoptr(GMainLoop) loop = g_main_loop_new(nullptr, FALSE);
  size_t steps = 0;
  size_t child_calls = 0;
  bool destroyed = false;
  fl_engine_get_embedder_api(engine)->SendSemanticsAction = MOCK_ENGINE_PROC(
      SendSemanticsAction,
      ([&](auto, const FlutterSendSemanticsActionInfo* info) {
        EXPECT_EQ(info->action, kFlutterSemanticsActionTap);
        if (info->view_id == target_id) {
          EXPECT_EQ(info->node_id, 19u);
          EXPECT_EQ(steps, 2u);
          EXPECT_FALSE(destroyed);
          child_calls++;
          return kSuccess;
        }
        EXPECT_EQ(info->view_id, control_id);
        EXPECT_EQ(info->node_id, 0u);
        steps++;
        if (steps == 1) {
          // Removing the label changes the parent role from GROUP to GENERIC.
          // Keep the child's ID and role while changing its published label.
          parent.label = "";
          child.label = "Lifetime renamed child";
          fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                                   &update);
          g_autoptr(GtkAccessible) replacement =
              fl_gtk_runtime_accessible_get_first_accessible_child(
                  retained_root);
          EXPECT_NE(replacement, retained_parent);
          if (replacement == nullptr) {
            ADD_FAILURE() << "Missing replacement parent";
            return kInternalInconsistency;
          }
          g_autoptr(GtkAccessible) current =
              fl_gtk_runtime_accessible_get_first_accessible_child(replacement);
          EXPECT_EQ(current, retained_child);
        } else if (steps == 2) {
          // Root-only reparenting preserves the omitted child and removes its
          // old parent while all proxies have native AT-SPI contexts.
          root.children_in_traversal_order = &child_id;
          update.node_count = 1;
          fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                                   &update);
          g_autoptr(GtkAccessible) current =
              fl_gtk_runtime_accessible_get_first_accessible_child(
                  retained_root);
          EXPECT_EQ(current, retained_child);
          EXPECT_TRUE(gtk_widget_get_realized(GTK_WIDGET(retained_child)));
        } else if (steps == 3) {
          gtk_window_set_child(window, nullptr);
          gtk_box_append(GTK_BOX(view), surface);
          gtk_window_destroy(window);
          g_object_run_dispose(G_OBJECT(view));
          g_clear_object(&view);
          destroyed = true;
          EXPECT_FALSE(gtk_widget_get_realized(GTK_WIDGET(retained_child)));
          EXPECT_FALSE(fl_view_gtk4_accessibility_get_native_bounds_for_testing(
              retained_child, nullptr, nullptr, nullptr, nullptr));
          gtk_widget_activate_action(GTK_WIDGET(retained_child), "flutter.tap",
                                     nullptr);
          EXPECT_EQ(child_calls, 1u);
          controller.label = "Lifetime destroyed";
          fl_view_gtk4_accessibility_handle_update(
              control->accessibility_backend, &control_update);
        } else {
          EXPECT_EQ(steps, 4u);
          EXPECT_EQ(child_calls, 1u);
          g_main_loop_quit(loop);
        }
        return kSuccess;
      }));
  guint timeout = g_timeout_add_seconds(
      20,
      [](gpointer data) -> gboolean {
        g_main_loop_quit(static_cast<GMainLoop*>(data));
        return G_SOURCE_REMOVE;
      },
      loop);
  g_main_loop_run(loop);
  if (steps == 3) {
    g_source_remove(timeout);
  }
  EXPECT_EQ(steps, 4u);
  EXPECT_EQ(child_calls, 1u);
  EXPECT_TRUE(destroyed);
  gtk_window_set_child(control_window, nullptr);
  gtk_box_append(GTK_BOX(control), control_surface);
  gtk_window_destroy(control_window);
  if (!destroyed) {
    gtk_window_set_child(window, nullptr);
    gtk_box_append(GTK_BOX(view), surface);
    gtk_window_destroy(window);
  }
}

// Check GTK's parent-relative geometry through an external AT-SPI client.
TEST_F(FlViewGtk4AccessibilityTest, ExternalAtspiGeometry) {
  if (g_strcmp0(g_getenv("FLUTTER_TEST_ATSPI_GEOMETRY"), "1") != 0) {
    GTEST_SKIP() << "Requires an external AT-SPI geometry client";
  }
  ASSERT_TRUE(fl_view_gtk4_accessibility_native_tree_is_enabled_for_testing());
  g_autoptr(FlView) view = fl_view_new(project);
  g_object_ref_sink(view);
  StartEngine(fl_view_get_engine(view));
  const bool overlap =
      g_strcmp0(g_getenv("FLUTTER_TEST_ATSPI_OVERLAP"), "1") == 0;
  FlutterSemanticsFlags flags[4] = {};
  flags[3].is_button = true;
  flags[3].is_hidden = !overlap;
  flags[2].is_button = true;
  FlutterSemanticsNode2 root = {};
  root.id = 0;
  root.label = "Geometry root";
  root.flags2 = &flags[0];
  root.rect = {5, 7, 305, 207};
  root.transform = {.scaleX = 2, .transX = 30, .scaleY = 2, .transY = 40};
  int32_t root_children[] = {1};
  root.child_count = 1;
  root.children_in_traversal_order = root_children;
  FlutterSemanticsNode2 group = {};
  group.id = 1;
  group.label = "Geometry group";
  group.flags2 = &flags[1];
  group.rect = {3, 5, 103, 85};
  group.transform.transX = 20;
  group.transform.transY = 10;
  int32_t group_children[] = {2, 3};
  group.child_count = 2;
  group.children_in_traversal_order = group_children;
  int32_t hit_order[] = {2, 3};
  group.children_in_hit_test_order = hit_order;
  FlutterSemanticsNode2 button = {};
  button.id = 2;
  button.label = "Geometry button";
  button.flags2 = &flags[2];
  button.actions = kFlutterSemanticsActionTap;
  button.rect = {4.5, 6.5, 24.5, 16.5};
  button.transform.transX = 7;
  button.transform.transY = 11;
  // A later, overlapping hidden sibling must neither enter native traversal
  // nor intercept point lookup for the visible button.
  FlutterSemanticsNode2 hidden = button;
  hidden.id = 3;
  hidden.label =
      overlap ? "Overlapping geometry button" : "Hidden geometry button";
  hidden.flags2 = &flags[3];
  FlutterSemanticsNode2* nodes[] = {&root, &group, &button, &hidden};
  FlutterSemanticsUpdate2 update = {};
  update.view_id = fl_view_get_id(view);
  update.node_count = G_N_ELEMENTS(nodes);
  update.nodes = nodes;
  fl_view_gtk4_accessibility_handle_update(view->accessibility_backend,
                                           &update);
  g_autoptr(GMainLoop) loop = g_main_loop_new(nullptr, FALSE);
  size_t calls = 0;
  fl_engine_get_embedder_api(fl_view_get_engine(view))->SendSemanticsAction =
      MOCK_ENGINE_PROC(SendSemanticsAction,
                       ([&](auto engine, const auto* info) {
                         EXPECT_EQ(info->view_id, fl_view_get_id(view));
                         EXPECT_EQ(info->node_id, 2u);
                         EXPECT_EQ(info->action, kFlutterSemanticsActionTap);
                         if (calls++ == 0) {
                           root.transform.transX += 12;
                           root.transform.transY += 8;
                           hit_order[0] = 3;
                           hit_order[1] = 2;
                           FlutterSemanticsNode2* partial[] = {&root, &group};
                           FlutterSemanticsUpdate2 ancestor = update;
                           ancestor.node_count = overlap ? 2 : 1;
                           ancestor.nodes = partial;
                           fl_view_gtk4_accessibility_handle_update(
                               view->accessibility_backend, &ancestor);
                         } else {
                           // Route navigation removes a realized subtree whose
                           // descendants can still have pending GTK states.
                           root.child_count = 0;
                           root.children_in_traversal_order = nullptr;
                           FlutterSemanticsNode2* partial[] = {&root};
                           FlutterSemanticsUpdate2 removal = update;
                           removal.node_count = 1;
                           removal.nodes = partial;
                           fl_view_gtk4_accessibility_handle_update(
                               view->accessibility_backend, &removal);
                           g_main_loop_quit(loop);
                         }
                         return kSuccess;
                       }));
  GtkWidget* surface = view->render_area;
  // The test already started the mock engine. Keep the real widget hierarchy
  // without invoking the rendering lifecycle a second time.
  g_signal_handlers_disconnect_by_data(surface, view);
  g_autoptr(GtkWindow) window = GTK_WINDOW(gtk_window_new());
  g_object_ref_sink(window);
  gtk_window_set_title(window, "Geometry window");
  GtkWidget* host = gtk_fixed_new();
  gtk_window_set_child(window, host);
  gtk_widget_set_size_request(GTK_WIDGET(view), 700, 600);
  gtk_fixed_put(GTK_FIXED(host), GTK_WIDGET(view), 37, 29);
  GtkWidget* visibility_button =
      gtk_button_new_with_label("Toggle geometry view");
  gtk_fixed_put(GTK_FIXED(host), visibility_button, 37, 640);
  g_signal_connect_swapped(
      visibility_button, "clicked", G_CALLBACK(+[](GtkWidget* view) {
        gtk_widget_set_visible(view, !gtk_widget_get_visible(view));
      }),
      view);
  gtk_window_set_default_size(window, 800, 700);
  gtk_window_present(window);
  g_print("GEOMETRY_SCALE %d\n", gtk_widget_get_scale_factor(surface));
  g_print("GEOMETRY_RUNTIME {\"gtk\":\"%u.%u.%u\",\"glib\":\"%u.%u.%u\"}\n",
          gtk_get_major_version(), gtk_get_minor_version(),
          gtk_get_micro_version(), glib_major_version, glib_minor_version,
          glib_micro_version);
  guint timeout = g_timeout_add_seconds(
      15,
      [](gpointer data) -> gboolean {
        g_main_loop_quit(static_cast<GMainLoop*>(data));
        return G_SOURCE_REMOVE;
      },
      loop);
  g_main_loop_run(loop);
  if (calls == 2) {
    g_source_remove(timeout);
  }
  EXPECT_EQ(calls, 2u);
  gtk_window_destroy(window);
}

}  // namespace
