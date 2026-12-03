// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux/public/flutter_linux/fl_view.h"

#include <memory>

#include "flutter/shell/platform/embedder/test_utils/proc_table_replacement.h"
#include "flutter/shell/platform/linux/fl_engine_private.h"
#include "flutter/shell/platform/linux/fl_opengl_manager.h"
#include "flutter/shell/platform/linux/fl_renderable.h"
#include "flutter/shell/platform/linux/fl_text_input_handler.h"
#include "flutter/shell/platform/linux/fl_view_private.h"
#include "flutter/shell/platform/linux/testing/fl_test.h"
#include "flutter/shell/platform/linux/testing/fl_test_gtk_logs.h"
#include "flutter/shell/platform/linux/testing/mock_gtk.h"

#include "flutter/shell/platform/linux/testing/linux_test.h"
#include "gtest/gtest.h"

// FIXME(robert-ancell): Disabled, see below.
#if 0
static void first_frame_cb(FlView* view, gboolean* first_frame_emitted) {
  *first_frame_emitted = TRUE;
}
#endif

class FlViewTest : public flutter::testing::LinuxTest {};

TEST_F(FlViewTest, GetEngine) {
  FlView* view = fl_view_new(project);

  // Check the engine is immediately available (i.e. before the widget is
  // realized).
  FlEngine* engine = fl_view_get_engine(view);
  EXPECT_NE(engine, nullptr);
}

TEST_F(FlViewTest, StateUpdateDoesNotHappenInInit) {
  FlView* view = fl_view_new(project);
  // Check that creating a view doesn't try to query the window state in
  // initialization, causing a critical log to be issued.
  EXPECT_FALSE(
      flutter::testing::fl_has_received_gtk_log_level(G_LOG_LEVEL_CRITICAL));

  (void)view;
}

// Disposing a view that holds the text input focus clears the handler's
// widget pointer so it does not dangle.
// https://github.com/flutter/flutter/issues/188657
TEST_F(FlViewTest, DisposeClearsTextInputWidget) {
  FlView* view = fl_view_new(project);
  g_object_ref_sink(view);
  g_autoptr(FlEngine) engine =
      FL_ENGINE(g_object_ref(fl_view_get_engine(view)));
  StartEngine(engine);
  FlTextInputHandler* handler = fl_engine_get_text_input_handler(engine);

  // Give the view text input focus.
  fl_text_input_handler_set_widget(handler, GTK_WIDGET(view));
  EXPECT_EQ(fl_text_input_handler_get_widget(handler), GTK_WIDGET(view));

  // Destroy the view while the engine and handler persist.
  g_object_unref(view);

  EXPECT_EQ(fl_text_input_handler_get_widget(handler), nullptr);
}

TEST_F(FlViewTest, PresentLayersAfterDestroy) {
  // Create a view and destroy it.
  FlView* view = fl_view_new(project);
  g_object_ref_sink(view);
  fl_gtk_widget_destroy(GTK_WIDGET(view));

  // Present a frame on a destroyed widget.
  fl_renderable_present_layers(FL_RENDERABLE(view), nullptr, 0);

  g_object_unref(view);
}

TEST_F(FlViewTest, RendererOutlivesDestroy) {
  FlView* view = fl_view_new(project);
  g_object_ref_sink(view);

  // The renderer is inside an event box in the view.
  g_autoptr(GList) view_children =
      gtk_container_get_children(GTK_CONTAINER(view));
  ASSERT_NE(view_children, nullptr);
  g_autoptr(GList) event_box_children =
      gtk_container_get_children(GTK_CONTAINER(view_children->data));
  ASSERT_NE(event_box_children, nullptr);
  gboolean renderer_finalized = FALSE;
  g_object_set_data_full(
      G_OBJECT(event_box_children->data), "finalized", &renderer_finalized,
      [](gpointer data) { *static_cast<gboolean*>(data) = TRUE; });

  // The raster thread may still be presenting to a destroyed view, so the
  // renderer needs to remain until the view is finalized.
  fl_gtk_widget_destroy(GTK_WIDGET(view));
  EXPECT_FALSE(renderer_finalized);

  g_object_unref(view);
  EXPECT_TRUE(renderer_finalized);
}

// FIXME(robert-ancell): Disabling this test as it requires the FlView
// to be realized to work after some refactoring. This is proving to be
// very difficult to mock. Following PRs will change this code so enable the
// test again after that.
#if 0
TEST_F(FlViewTest, FirstFrameSignal) {
  FlView* view = fl_view_new(project);
  gboolean first_frame_emitted = FALSE;
  g_signal_connect(view, "first-frame", G_CALLBACK(first_frame_cb),
                   &first_frame_emitted);

  EXPECT_FALSE(first_frame_emitted);

  fl_renderable_present_layers(FL_RENDERABLE(view), nullptr, 0);

  // Signal is emitted in idle, clear the main loop.
  while (g_main_context_iteration(g_main_context_default(), FALSE)) {
    // Repeat until nothing to iterate on.
  }

  // Check view has detected frame.
  EXPECT_TRUE(first_frame_emitted);
}
#endif

// Check semantics update applied
TEST_F(FlViewTest, SemanticsUpdate) {
  FlView* view = fl_view_new(project);

  FlEngine* engine = fl_view_get_engine(view);
  StartEngine(engine);

  FlutterSemanticsFlags flags = {};
  FlutterSemanticsNode2 root_node = {
      .id = 0, .label = "root", .flags2 = &flags};
  FlutterSemanticsNode2* nodes[1] = {&root_node};
  FlutterSemanticsUpdate2 update = {
      .node_count = 1, .nodes = nodes, .view_id = 0};
  g_signal_emit_by_name(engine, "update-semantics", &update);

  FlViewAccessible* accessible = fl_view_get_accessible(view);
  EXPECT_EQ(atk_object_get_n_accessible_children(ATK_OBJECT(accessible)), 1);
  AtkObject* root_object =
      atk_object_ref_accessible_child(ATK_OBJECT(accessible), 0);
  EXPECT_STREQ(atk_object_get_name(root_object), "root");
}

// Check semantics update converts physical extents using widget scale factor.
TEST_F(FlViewTest, SemanticsUpdateScaled) {
  ::testing::NiceMock<flutter::testing::MockGtk> mock_gtk;
  ON_CALL(mock_gtk, gtk_widget_get_scale_factor(::testing::_))
      .WillByDefault(::testing::Return(2));

  FlView* view = fl_view_new(project);
  g_object_ref_sink(view);

  FlEngine* engine = fl_view_get_engine(view);
  StartEngine(engine);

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
  FlutterSemanticsNode2 button_node = {
      .id = 1,
      .label = "button",
      .rect = {0, 0, 400, 80},
      .transform = {2, 0, 0, 0, 2, 400, 0, 0, 1},
      .flags2 = &flags,
      .identifier = ""};
  FlutterSemanticsNode2* nodes[2] = {&root_node, &button_node};
  FlutterSemanticsUpdate2 update = {
      .node_count = 2, .nodes = nodes, .view_id = 0};
  g_signal_emit_by_name(engine, "update-semantics", &update);

  FlViewAccessible* accessible = fl_view_get_accessible(view);
  EXPECT_EQ(fl_view_accessible_get_scale_factor(accessible), 2);
  ASSERT_EQ(atk_object_get_n_accessible_children(ATK_OBJECT(accessible)), 1);
  AtkObject* root_object =
      atk_object_ref_accessible_child(ATK_OBJECT(accessible), 0);
  ASSERT_NE(root_object, nullptr);
  AtkObject* button_object = atk_object_ref_accessible_child(root_object, 0);
  ASSERT_NE(button_object, nullptr);

  gint x = 0, y = 0, width = 0, height = 0;
  atk_component_get_extents(ATK_COMPONENT(button_object), &x, &y, &width,
                            &height, ATK_XY_PARENT);
  EXPECT_EQ(x, 0);
  EXPECT_EQ(y, 200);
  EXPECT_EQ(width, 400);
  EXPECT_EQ(height, 80);

  // The unparented view is not drawable, so GTK reports G_MININT window
  // coordinates; verify that sentinel is preserved while size remains scaled.
  atk_component_get_extents(ATK_COMPONENT(button_object), &x, &y, &width,
                            &height, ATK_XY_WINDOW);
  EXPECT_EQ(x, G_MININT);
  EXPECT_EQ(y, G_MININT);
  EXPECT_EQ(width, 400);
  EXPECT_EQ(height, 80);

  g_object_unref(button_object);
  g_object_unref(root_object);
  fl_gtk_widget_destroy(GTK_WIDGET(view));
  g_object_unref(view);
}

// Check semantics update ignored for other view
TEST_F(FlViewTest, SemanticsUpdateOtherView) {
  FlView* view = fl_view_new(project);

  FlEngine* engine = fl_view_get_engine(view);
  StartEngine(engine);

  FlutterSemanticsFlags flags = {};
  FlutterSemanticsNode2 root_node = {
      .id = 0, .label = "root", .flags2 = &flags};
  FlutterSemanticsNode2* nodes[1] = {&root_node};
  FlutterSemanticsUpdate2 update = {
      .node_count = 1, .nodes = nodes, .view_id = 99};
  g_signal_emit_by_name(engine, "update-semantics", &update);

  FlViewAccessible* accessible = fl_view_get_accessible(view);
  EXPECT_EQ(atk_object_get_n_accessible_children(ATK_OBJECT(accessible)), 0);
}

// Check secondary view is registered with engine.
TEST_F(FlViewTest, SecondaryView) {
  FlView* implicit_view = fl_view_new(project);

  FlEngine* engine = fl_view_get_engine(implicit_view);

  auto view_id = std::make_shared<FlutterViewId>(-1);
  fl_engine_get_embedder_api(engine)->AddView = MOCK_ENGINE_PROC(
      AddView, ([view_id](auto engine, const FlutterAddViewInfo* info) {
        *view_id = info->view_id;
        FlutterAddViewResult result = {
            .struct_size = sizeof(FlutterAddViewResult),
            .added = true,
            .user_data = info->user_data};
        info->add_view_callback(&result);
        return kSuccess;
      }));

  StartEngine(engine);

  FlView* secondary_view = fl_view_new_for_engine(engine);
  EXPECT_EQ(*view_id, fl_view_get_id(secondary_view));
}

// Check secondary view that fails registration.
TEST_F(FlViewTest, SecondaryViewError) {
  FlView* implicit_view = fl_view_new(project);

  FlEngine* engine = fl_view_get_engine(implicit_view);

  auto view_id = std::make_shared<FlutterViewId>(-1);
  fl_engine_get_embedder_api(engine)->AddView = MOCK_ENGINE_PROC(
      AddView, ([view_id](auto engine, const FlutterAddViewInfo* info) {
        *view_id = info->view_id;
        return kInvalidArguments;
      }));

  StartEngine(engine);

  FlView* secondary_view = fl_view_new_for_engine(engine);
  EXPECT_EQ(*view_id, fl_view_get_id(secondary_view));
}

// Check views are deregistered on destruction.
TEST_F(FlViewTest, ViewDestroy) {
  FlView* implicit_view = fl_view_new(project);

  FlEngine* engine = fl_view_get_engine(implicit_view);

  g_autoptr(GPtrArray) removed_views = g_ptr_array_new();
  fl_engine_get_embedder_api(engine)->RemoveView = MOCK_ENGINE_PROC(
      RemoveView,
      ([removed_views](auto engine, const FlutterRemoveViewInfo* info) {
        g_ptr_array_add(removed_views, GINT_TO_POINTER(info->view_id));
        return kSuccess;
      }));

  StartEngine(engine);

  FlView* secondary_view = fl_view_new_for_engine(engine);

  int64_t implicit_view_id = fl_view_get_id(implicit_view);
  int64_t secondary_view_id = fl_view_get_id(secondary_view);

  fl_gtk_widget_destroy(GTK_WIDGET(secondary_view));
  fl_gtk_widget_destroy(GTK_WIDGET(implicit_view));

  EXPECT_EQ(removed_views->len, 2u);
  EXPECT_EQ(GPOINTER_TO_INT(g_ptr_array_index(removed_views, 0)),
            secondary_view_id);
  EXPECT_EQ(GPOINTER_TO_INT(g_ptr_array_index(removed_views, 1)),
            implicit_view_id);
}

// Check views deregistered with errors works.
TEST_F(FlViewTest, ViewDestroyError) {
  FlView* implicit_view = fl_view_new(project);

  FlEngine* engine = fl_view_get_engine(implicit_view);

  fl_engine_get_embedder_api(engine)->RemoveView = MOCK_ENGINE_PROC(
      RemoveView, ([](auto engine, const FlutterRemoveViewInfo* info) {
        return kInvalidArguments;
      }));

  StartEngine(engine);

  FlView* secondary_view = fl_view_new_for_engine(engine);

  fl_gtk_widget_destroy(GTK_WIDGET(secondary_view));
  fl_gtk_widget_destroy(GTK_WIDGET(implicit_view));
}

// Check can create a view that is sized to the content.
TEST_F(FlViewTest, SizedToContent) {
  FlView* implicit_view = fl_view_new(project);

  FlEngine* engine = fl_view_get_engine(implicit_view);

  fl_engine_get_embedder_api(engine)->RemoveView = MOCK_ENGINE_PROC(
      RemoveView, ([](auto engine, const FlutterRemoveViewInfo* info) {
        return kInvalidArguments;
      }));

  StartEngine(engine);

  FlView* secondary_view = fl_view_new_sized_to_content(engine);

  fl_gtk_widget_destroy(GTK_WIDGET(secondary_view));
  fl_gtk_widget_destroy(GTK_WIDGET(implicit_view));
}

// Check that destroying a view with its own engine doesn't break the OpenGL
// state of another engine, as they share the same EGL display.
// https://github.com/flutter/flutter/issues/194399
TEST_F(FlViewTest, DestroyViewWithSeparateEngine) {
  FlView* view1 = fl_view_new(project);
  g_object_ref_sink(view1);
  FlView* view2 = fl_view_new(project);
  g_object_ref_sink(view2);

  FlEngine* engine1 = fl_view_get_engine(view1);
  FlEngine* engine2 = fl_view_get_engine(view2);
  EXPECT_NE(engine1, engine2);

  // Complete view removal so the engine is not held by the pending request.
  fl_engine_get_embedder_api(engine2)->RemoveView = MOCK_ENGINE_PROC(
      RemoveView, ([](auto engine, const FlutterRemoveViewInfo* info) {
        FlutterRemoveViewResult result = {
            .struct_size = sizeof(FlutterRemoveViewResult),
            .removed = true,
            .user_data = info->user_data};
        info->remove_view_callback(&result);
        return kSuccess;
      }));

  // Destroy the second view, which disposes its engine.
  g_object_add_weak_pointer(G_OBJECT(engine2),
                            reinterpret_cast<gpointer*>(&engine2));
  fl_gtk_widget_destroy(GTK_WIDGET(view2));
  g_object_unref(view2);
  while (g_main_context_iteration(nullptr, FALSE)) {
  }
  ASSERT_EQ(engine2, nullptr);

  // The first engine can still use OpenGL.
  FlOpenGLManager* opengl_manager = fl_engine_get_opengl_manager(engine1);
  EXPECT_TRUE(fl_opengl_manager_make_current(opengl_manager));
  EXPECT_TRUE(fl_opengl_manager_make_resource_current(opengl_manager));
  EXPECT_TRUE(fl_opengl_manager_clear_current(opengl_manager));

  fl_gtk_widget_destroy(GTK_WIDGET(view1));
  g_object_unref(view1);
}
