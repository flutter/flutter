// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux/public/flutter_linux/fl_view.h"

#include <memory>

#include "flutter/shell/platform/embedder/test_utils/proc_table_replacement.h"
#include "flutter/shell/platform/linux/fl_engine_private.h"
#include "flutter/shell/platform/linux/fl_renderable.h"
#include "flutter/shell/platform/linux/fl_text_input_handler.h"
#include "flutter/shell/platform/linux/fl_view_private.h"
#include "flutter/shell/platform/linux/testing/fl_test_gtk_logs.h"
#include "flutter/shell/platform/linux/testing/linux_test.h"
#include "gtest/gtest.h"

namespace {

class FlViewLifecycleTest : public flutter::testing::LinuxTest {};

TEST_F(FlViewLifecycleTest, GetEngine) {
  g_autoptr(FlView) view = fl_view_new(project);
  g_object_ref_sink(view);

  // Check the engine is immediately available (i.e. before the widget is
  // realized).
  FlEngine* engine = fl_view_get_engine(view);
  EXPECT_NE(engine, nullptr);
}

TEST_F(FlViewLifecycleTest, StateUpdateDoesNotHappenInInit) {
  g_autoptr(FlView) view = fl_view_new(project);
  g_object_ref_sink(view);
  // Check that creating a view doesn't try to query the window state in
  // initialization, causing a critical log to be issued.
  EXPECT_FALSE(
      flutter::testing::fl_has_received_gtk_log_level(G_LOG_LEVEL_CRITICAL));
}

// Disposing a view that holds the text input focus clears the handler's
// widget pointer so it does not dangle.
// https://github.com/flutter/flutter/issues/188657
TEST_F(FlViewLifecycleTest, DisposeClearsTextInputWidget) {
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

TEST_F(FlViewLifecycleTest, DisposePreservesOtherTextInputWidget) {
  FlView* view = fl_view_new(project);
  g_object_ref_sink(view);
  g_autoptr(FlEngine) engine =
      FL_ENGINE(g_object_ref(fl_view_get_engine(view)));
  StartEngine(engine);
  FlTextInputHandler* handler = fl_engine_get_text_input_handler(engine);
  g_autoptr(GtkWidget) other = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
  g_object_ref_sink(other);
  fl_text_input_handler_set_widget(handler, other);

  g_object_unref(view);

  EXPECT_EQ(fl_text_input_handler_get_widget(handler), other);
  fl_text_input_handler_set_widget(handler, nullptr);
}

TEST_F(FlViewLifecycleTest, PresentBeforeRealizeDoesNotWarn) {
  g_autoptr(FlView) view = fl_view_new(project);
  g_object_ref_sink(view);

  flutter::testing::fl_reset_received_gtk_log_levels();
  fl_renderable_present_layers(FL_RENDERABLE(view), nullptr, 0);

  EXPECT_FALSE(flutter::testing::fl_has_received_gtk_log_level(
      static_cast<GLogLevelFlags>(G_LOG_LEVEL_WARNING | G_LOG_LEVEL_CRITICAL)));
}

TEST_F(FlViewLifecycleTest, PresentLayersAfterDisposeDoesNotRequestFrame) {
  g_autoptr(FlView) view = fl_view_new(project);
  g_object_ref_sink(view);
  g_object_run_dispose(G_OBJECT(view));

  flutter::testing::fl_reset_received_gtk_log_levels();
  fl_renderable_present_layers(FL_RENDERABLE(view), nullptr, 0);

  EXPECT_FALSE(view->needs_frame_after_realize);
  EXPECT_FALSE(flutter::testing::fl_has_received_gtk_log_level(
      static_cast<GLogLevelFlags>(G_LOG_LEVEL_WARNING | G_LOG_LEVEL_CRITICAL)));
}

// Check secondary view is registered with engine.
TEST_F(FlViewLifecycleTest, SecondaryView) {
  g_autoptr(FlView) implicit_view = fl_view_new(project);
  g_object_ref_sink(implicit_view);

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

  g_autoptr(FlView) secondary_view = fl_view_new_for_engine(engine);
  g_object_ref_sink(secondary_view);
  EXPECT_EQ(*view_id, fl_view_get_id(secondary_view));
}

// Check secondary view that fails registration.
TEST_F(FlViewLifecycleTest, SecondaryViewError) {
  g_autoptr(FlView) implicit_view = fl_view_new(project);
  g_object_ref_sink(implicit_view);

  FlEngine* engine = fl_view_get_engine(implicit_view);

  auto view_id = std::make_shared<FlutterViewId>(-1);
  fl_engine_get_embedder_api(engine)->AddView = MOCK_ENGINE_PROC(
      AddView, ([view_id](auto engine, const FlutterAddViewInfo* info) {
        *view_id = info->view_id;
        return kInvalidArguments;
      }));

  StartEngine(engine);

  g_autoptr(FlView) secondary_view = fl_view_new_for_engine(engine);
  g_object_ref_sink(secondary_view);
  EXPECT_EQ(*view_id, fl_view_get_id(secondary_view));
}

// Check views are deregistered on destruction.
TEST_F(FlViewLifecycleTest, ViewDestroy) {
  g_autoptr(FlView) implicit_view = fl_view_new(project);
  g_object_ref_sink(implicit_view);

  FlEngine* engine = fl_view_get_engine(implicit_view);

  g_autoptr(GPtrArray) removed_views = g_ptr_array_new();
  fl_engine_get_embedder_api(engine)->RemoveView = MOCK_ENGINE_PROC(
      RemoveView,
      ([removed_views](auto engine, const FlutterRemoveViewInfo* info) {
        g_ptr_array_add(removed_views, GINT_TO_POINTER(info->view_id));
        FlutterRemoveViewResult result = {
            .struct_size = sizeof(FlutterRemoveViewResult),
            .removed = true,
            .user_data = info->user_data};
        info->remove_view_callback(&result);
        return kSuccess;
      }));

  StartEngine(engine);

  g_autoptr(FlView) secondary_view = fl_view_new_for_engine(engine);
  g_object_ref_sink(secondary_view);

  int64_t secondary_view_id = fl_view_get_id(secondary_view);

  g_clear_object(&secondary_view);
  g_clear_object(&implicit_view);

  EXPECT_EQ(removed_views->len, 1u);
  EXPECT_EQ(GPOINTER_TO_INT(g_ptr_array_index(removed_views, 0)),
            secondary_view_id);
}

// Check views deregistered with errors works.
TEST_F(FlViewLifecycleTest, ViewDestroyError) {
  g_autoptr(FlView) implicit_view = fl_view_new(project);
  g_object_ref_sink(implicit_view);

  FlEngine* engine = fl_view_get_engine(implicit_view);

  fl_engine_get_embedder_api(engine)->RemoveView = MOCK_ENGINE_PROC(
      RemoveView, ([](auto engine, const FlutterRemoveViewInfo* info) {
        return kInvalidArguments;
      }));

  StartEngine(engine);

  g_autoptr(FlView) secondary_view = fl_view_new_for_engine(engine);
  g_object_ref_sink(secondary_view);

  g_clear_object(&secondary_view);
  g_clear_object(&implicit_view);
}

// Check can create a view that is sized to the content.
TEST_F(FlViewLifecycleTest, SizedToContent) {
  g_autoptr(FlView) implicit_view = fl_view_new(project);
  g_object_ref_sink(implicit_view);

  FlEngine* engine = fl_view_get_engine(implicit_view);

  fl_engine_get_embedder_api(engine)->RemoveView = MOCK_ENGINE_PROC(
      RemoveView, ([](auto engine, const FlutterRemoveViewInfo* info) {
        return kInvalidArguments;
      }));

  StartEngine(engine);

  g_autoptr(FlView) secondary_view = fl_view_new_sized_to_content(engine);
  g_object_ref_sink(secondary_view);

  g_clear_object(&secondary_view);
  g_clear_object(&implicit_view);
}

}  // namespace
