// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// Included first as it collides with the X11 headers.
#include "flutter/shell/platform/linux/testing/linux_test.h"
#include "gtest/gtest.h"

#include <dlfcn.h>

#include "flutter/shell/platform/embedder/test_utils/proc_table_replacement.h"
#include "flutter/shell/platform/linux/fl_engine_private.h"
#include "flutter/shell/platform/linux/fl_task_runner.h"
#include "flutter/shell/platform/linux/fl_view_renderer.h"
#include "flutter/shell/platform/linux/fl_view_renderer_opengl.h"
#include "flutter/shell/platform/linux/testing/mock_epoxy.h"
#include "flutter/shell/platform/linux/testing/mock_gtk.h"

// MOCK_ENGINE_PROC is leaky by design
// NOLINTBEGIN(clang-analyzer-core.StackAddressEscape)

class FlViewRendererOpenGLTest : public flutter::testing::LinuxTest {
 protected:
  // GTK queries the window state when widgets are realized.
  ::testing::NiceMock<flutter::testing::MockGtk> gtk;
};

TEST_F(FlViewRendererOpenGLTest, New) {
  g_autoptr(FlViewRendererOpenGL) renderer =
      fl_view_renderer_opengl_new(engine, FALSE);
  ASSERT_NE(renderer, nullptr);
  g_object_ref_sink(renderer);
  EXPECT_TRUE(FL_IS_VIEW_RENDERER(renderer));
  EXPECT_TRUE(GTK_IS_WIDGET(renderer));
}

TEST_F(FlViewRendererOpenGLTest, PresentLayersAfterDestroy) {
  // Create a renderer and destroy it.
  FlViewRendererOpenGL* renderer = fl_view_renderer_opengl_new(engine, FALSE);
  g_object_ref_sink(renderer);
  fl_gtk_widget_destroy(GTK_WIDGET(renderer));

  // Present a frame on a destroyed widget.
  fl_view_renderer_present_layers(FL_VIEW_RENDERER(renderer), nullptr, 0);

  g_object_unref(renderer);
}

// Creates a GdkGLContext that can be returned from the mocked
// gdk_window_create_gl_context(). GdkGLContext is abstract, so use a minimal
// subclass.
static GdkGLContext* create_gl_context() {
  static GType type = 0;
  if (type == 0) {
    GTypeQuery query;
    g_type_query(gdk_gl_context_get_type(), &query);
    type = g_type_register_static_simple(
        gdk_gl_context_get_type(), "FlTestGLContext", query.class_size, nullptr,
        query.instance_size, nullptr, static_cast<GTypeFlags>(0));
  }
  return GDK_GL_CONTEXT(g_object_new(type, nullptr));
}

static GdkWindow* real_gtk_widget_get_window(GtkWidget* widget) {
  auto get_window = reinterpret_cast<GdkWindow* (*)(GtkWidget*)>(
      dlsym(RTLD_NEXT, "gtk_widget_get_window"));
  return get_window(widget);
}

TEST_F(FlViewRendererOpenGLTest, DestroyWhileWaitingForFrame) {
  ::testing::NiceMock<flutter::testing::MockEpoxy> epoxy;
  ON_CALL(gtk, gdk_window_create_gl_context(::testing::_, ::testing::_))
      .WillByDefault([](GdkWindow* window, GError** error) {
        return create_gl_context();
      });
  ON_CALL(gtk, gtk_widget_get_window(::testing::_))
      .WillByDefault(real_gtk_widget_get_window);
  StartEngine();

  FlViewRendererOpenGL* renderer = fl_view_renderer_opengl_new(engine, FALSE);
  GtkWidget* toplevel = gtk_offscreen_window_new();
  gtk_container_add(GTK_CONTAINER(toplevel), GTK_WIDGET(renderer));
  gtk_widget_show_all(toplevel);
  g_object_ref(renderer);

  // The renderer must not use its window once it has been destroyed.
  auto get_size = [](GdkWindow* window) {
    EXPECT_FALSE(gdk_window_is_destroyed(window));
    return 100;
  };
  ON_CALL(gtk, gdk_window_get_width(::testing::_)).WillByDefault(get_size);
  ON_CALL(gtk, gdk_window_get_height(::testing::_)).WillByDefault(get_size);

  // No frame is presented, so drawing waits and runs this task, which destroys
  // the widget.
  fl_engine_get_embedder_api(engine)->RunTask =
      MOCK_ENGINE_PROC(RunTask, ([toplevel](auto engine, const auto* task) {
                         fl_gtk_widget_destroy(toplevel);
                         return kSuccess;
                       }));
  fl_task_runner_post_flutter_task(fl_engine_get_task_runner(engine), {}, 0);

  cairo_surface_t* surface =
      cairo_image_surface_create(CAIRO_FORMAT_ARGB32, 100, 100);
  cairo_t* cr = cairo_create(surface);
  GTK_WIDGET_GET_CLASS(renderer)->draw(GTK_WIDGET(renderer), cr);
  cairo_destroy(cr);
  cairo_surface_destroy(surface);

  g_object_unref(renderer);
}

TEST_F(FlViewRendererOpenGLTest, PresentLayersAfterDestroyRealized) {
  ::testing::NiceMock<flutter::testing::MockEpoxy> epoxy;
  ON_CALL(gtk, gdk_window_create_gl_context(::testing::_, ::testing::_))
      .WillByDefault([](GdkWindow* window, GError** error) {
        return create_gl_context();
      });

  FlViewRendererOpenGL* renderer = fl_view_renderer_opengl_new(engine, FALSE);
  GtkWidget* toplevel = gtk_offscreen_window_new();
  gtk_container_add(GTK_CONTAINER(toplevel), GTK_WIDGET(renderer));
  gtk_widget_show_all(toplevel);

  // The raster thread keeps a reference while presenting, so the renderer can
  // be presented to after it is destroyed.
  g_object_ref(renderer);
  fl_gtk_widget_destroy(toplevel);
  fl_view_renderer_present_layers(FL_VIEW_RENDERER(renderer), nullptr, 0);

  g_object_unref(renderer);
}

// NOLINTEND(clang-analyzer-core.StackAddressEscape)
