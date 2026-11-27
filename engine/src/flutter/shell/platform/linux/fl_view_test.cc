// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux/public/flutter_linux/fl_view.h"

#include <vector>

#include <gdk/gdkwayland.h>

#include "flutter/shell/platform/embedder/test_utils/proc_table_replacement.h"
#include "flutter/shell/platform/linux/fl_engine_private.h"
#include "flutter/shell/platform/linux/fl_opengl_manager.h"
#include "flutter/shell/platform/linux/fl_renderable.h"
#include "flutter/shell/platform/linux/fl_view_private.h"
#include "flutter/shell/platform/linux/testing/fl_test.h"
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

TEST_F(FlViewTest, RenderAreaIsAddedToEventBox) {
  FlView* view = fl_view_new(project);

  EXPECT_EQ(gtk_widget_get_parent(view->render_area), view->event_box);
}

TEST_F(FlViewTest, StylusEventsPreserveAxesAndEraserKind) {
  ::testing::NiceMock<flutter::testing::MockGtk> mock_gtk;
  for (GdkInputSource source : {GDK_SOURCE_PEN, GDK_SOURCE_ERASER}) {
    g_autoptr(FlView) view = fl_view_new(project);
    g_object_ref_sink(view);
    FlEngine* engine = fl_view_get_engine(view);
    StartEngine(engine);

    std::vector<FlutterPointerEvent> events;
    fl_engine_get_embedder_api(engine)->SendPointerEvent = MOCK_ENGINE_PROC(
        SendPointerEvent,
        ([&events](auto engine, const FlutterPointerEvent* pointers,
                   size_t count) {
          events.insert(events.end(), pointers, pointers + count);
          return kSuccess;
        }));

    g_autoptr(GdkDevice) device = GDK_DEVICE(g_object_new(
        gdk_wayland_device_get_type(), "input-source", source, nullptr));
    EXPECT_CALL(mock_gtk, gdk_event_get_axis(::testing::_, GDK_AXIS_PRESSURE,
                                             ::testing::_))
        .Times(5)
        .WillRepeatedly(::testing::DoAll(::testing::SetArgPointee<2>(0.75),
                                         ::testing::Return(TRUE)));
    EXPECT_CALL(mock_gtk, gdk_event_get_axis(::testing::_, GDK_AXIS_ROTATION,
                                             ::testing::_))
        .Times(5)
        .WillRepeatedly(::testing::DoAll(::testing::SetArgPointee<2>(0.25),
                                         ::testing::Return(TRUE)));

    const GdkEventType types[] = {GDK_ENTER_NOTIFY, GDK_BUTTON_PRESS,
                                  GDK_MOTION_NOTIFY, GDK_BUTTON_RELEASE,
                                  GDK_LEAVE_NOTIFY};
    const char* signals[] = {"enter-notify-event", "button-press-event",
                             "motion-notify-event", "button-release-event",
                             "leave-notify-event"};
    for (size_t i = 0; i < 5; i++) {
      GdkEvent* event = gdk_event_new(types[i]);
      gdk_event_set_device(event, device);
      gdk_event_set_source_device(event, device);
      if (types[i] == GDK_BUTTON_PRESS || types[i] == GDK_BUTTON_RELEASE) {
        event->button.button = GDK_BUTTON_PRIMARY;
      }
      gboolean handled = FALSE;
      const size_t previous_count = events.size();
      g_signal_emit_by_name(view->event_box, signals[i], event, &handled);
      gdk_event_free(event);

      ASSERT_GT(events.size(), previous_count);
      const FlutterPointerEvent& pointer = events.back();
      EXPECT_EQ(pointer.device_kind,
                source == GDK_SOURCE_ERASER
                    ? kFlutterPointerDeviceKindInvertedStylus
                    : kFlutterPointerDeviceKindStylus);
      EXPECT_DOUBLE_EQ(pointer.pressure, 0.75);
      // The engine converts GDK rotation in degrees to Flutter radians.
      EXPECT_DOUBLE_EQ(pointer.rotation, 0.25 * G_PI / 180.0);
    }
    ::testing::Mock::VerifyAndClearExpectations(&mock_gtk);
  }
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
  EXPECT_TRUE(fl_opengl_manager_make_platform_current(opengl_manager));
  EXPECT_TRUE(fl_opengl_manager_clear_current(opengl_manager));

  fl_gtk_widget_destroy(GTK_WIDGET(view1));
  g_object_unref(view1);
}
