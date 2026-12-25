// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux/fl_view_renderer_subsurface.h"

#include "gtest/gtest.h"

#include <gdk/gdkwayland.h>

#include <chrono>
#include <condition_variable>
#include <mutex>
#include <thread>

#include "flutter/shell/platform/embedder/test_utils/proc_table_replacement.h"
#include "flutter/shell/platform/linux/fl_engine_private.h"
#include "flutter/shell/platform/linux/fl_framebuffer.h"
#include "flutter/shell/platform/linux/fl_task_runner.h"
#include "flutter/shell/platform/linux/fl_view_renderer.h"
#include "flutter/shell/platform/linux/testing/fl_test_gtk_logs.h"
#include "flutter/shell/platform/linux/testing/linux_test.h"
#include "flutter/shell/platform/linux/testing/mock_epoxy.h"
#include "flutter/shell/platform/linux/testing/mock_gtk.h"
#include "flutter/shell/platform/linux/testing/mock_wayland.h"

// MOCK_ENGINE_PROC is leaky by design
// NOLINTBEGIN(clang-analyzer-core.StackAddressEscape)

class FlViewRendererSubsurfaceTest : public flutter::testing::LinuxTest {
 protected:
  // GTK queries the window state when widgets are realized.
  ::testing::NiceMock<flutter::testing::MockGtk> gtk;
};

TEST_F(FlViewRendererSubsurfaceTest, New) {
  g_autoptr(FlViewRendererSubsurface) renderer =
      fl_view_renderer_subsurface_new(engine, FALSE);
  ASSERT_NE(renderer, nullptr);
  g_object_ref_sink(renderer);
  EXPECT_TRUE(FL_IS_VIEW_RENDERER(renderer));
  EXPECT_TRUE(GTK_IS_WIDGET(renderer));
}

// Frames presented before the widget is realized are dropped rather than
// drawn to a subsurface that doesn't exist yet.
TEST_F(FlViewRendererSubsurfaceTest, PresentBeforeRealize) {
  g_autoptr(FlViewRendererSubsurface) renderer =
      fl_view_renderer_subsurface_new(engine, FALSE);
  ASSERT_NE(renderer, nullptr);
  g_object_ref_sink(renderer);

  FlutterLayer layer = {.type = kFlutterLayerContentTypeBackingStore,
                        .backing_store = nullptr,
                        .offset = {0, 0},
                        .size = {100, 100}};
  const FlutterLayer* layers[1] = {&layer};
  fl_view_renderer_present_layers(FL_VIEW_RENDERER(renderer), layers, 1);

  EXPECT_FALSE(flutter::testing::fl_has_received_gtk_log_level(
      static_cast<GLogLevelFlags>(G_LOG_LEVEL_WARNING | G_LOG_LEVEL_CRITICAL)));
}

// The subsurface renderer can only be used on Wayland. The tests don't run on
// Wayland, so realizing warns and leaves the widget without a subsurface
// rather than failing.
TEST_F(FlViewRendererSubsurfaceTest, RealizeWithoutWayland) {
  FlViewRendererSubsurface* renderer =
      fl_view_renderer_subsurface_new(engine, FALSE);
  ASSERT_NE(renderer, nullptr);
  GtkWidget* window = gtk_offscreen_window_new();
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(renderer));

  // Tests are run on X11.
  ASSERT_FALSE(GDK_IS_WAYLAND_DISPLAY(gtk_widget_get_display(window)));

  flutter::testing::fl_reset_received_gtk_log_levels();
  gtk_widget_show_all(window);
  EXPECT_TRUE(
      flutter::testing::fl_has_received_gtk_log_level(G_LOG_LEVEL_WARNING));

  // Unrealizing a widget that has no subsurface must not fail.
  gtk_widget_destroy(window);
}

TEST_F(FlViewRendererSubsurfaceTest, PresentLayersAfterDestroy) {
  // Create a renderer and destroy it.
  FlViewRendererSubsurface* renderer =
      fl_view_renderer_subsurface_new(engine, FALSE);
  g_object_ref_sink(renderer);
  fl_gtk_widget_destroy(GTK_WIDGET(renderer));

  // Present a frame on a destroyed widget.
  fl_view_renderer_present_layers(FL_VIEW_RENDERER(renderer), nullptr, 0);

  g_object_unref(renderer);
}

// Presenting to a subsurface can block until the GTK thread commits the parent
// surface, as the subsurface is synchronized with it and the driver waits for a
// buffer to be released. The GTK thread must not block on the renderer while
// that happens, e.g. when the window is resized.
TEST_F(FlViewRendererSubsurfaceTest, ResizeWhilePresentIsBlocked) {
  ::testing::NiceMock<flutter::testing::MockEpoxy> epoxy;
  ::testing::NiceMock<flutter::testing::MockWayland> wayland;

  // Pretend the widget is on Wayland, using the mock Wayland display.
  GdkDisplay* display =
      GDK_DISPLAY(g_object_new(gdk_wayland_display_get_type(), nullptr));
  GdkWindow* window =
      GDK_WINDOW(g_object_new(gdk_wayland_window_get_type(), nullptr));
  struct wl_surface* parent_surface =
      flutter::testing::fl_mock_wayland_get_surface();
  ON_CALL(gtk, gtk_widget_get_display(::testing::_))
      .WillByDefault(::testing::Return(display));
  ON_CALL(gtk, gdk_wayland_display_get_wl_display(display))
      .WillByDefault(
          ::testing::Return(flutter::testing::fl_mock_wayland_get_display()));
  ON_CALL(gtk, gtk_widget_get_window(::testing::_))
      .WillByDefault(::testing::Return(window));
  ON_CALL(gtk, gdk_wayland_window_get_wl_surface(window))
      .WillByDefault(::testing::Return(parent_surface));

  // Simulate the driver waiting for the compositor to release a buffer, which
  // happens when the GTK thread next commits the parent surface. Gives up
  // after a timeout so the test fails rather than hangs on a deadlock.
  std::mutex swap_mutex;
  std::condition_variable swap_cond;
  bool in_swap = false;
  bool parent_committed = true;
  bool swap_timed_out = false;
  ON_CALL(epoxy, eglSwapBuffers()).WillByDefault([&]() {
    std::unique_lock<std::mutex> lock(swap_mutex);
    in_swap = true;
    swap_cond.notify_all();
    if (!swap_cond.wait_for(lock, std::chrono::seconds(1),
                            [&]() { return parent_committed; })) {
      swap_timed_out = true;
    }
  });

  FlViewRendererSubsurface* renderer =
      fl_view_renderer_subsurface_new(engine, FALSE);
  constexpr size_t width = 100;
  constexpr size_t height = 100;
  gtk_widget_set_size_request(GTK_WIDGET(renderer), width, height);
  GtkWidget* toplevel = gtk_offscreen_window_new();
  gtk_container_add(GTK_CONTAINER(toplevel), GTK_WIDGET(renderer));
  gtk_widget_show_all(toplevel);

  g_autoptr(FlFramebuffer) framebuffer =
      fl_framebuffer_new(GL_RGB, width, height, FALSE);
  FlutterBackingStore backing_store = {
      .type = kFlutterBackingStoreTypeOpenGL,
      .open_gl = {.framebuffer = {.user_data = framebuffer}}};
  FlutterLayer layer = {.type = kFlutterLayerContentTypeBackingStore,
                        .backing_store = &backing_store,
                        .offset = {0, 0},
                        .size = {width, height}};
  const FlutterLayer* layers[1] = {&layer};

  // Present a first frame, so the view already has a frame of the size it is
  // resized to below.
  fl_view_renderer_present_layers(FL_VIEW_RENDERER(renderer), layers, 1);

  // Present a frame from the raster thread that blocks until the GTK thread
  // commits the parent surface.
  {
    std::lock_guard<std::mutex> lock(swap_mutex);
    in_swap = false;
    parent_committed = false;
  }
  std::thread raster_thread([&]() {
    fl_view_renderer_present_layers(FL_VIEW_RENDERER(renderer), layers, 1);
  });
  {
    std::unique_lock<std::mutex> lock(swap_mutex);
    swap_cond.wait(lock, [&]() { return in_swap; });
  }

  // Resize the view, after which GTK would commit the parent surface.
  GtkAllocation allocation = {.x = 0, .y = 0, .width = width, .height = height};
  g_signal_emit_by_name(renderer, "size-allocate", &allocation);
  {
    std::lock_guard<std::mutex> lock(swap_mutex);
    parent_committed = true;
  }
  swap_cond.notify_all();
  raster_thread.join();

  EXPECT_FALSE(swap_timed_out);

  // Process the notifications of the presented frames.
  while (g_main_context_iteration(nullptr, FALSE)) {
  }

  fl_gtk_widget_destroy(toplevel);
  flutter::testing::fl_mock_wayland_free_surface(parent_surface);
}

TEST_F(FlViewRendererSubsurfaceTest, PresentAfterDestroyReleasesEGL) {
  ::testing::NiceMock<flutter::testing::MockEpoxy> epoxy;
  ::testing::NiceMock<flutter::testing::MockWayland> wayland;

  // Pretend the widget is on Wayland, using the mock Wayland display.
  GdkDisplay* display =
      GDK_DISPLAY(g_object_new(gdk_wayland_display_get_type(), nullptr));
  GdkWindow* window =
      GDK_WINDOW(g_object_new(gdk_wayland_window_get_type(), nullptr));
  struct wl_surface* parent_surface =
      flutter::testing::fl_mock_wayland_get_surface();
  ON_CALL(gtk, gtk_widget_get_display(::testing::_))
      .WillByDefault(::testing::Return(display));
  ON_CALL(gtk, gdk_wayland_display_get_wl_display(display))
      .WillByDefault(
          ::testing::Return(flutter::testing::fl_mock_wayland_get_display()));
  ON_CALL(gtk, gtk_widget_get_window(::testing::_))
      .WillByDefault(::testing::Return(window));
  ON_CALL(gtk, gdk_wayland_window_get_wl_surface(window))
      .WillByDefault(::testing::Return(parent_surface));

  FlViewRendererSubsurface* renderer =
      fl_view_renderer_subsurface_new(engine, FALSE);
  constexpr size_t width = 100;
  constexpr size_t height = 100;
  gtk_widget_set_size_request(GTK_WIDGET(renderer), width, height);
  GtkWidget* toplevel = gtk_offscreen_window_new();
  gtk_container_add(GTK_CONTAINER(toplevel), GTK_WIDGET(renderer));
  gtk_widget_show_all(toplevel);

  g_autoptr(FlFramebuffer) framebuffer =
      fl_framebuffer_new(GL_RGB, width, height, FALSE);
  FlutterBackingStore backing_store = {
      .type = kFlutterBackingStoreTypeOpenGL,
      .open_gl = {.framebuffer = {.user_data = framebuffer}}};
  FlutterLayer layer = {.type = kFlutterLayerContentTypeBackingStore,
                        .backing_store = &backing_store,
                        .offset = {0, 0},
                        .size = {width, height}};
  const FlutterLayer* layers[1] = {&layer};

  // Present a frame, which creates the EGL context for the subsurface.
  fl_view_renderer_present_layers(FL_VIEW_RENDERER(renderer), layers, 1);

  // Destroy the window while the raster thread still holds a reference.
  g_object_ref(renderer);
  fl_gtk_widget_destroy(toplevel);

  // Present a late frame, which releases the EGL context.
  epoxy.egl_current_context = EGL_NO_CONTEXT;
  fl_view_renderer_present_layers(FL_VIEW_RENDERER(renderer), layers, 1);
  EXPECT_NE(epoxy.egl_current_context, EGL_NO_CONTEXT);

  // Process the notifications of the presented frames.
  while (g_main_context_iteration(nullptr, FALSE)) {
  }

  g_object_unref(renderer);
  flutter::testing::fl_mock_wayland_free_surface(parent_surface);
}

class FlViewRendererSubsurfaceScalingTest
    : public FlViewRendererSubsurfaceTest {
 protected:
  FlViewRendererSubsurfaceScalingTest()
      : display{
            GDK_DISPLAY(g_object_new(gdk_wayland_display_get_type(), nullptr))},
        window{
            GDK_WINDOW(g_object_new(gdk_wayland_window_get_type(), nullptr))},
        parent_surface{flutter::testing::fl_mock_wayland_get_surface()},
        renderer{fl_view_renderer_subsurface_new(engine, FALSE)},
        toplevel{gtk_offscreen_window_new()} {
    ON_CALL(gtk, gtk_widget_get_display(::testing::_))
        .WillByDefault(::testing::Return(display));
    ON_CALL(gtk, gdk_wayland_display_get_wl_display(display))
        .WillByDefault(
            ::testing::Return(flutter::testing::fl_mock_wayland_get_display()));
    ON_CALL(gtk, gtk_widget_get_window(::testing::_))
        .WillByDefault(::testing::Return(window));
    ON_CALL(gtk, gdk_wayland_window_get_wl_surface(window))
        .WillByDefault(::testing::Return(parent_surface));

    gtk_container_add(GTK_CONTAINER(toplevel), GTK_WIDGET(renderer));

    StartEngine();

    // Count the number of frames that are scheduled.
    fl_engine_get_embedder_api(engine)->ScheduleFrame =
        MOCK_ENGINE_PROC(ScheduleFrame, ([this](auto engine) {
                           this->scheduled_frames++;
                           return kSuccess;
                         }));
  }

  ~FlViewRendererSubsurfaceScalingTest() {
    while (g_main_context_iteration(nullptr, FALSE)) {
    }

    fl_gtk_widget_destroy(toplevel);
    flutter::testing::fl_mock_wayland_free_surface(parent_surface);
  }

  void present_frame(size_t logical_width,
                     size_t logical_height,
                     size_t scale) {
    g_autoptr(FlFramebuffer) framebuffer =
        fl_framebuffer_new(GL_RGB, logical_width, logical_height, FALSE);
    FlutterBackingStore backing_store = {
        .type = kFlutterBackingStoreTypeOpenGL,
        .open_gl = {.framebuffer = {.user_data = framebuffer}}};
    FlutterLayer layer = {
        .type = kFlutterLayerContentTypeBackingStore,
        .backing_store = &backing_store,
        .offset = {0, 0},
        .size = {static_cast<double>(logical_width * scale),
                 static_cast<double>(logical_height * scale)}};
    const FlutterLayer* layers[1] = {&layer};
    fl_view_renderer_present_layers(FL_VIEW_RENDERER(renderer), layers, 1);
  }

  ::testing::NiceMock<flutter::testing::MockEpoxy> epoxy;
  ::testing::NiceMock<flutter::testing::MockWayland> wayland;

  GdkDisplay* display;
  GdkWindow* window;
  struct wl_surface* parent_surface;
  FlViewRendererSubsurface* renderer;
  GtkWidget* toplevel;

  int scheduled_frames = 0;
};

// Waiting for a frame runs engine tasks, which can destroy the window. GTK
// crashes if that happens while it is allocating widgets, so resizing must not
// wait.
TEST_F(FlViewRendererSubsurfaceScalingTest, SizeAllocateDoesNotRunTasks) {
  gtk_widget_set_size_request(GTK_WIDGET(renderer), 100, 100);
  gtk_widget_show_all(toplevel);
  present_frame(100, 100, 1);

  bool task_run = false;
  fl_engine_get_embedder_api(engine)->RunTask =
      MOCK_ENGINE_PROC(RunTask, ([&task_run](auto engine, const auto* task) {
                         task_run = true;
                         return kSuccess;
                       }));
  fl_task_runner_post_flutter_task(fl_engine_get_task_runner(engine), {}, 0);

  GtkAllocation allocation = {.x = 0, .y = 0, .width = 200, .height = 200};
  g_signal_emit_by_name(renderer, "size-allocate", &allocation);
  EXPECT_FALSE(task_run);

  // Run the task now, as it references this test.
  while (g_main_context_iteration(nullptr, FALSE)) {
  }
  EXPECT_TRUE(task_run);
}

TEST_F(FlViewRendererSubsurfaceScalingTest, ScaleChangeRecreatesEGL) {
  // Set scale of 2x by default.
  constexpr size_t scale_x2 = 2;
  ON_CALL(gtk, gtk_widget_get_scale_factor)
      .WillByDefault(::testing::Return(scale_x2));

  constexpr size_t width = 100;
  constexpr size_t height = 100;
  gtk_widget_set_size_request(GTK_WIDGET(renderer), width, height);

  gtk_widget_show_all(toplevel);

  // Native window sized in device pixels.
  EXPECT_CALL(wayland, EGLWindowCreate(200, 200)).Times(1);
  // Surface notified of scale.
  EXPECT_CALL(wayland, SurfaceSetBufferScale(2)).Times(1);

  present_frame(width, height, scale_x2);

  // Clear expectations to try again with the updated scale.
  ASSERT_TRUE(::testing::Mock::VerifyAndClearExpectations(&wayland));

  constexpr size_t scale_x1 = 1;
  ON_CALL(gtk, gtk_widget_get_scale_factor)
      .WillByDefault(::testing::Return(scale_x1));

  // Notification handler must schedule another frame.
  scheduled_frames = 0;
  g_object_notify(G_OBJECT(renderer), "scale-factor");
  EXPECT_EQ(scheduled_frames, 1);

  // Native window sized in device pixels.
  EXPECT_CALL(wayland, EGLWindowCreate(100, 100)).Times(1);
  // Surface notified of scale.
  EXPECT_CALL(wayland, SurfaceSetBufferScale(1)).Times(1);

  present_frame(width, height, scale_x1);
}

TEST_F(FlViewRendererSubsurfaceScalingTest,
       ScaleChangeBeforeFirstFrameUsesLatestScale) {
  // Set scale of 2x by default.
  constexpr size_t scale_x2 = 2;
  ON_CALL(gtk, gtk_widget_get_scale_factor)
      .WillByDefault(::testing::Return(scale_x2));

  constexpr size_t width = 100;
  constexpr size_t height = 100;
  gtk_widget_set_size_request(GTK_WIDGET(renderer), width, height);

  gtk_widget_show_all(toplevel);

  // Change the scale before first render.
  constexpr size_t scale_x1 = 1;
  ON_CALL(gtk, gtk_widget_get_scale_factor)
      .WillByDefault(::testing::Return(scale_x1));
  g_object_notify(G_OBJECT(renderer), "scale-factor");

  // Native window sized in device pixels.
  EXPECT_CALL(wayland, EGLWindowCreate(100, 100)).Times(1);
  // Surface notified of scale.
  EXPECT_CALL(wayland, SurfaceSetBufferScale(1)).Times(1);

  present_frame(width, height, scale_x1);
}

TEST_F(FlViewRendererSubsurfaceScalingTest, ScaleChangeDuplicateIsIgnored) {
  // Set scale of 2x by default.
  constexpr size_t scale_x2 = 2;
  ON_CALL(gtk, gtk_widget_get_scale_factor)
      .WillByDefault(::testing::Return(scale_x2));

  constexpr size_t width = 100;
  constexpr size_t height = 100;
  gtk_widget_set_size_request(GTK_WIDGET(renderer), width, height);

  gtk_widget_show_all(toplevel);

  // Native window sized in device pixels.
  EXPECT_CALL(wayland, EGLWindowCreate(200, 200)).Times(1);
  // Surface notified of scale.
  EXPECT_CALL(wayland, SurfaceSetBufferScale(2));

  present_frame(width, height, scale_x2);

  // Clear expectations to try again with the updated scale.
  ASSERT_TRUE(::testing::Mock::VerifyAndClearExpectations(&wayland));

  // Re-emit scale notification, even though scale is the same
  scheduled_frames = 0;
  g_object_notify(G_OBJECT(renderer), "scale-factor");
  EXPECT_EQ(scheduled_frames, 0);

  // Native window sized in device pixels.
  EXPECT_CALL(wayland, EGLWindowCreate(::testing::_, ::testing::_)).Times(0);
  // Surface notified of scale.
  EXPECT_CALL(wayland, SurfaceSetBufferScale(::testing::_)).Times(0);

  present_frame(width, height, scale_x2);
}

TEST_F(FlViewRendererSubsurfaceTest, ParentShowHideUpdatesParentSurface) {
  ::testing::NiceMock<flutter::testing::MockEpoxy> epoxy;
  ::testing::NiceMock<flutter::testing::MockWayland> wayland;

  // Pretend the widget is on Wayland, using the mock Wayland display.
  GdkDisplay* display =
      GDK_DISPLAY(g_object_new(gdk_wayland_display_get_type(), nullptr));
  GdkWindow* window =
      GDK_WINDOW(g_object_new(gdk_wayland_window_get_type(), nullptr));
  struct wl_surface* initial_parent_surface =
      flutter::testing::fl_mock_wayland_get_surface();
  struct wl_surface* replacement_parent_surface =
      flutter::testing::fl_mock_wayland_get_surface();
  GtkWidget* toplevel = gtk_offscreen_window_new();
  ON_CALL(gtk, gtk_widget_get_display(::testing::_))
      .WillByDefault(::testing::Return(display));
  ON_CALL(gtk, gdk_wayland_display_get_wl_display(display))
      .WillByDefault(
          ::testing::Return(flutter::testing::fl_mock_wayland_get_display()));
  ON_CALL(gtk, gtk_widget_get_toplevel(::testing::_))
      .WillByDefault(::testing::Return(toplevel));
  ON_CALL(gtk, gtk_widget_get_window(::testing::_))
      .WillByDefault(::testing::Return(window));
  ON_CALL(gtk, gdk_wayland_window_get_wl_surface(window))
      .WillByDefault(::testing::Return(initial_parent_surface));

  FlViewRendererSubsurface* renderer =
      fl_view_renderer_subsurface_new(engine, FALSE);
  constexpr size_t width = 100;
  constexpr size_t height = 100;
  gtk_widget_set_size_request(GTK_WIDGET(renderer), width, height);
  gtk_container_add(GTK_CONTAINER(toplevel), GTK_WIDGET(renderer));
  gtk_widget_show_all(toplevel);

  g_autoptr(FlFramebuffer) framebuffer =
      fl_framebuffer_new(GL_RGB, width, height, FALSE);
  FlutterBackingStore backing_store = {
      .type = kFlutterBackingStoreTypeOpenGL,
      .open_gl = {.framebuffer = {.user_data = framebuffer}}};
  FlutterLayer layer = {.type = kFlutterLayerContentTypeBackingStore,
                        .backing_store = &backing_store,
                        .offset = {0, 0},
                        .size = {width, height}};
  const FlutterLayer* layers[1] = {&layer};

  // The initial surface accepts a frame.
  EXPECT_CALL(epoxy, eglSwapBuffers()).Times(1);
  fl_view_renderer_present_layers(FL_VIEW_RENDERER(renderer), layers, 1);
  EXPECT_TRUE(::testing::Mock::VerifyAndClearExpectations(&epoxy));

  // Simulate hiding and showing the toplevel. GTK destroys the old wl_surface,
  // and the replacement does not exist yet when the child is mapped.
  ON_CALL(gtk, gdk_wayland_window_get_wl_surface(window))
      .WillByDefault(::testing::Return(nullptr));
  gtk_widget_unmap(GTK_WIDGET(renderer));
  gtk_widget_map(GTK_WIDGET(renderer));

  // Old surface has been cleared, so frames will not be presented.
  EXPECT_CALL(epoxy, eglSwapBuffers()).Times(0);
  fl_view_renderer_present_layers(FL_VIEW_RENDERER(renderer), layers, 1);
  EXPECT_TRUE(::testing::Mock::VerifyAndClearExpectations(&epoxy));

  // GTK has created and mapped a new toplevel surface.
  ON_CALL(gtk, gdk_wayland_window_get_wl_surface(window))
      .WillByDefault(::testing::Return(replacement_parent_surface));
  GdkEvent* map_event = gdk_event_new(GDK_MAP);
  gboolean handled = FALSE;
  g_signal_emit_by_name(toplevel, "map-event", map_event, &handled);
  gdk_event_free(map_event);
  EXPECT_FALSE(handled);

  // Subsurface was recreated, so the presentation must take place.
  EXPECT_CALL(epoxy, eglSwapBuffers()).Times(1);
  fl_view_renderer_present_layers(FL_VIEW_RENDERER(renderer), layers, 1);
  EXPECT_TRUE(::testing::Mock::VerifyAndClearExpectations(&epoxy));

  // Process the notifications of the presented frames.
  while (g_main_context_iteration(nullptr, FALSE)) {
  }

  fl_gtk_widget_destroy(toplevel);
  flutter::testing::fl_mock_wayland_free_surface(initial_parent_surface);
  flutter::testing::fl_mock_wayland_free_surface(replacement_parent_surface);
}

TEST_F(FlViewRendererSubsurfaceTest,
       HierarchyChangeImmediatelyUpdatesParentSurface) {
  ::testing::NiceMock<flutter::testing::MockEpoxy> epoxy;
  ::testing::NiceMock<flutter::testing::MockWayland> wayland;

  // Pretend the widget is on Wayland, using the mock Wayland display.
  GdkDisplay* display =
      GDK_DISPLAY(g_object_new(gdk_wayland_display_get_type(), nullptr));
  GdkWindow* window =
      GDK_WINDOW(g_object_new(gdk_wayland_window_get_type(), nullptr));
  struct wl_surface* initial_parent_surface =
      flutter::testing::fl_mock_wayland_get_surface();
  struct wl_surface* replacement_parent_surface =
      flutter::testing::fl_mock_wayland_get_surface();
  GtkWidget* initial_toplevel = gtk_offscreen_window_new();
  GtkWidget* replacement_toplevel = gtk_offscreen_window_new();
  ON_CALL(gtk, gtk_widget_get_display(::testing::_))
      .WillByDefault(::testing::Return(display));
  ON_CALL(gtk, gdk_wayland_display_get_wl_display(display))
      .WillByDefault(
          ::testing::Return(flutter::testing::fl_mock_wayland_get_display()));
  ON_CALL(gtk, gtk_widget_get_window(::testing::_))
      .WillByDefault(::testing::Return(window));

  GtkWidget* current_toplevel = initial_toplevel;
  struct wl_surface* current_parent_surface = initial_parent_surface;

  ON_CALL(gtk, gtk_widget_get_toplevel(::testing::_))
      .WillByDefault([&](GtkWidget*) { return current_toplevel; });
  ON_CALL(gtk, gdk_wayland_window_get_wl_surface(window))
      .WillByDefault([&](GdkWindow*) { return current_parent_surface; });

  FlViewRendererSubsurface* renderer =
      fl_view_renderer_subsurface_new(engine, FALSE);
  constexpr size_t width = 100;
  constexpr size_t height = 100;
  gtk_container_add(GTK_CONTAINER(initial_toplevel), GTK_WIDGET(renderer));
  gtk_widget_show_all(initial_toplevel);

  g_autoptr(FlFramebuffer) framebuffer =
      fl_framebuffer_new(GL_RGB, width, height, FALSE);
  FlutterBackingStore backing_store = {
      .type = kFlutterBackingStoreTypeOpenGL,
      .open_gl = {.framebuffer = {.user_data = framebuffer}}};
  FlutterLayer layer = {.type = kFlutterLayerContentTypeBackingStore,
                        .backing_store = &backing_store,
                        .offset = {0, 0},
                        .size = {width, height}};
  const FlutterLayer* layers[1] = {&layer};

  // The initial surface accepts a frame.
  fl_view_renderer_present_layers(FL_VIEW_RENDERER(renderer), layers, 1);

  current_toplevel = replacement_toplevel;
  current_parent_surface = replacement_parent_surface;
  g_signal_emit_by_name(renderer, "hierarchy-changed", initial_toplevel);

  // Presenting after the hierarchy change must replace the EGL window bound to
  // the previous subsurface.
  EXPECT_CALL(wayland, EGLWindowDestroy()).Times(1);
  EXPECT_CALL(wayland, EGLWindowCreate(width, height)).Times(1);
  fl_view_renderer_present_layers(FL_VIEW_RENDERER(renderer), layers, 1);
  EXPECT_TRUE(::testing::Mock::VerifyAndClearExpectations(&wayland));

  // Restore the synthetic hierarchy before GTK performs real cleanup.
  current_toplevel = initial_toplevel;
  current_parent_surface = initial_parent_surface;
  g_signal_emit_by_name(renderer, "hierarchy-changed", replacement_toplevel);

  // Process the notifications of the presented frames.
  while (g_main_context_iteration(nullptr, FALSE)) {
  }

  fl_gtk_widget_destroy(initial_toplevel);
  fl_gtk_widget_destroy(replacement_toplevel);
  flutter::testing::fl_mock_wayland_free_surface(initial_parent_surface);
  flutter::testing::fl_mock_wayland_free_surface(replacement_parent_surface);
}

// NOLINTEND(clang-analyzer-core.StackAddressEscape)
