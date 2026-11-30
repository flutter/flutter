// Copyright 2026 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux/fl_gtk_frame_pacer.h"

#include <thread>
#include <vector>

#include "gtest/gtest.h"

namespace {

// Deliberately has no FlEngine or renderer: this is a GTK lifecycle contract.
class FlGtkFramePacerTest : public ::testing::Test {
 protected:
  void SetUp() override {
#if FLUTTER_LINUX_GTK4
    gtk_init();
    window = gtk_window_new();
    widget = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
    gtk_window_set_child(GTK_WINDOW(window), widget);
    gtk_window_present(GTK_WINDOW(window));
#else
    gtk_init(nullptr, nullptr);
    window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
    widget = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
    gtk_container_add(GTK_CONTAINER(window), widget);
    gtk_widget_show_all(window);
#endif
    ASSERT_TRUE(gtk_widget_get_mapped(widget));
    clock = gtk_widget_get_frame_clock(widget);
    ASSERT_NE(clock, nullptr);
    pacer = fl_gtk_frame_pacer_new();
  }

  void TearDown() override {
    fl_gtk_frame_pacer_stop(pacer);
    g_clear_object(&pacer);
#if FLUTTER_LINUX_GTK4
    gtk_window_destroy(GTK_WINDOW(window));
#else
    gtk_widget_destroy(window);
#endif
  }

  void Request(intptr_t baton, GtkWidget* target) {
    fl_gtk_frame_pacer_request(
        pacer, target, baton,
        [](intptr_t baton, uint64_t start, uint64_t target, gpointer data) {
          auto* self = static_cast<FlGtkFramePacerTest*>(data);
          EXPECT_EQ(g_thread_self(), self->thread);
          EXPECT_GT(start, 0u);
          EXPECT_GT(target, start);
          self->batons.push_back(baton);
          self->starts.push_back(start);
          self->targets.push_back(target);
          if (self->stop_on_delivery) {
            fl_gtk_frame_pacer_stop(self->pacer);
          }
        },
        this,
        [](gpointer data) {
          auto* self = static_cast<FlGtkFramePacerTest*>(data);
          self->releases++;
          if (self->stop_on_release) {
            fl_gtk_frame_pacer_stop(self->pacer);
          }
        });
  }

  void Arm(intptr_t baton = 1, bool mapped = true) {
    auto* context = g_main_context_default();
    ASSERT_TRUE(g_main_context_acquire(context));
    Request(baton, mapped ? widget : nullptr);
    g_main_context_release(context);
  }

  gulong TickHandler() {
    return g_signal_handler_find(clock, G_SIGNAL_MATCH_DATA, 0, 0, nullptr,
                                 nullptr, widget);
  }

  static void RequestDuringPaint(GdkFrameClock*, gpointer data) {
    auto* self = static_cast<FlGtkFramePacerTest*>(data);
    if (self->batons.empty()) {
      self->Arm(1);
      self->Arm(2);
    }
  }

  void Tick() { g_signal_emit_by_name(clock, "update"); }

  void WaitForDelivery() {
    const gint64 deadline = g_get_monotonic_time() + G_USEC_PER_SEC;
    while (batons.empty() && g_get_monotonic_time() < deadline) {
      g_main_context_iteration(nullptr, FALSE);
      g_usleep(1000);
    }
    ASSERT_FALSE(batons.empty());
  }

  FlGtkFramePacer* pacer = nullptr;
  GtkWidget* window = nullptr;
  GtkWidget* widget = nullptr;
  GdkFrameClock* clock = nullptr;
  GThread* thread = g_thread_self();
  std::vector<intptr_t> batons;
  std::vector<uint64_t> starts;
  std::vector<uint64_t> targets;
  int releases = 0;
  bool stop_on_delivery = false;
  bool stop_on_release = false;
};

TEST_F(FlGtkFramePacerTest, DeliveryReleasesRecipientBeforeNextTick) {
  Arm();
  const gulong handler = TickHandler();
  ASSERT_NE(handler, 0u);
  Tick();
  EXPECT_EQ(batons, std::vector<intptr_t>({1}));
  EXPECT_EQ(releases, 1);
  EXPECT_EQ(TickHandler(), handler);
  Tick();
  EXPECT_EQ(releases, 1);
  EXPECT_EQ(TickHandler(), 0u);
}

TEST_F(FlGtkFramePacerTest, StopReleasesCompletedButStalledSubscription) {
  Arm();
  Tick();
  g_signal_handler_block(clock, TickHandler());
  fl_gtk_frame_pacer_stop(pacer);
  EXPECT_EQ(TickHandler(), 0u);
  EXPECT_EQ(batons, std::vector<intptr_t>({1}));
  EXPECT_EQ(releases, 1);
}

TEST_F(FlGtkFramePacerTest, StopDrainsWorkerRequestsBeforeDispatch) {
  std::thread worker([&] {
    Request(1, widget);
    Request(2, nullptr);
  });
  worker.join();
  EXPECT_TRUE(batons.empty());
  fl_gtk_frame_pacer_stop(pacer);
  EXPECT_EQ(batons, std::vector<intptr_t>({1, 2}));
  EXPECT_EQ(releases, 2);
  EXPECT_EQ(TickHandler(), 0u);
  while (g_main_context_iteration(nullptr, FALSE)) {
  }
  EXPECT_EQ(releases, 2);
}

TEST_F(FlGtkFramePacerTest, StopDrainsMappedRequestExactlyOnce) {
  Arm();
  fl_gtk_frame_pacer_stop(pacer);
  fl_gtk_frame_pacer_stop(pacer);
  Tick();
  EXPECT_EQ(batons, std::vector<intptr_t>({1}));
  EXPECT_EQ(releases, 1);
  EXPECT_EQ(TickHandler(), 0u);
}

TEST_F(FlGtkFramePacerTest, IdleStartReturnsToTicksForAnimation) {
  fl_gtk_frame_pacer_enable_idle_start(widget);
  Arm();
  ASSERT_EQ(batons, std::vector<intptr_t>({1}));
  EXPECT_EQ(TickHandler(), 0u);
  Arm(2);
  EXPECT_EQ(batons.size(), 1u);
  Tick();
  EXPECT_EQ(batons, std::vector<intptr_t>({1, 2}));
  Arm(3);
  Tick();
  EXPECT_EQ(batons, std::vector<intptr_t>({1, 2, 3}));
  Tick();
  EXPECT_EQ(TickHandler(), 0u);
  Arm(4);
  EXPECT_EQ(batons.size(), 3u);
  Tick();
  EXPECT_EQ(batons, std::vector<intptr_t>({1, 2, 3, 4}));
}

TEST_F(FlGtkFramePacerTest, FirstClockTickAfterIdleStartIsMonotonic) {
  fl_gtk_frame_pacer_enable_idle_start(widget);
  // During a paint cycle, GDK's frame time is fixed. Deliver an idle start
  // after the cycle begins, then request the tick for that same frame.
  const gulong handler = g_signal_connect(clock, "before-paint",
                                          G_CALLBACK(RequestDuringPaint), this);
  gdk_frame_clock_request_phase(clock, GDK_FRAME_CLOCK_PHASE_UPDATE);
  const gint64 deadline = g_get_monotonic_time() + G_USEC_PER_SEC;
  while (batons.size() < 2 && g_get_monotonic_time() < deadline) {
    g_main_context_iteration(nullptr, FALSE);
  }
  g_signal_handler_disconnect(clock, handler);
  ASSERT_EQ(batons, std::vector<intptr_t>({1, 2}));
  EXPECT_GE(starts[1], starts[0]);
}

TEST_F(FlGtkFramePacerTest, PredictionDefersActualDeliveryUntilDeadline) {
  g_clear_object(&pacer);
  pacer = fl_gtk_frame_pacer_new(true);
  Arm();
  ASSERT_EQ(batons.size(), 1u);
  Arm(2);
  Tick();
  ASSERT_EQ(batons.size(), 1u);
  const gint64 deadline = g_get_monotonic_time() + G_USEC_PER_SEC;
  while (batons.size() < 2 && g_get_monotonic_time() < deadline) {
    g_main_context_iteration(nullptr, FALSE);
  }
  ASSERT_EQ(batons.size(), 2u);
  const uint64_t interval = targets[0] - starts[0];
  EXPECT_GE(starts[1] - starts[0], interval - interval / 32);
  EXPECT_LE(starts[1], static_cast<uint64_t>(g_get_monotonic_time()) * 1000);
  EXPECT_EQ(releases, 2);
}

TEST_F(FlGtkFramePacerTest, LatePredictionSkipsExpiredRefreshes) {
  g_clear_object(&pacer);
  pacer = fl_gtk_frame_pacer_new(true);
  Arm();
  Arm(2);
  ASSERT_EQ(batons.size(), 1u);
  const uint64_t interval = targets[0] - starts[0];
  // Keep the main context from dispatching until the original target expires.
  g_usleep(3 * interval / 1000);
  const uint64_t resumed = static_cast<uint64_t>(g_get_monotonic_time()) * 1000;
  const gint64 deadline = g_get_monotonic_time() + G_USEC_PER_SEC;
  while (batons.size() < 2 && g_get_monotonic_time() < deadline) {
    g_main_context_iteration(nullptr, FALSE);
  }
  ASSERT_EQ(batons, std::vector<intptr_t>({1, 2}));
  EXPECT_GT(targets[1], resumed);
  EXPECT_EQ(releases, 2);
}

TEST_F(FlGtkFramePacerTest, UnmapAndReentrantStopDrainPredictionOnce) {
  g_clear_object(&pacer);
  pacer = fl_gtk_frame_pacer_new(true);
  Arm();
  Arm(2);
  ASSERT_EQ(batons.size(), 1u);
  stop_on_delivery = true;
  gtk_widget_set_visible(window, FALSE);
  fl_gtk_frame_pacer_stop(pacer);
  EXPECT_EQ(batons, std::vector<intptr_t>({1, 2}));
  EXPECT_EQ(releases, 2);
}

TEST_F(FlGtkFramePacerTest, IdleDeliveryCanStopPacerReentrantly) {
  fl_gtk_frame_pacer_enable_idle_start(widget);
  stop_on_delivery = true;
  Arm();
  EXPECT_EQ(batons, std::vector<intptr_t>({1}));
  EXPECT_EQ(releases, 1);
  EXPECT_EQ(TickHandler(), 0u);
}

TEST_F(FlGtkFramePacerTest, StopDrainsFallbackTimer) {
  Arm(1, false);
  EXPECT_TRUE(batons.empty());
  fl_gtk_frame_pacer_stop(pacer);
  EXPECT_EQ(batons, std::vector<intptr_t>({1}));
  EXPECT_EQ(releases, 1);
}

TEST_F(FlGtkFramePacerTest, DeliveryCanStopPacerReentrantly) {
  stop_on_delivery = true;
  Arm();
  Tick();
  EXPECT_EQ(batons, std::vector<intptr_t>({1}));
  EXPECT_EQ(releases, 1);
  EXPECT_EQ(TickHandler(), 0u);
}

TEST_F(FlGtkFramePacerTest, RecipientReleaseCanStopPacerReentrantly) {
  stop_on_release = true;
  Arm();
  Tick();
  EXPECT_EQ(batons, std::vector<intptr_t>({1}));
  EXPECT_EQ(releases, 1);
  EXPECT_EQ(TickHandler(), 0u);
}

TEST_F(FlGtkFramePacerTest, UnmapDrainsBatonWithoutRedelivery) {
  Arm();
  gtk_widget_set_visible(window, FALSE);
  EXPECT_EQ(batons, std::vector<intptr_t>({1}));
  EXPECT_EQ(releases, 1);
  fl_gtk_frame_pacer_stop(pacer);
  EXPECT_EQ(releases, 1);
}

TEST_F(FlGtkFramePacerTest, WorkerOwningMainContextStillMarshals) {
  std::thread worker([&] {
    auto* context = g_main_context_default();
    ASSERT_TRUE(g_main_context_acquire(context));
    Request(1, nullptr);
    g_main_context_release(context);
  });
  worker.join();
  EXPECT_TRUE(batons.empty());
  WaitForDelivery();
  EXPECT_EQ(releases, 1);
}

TEST_F(FlGtkFramePacerTest, StalledClockReturnsPendingBaton) {
  Arm();
  g_signal_handler_block(clock, TickHandler());
  WaitForDelivery();
  EXPECT_EQ(releases, 1);
  EXPECT_EQ(TickHandler(), 0u);
}

TEST_F(FlGtkFramePacerTest, DeliveredRequestDoesNotRetainUnparentedWidget) {
  Arm();
  Tick();
  bool finalized = false;
  g_object_weak_ref(
      G_OBJECT(widget),
      [](gpointer data, GObject*) { *static_cast<bool*>(data) = true; },
      &finalized);
#if FLUTTER_LINUX_GTK4
  gtk_window_set_child(GTK_WINDOW(window), nullptr);
#else
  gtk_container_remove(GTK_CONTAINER(window), widget);
#endif
  EXPECT_TRUE(finalized);
  // The weak-notify storage remains valid even if the regression returns.
  fl_gtk_frame_pacer_stop(pacer);
  EXPECT_TRUE(finalized);
  EXPECT_EQ(releases, 1);
}

TEST_F(FlGtkFramePacerTest, StopDropsAllPacerReferences) {
  bool finalized = false;
  g_object_weak_ref(
      G_OBJECT(pacer),
      [](gpointer data, GObject*) { *static_cast<bool*>(data) = true; },
      &finalized);
  Arm();
  fl_gtk_frame_pacer_stop(pacer);
  g_clear_object(&pacer);
  EXPECT_TRUE(finalized);
  pacer = fl_gtk_frame_pacer_new();
}

}  // namespace
