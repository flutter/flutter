// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "gtest/gtest.h"

#include <vector>

#include "flutter/fml/closure.h"
#include "flutter/shell/platform/linux/fl_renderable.h"
#include "flutter/shell/platform/linux/fl_view_private.h"
#include "flutter/shell/platform/linux/testing/linux_test.h"

namespace {

class FlViewIntegrationTest : public flutter::testing::LinuxTest {};

TEST_F(FlViewIntegrationTest, FirstFrameSignal) {
  // Use the software compositor so a real GTK window can exercise the
  // presentation lifecycle on displays without a GPU.
  g_autofree gchar* previous = g_strdup(g_getenv("FLUTTER_LINUX_RENDERER"));
  g_setenv("FLUTTER_LINUX_RENDERER", "software", TRUE);
  g_autoptr(FlView) view = fl_view_new(project);
  g_object_ref_sink(view);
  if (previous != nullptr) {
    g_setenv("FLUTTER_LINUX_RENDERER", previous, TRUE);
  } else {
    g_unsetenv("FLUTTER_LINUX_RENDERER");
  }

  int signals = 0;
  g_signal_connect(view, "first-frame",
                   G_CALLBACK(+[](FlView*, int* count) { (*count)++; }),
                   &signals);
  g_autoptr(GMainLoop) loop = g_main_loop_new(nullptr, FALSE);
  auto run_redraws = [&]() {
    // Presentation queues a redraw at idle priority. Give it a GTK loop
    // turn before checking the signal count.
    g_idle_add(
        +[](gpointer data) -> gboolean {
          g_main_loop_quit(static_cast<GMainLoop*>(data));
          return G_SOURCE_REMOVE;
        },
        loop);
    g_main_loop_run(loop);
  };
  fl_renderable_present_layers(FL_RENDERABLE(view), nullptr, 0);
  run_redraws();
  EXPECT_EQ(signals, 0);

#if FLUTTER_LINUX_GTK4
  g_autoptr(GtkWindow) window = GTK_WINDOW(gtk_window_new());
  g_object_ref_sink(window);
  fml::ScopedCleanupClosure close_window([&] { gtk_window_destroy(window); });
  gtk_window_set_child(window, GTK_WIDGET(view));
#else
  g_autoptr(GtkWindow) window = GTK_WINDOW(gtk_window_new(GTK_WINDOW_TOPLEVEL));
  g_object_ref_sink(window);
  fml::ScopedCleanupClosure close_window(
      [&] { gtk_widget_destroy(GTK_WIDGET(window)); });
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));
  gtk_widget_show(GTK_WIDGET(view));
#endif
  gtk_window_set_default_size(window, 64, 48);
  gtk_window_present(window);
  ASSERT_TRUE(gtk_widget_get_realized(view->render_area));
  EXPECT_EQ(signals, 0);

  // Allocate synchronously so the fixture does not depend on when X11
  // delivers the window's initial configure event.
#if FLUTTER_LINUX_GTK4
  gtk_widget_allocate(view->render_area, 64, 48, -1, nullptr);
#else
  GtkAllocation allocation = {0, 0, 64, 48};
  gtk_widget_size_allocate(view->render_area, &allocation);
#endif
  const int scale = gtk_widget_get_scale_factor(view->render_area);
  const size_t width =
      gtk_widget_get_allocated_width(view->render_area) * scale;
  const size_t height =
      gtk_widget_get_allocated_height(view->render_area) * scale;
  ASSERT_GT(width, 0u);
  ASSERT_GT(height, 0u);
  std::vector<uint32_t> pixels(width * height, 0xff4080c0);
  const FlutterBackingStore store = {
      .struct_size = sizeof(FlutterBackingStore),
      .type = kFlutterBackingStoreTypeSoftware,
      .software = {.allocation = pixels.data(),
                   .row_bytes = width * sizeof(uint32_t),
                   .height = height}};
  const FlutterLayer layer = {
      .struct_size = sizeof(FlutterLayer),
      .type = kFlutterLayerContentTypeBackingStore,
      .backing_store = &store,
      .size = {static_cast<double>(width), static_cast<double>(height)}};
  const FlutterLayer* layers[] = {&layer};
  for (int frame = 0; frame < 2; frame++) {
    fl_renderable_present_layers(FL_RENDERABLE(view), layers,
                                 G_N_ELEMENTS(layers));
    run_redraws();
    EXPECT_EQ(signals, 1) << "after frame " << frame + 1;
  }
}

}  // namespace
