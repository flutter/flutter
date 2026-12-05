// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <gtest/gtest.h>

#include <memory>
#include <string>
#include <utility>

#include "flutter/fml/make_copyable.h"
#include "flutter/fml/message_loop.h"
#include "flutter/fml/synchronization/waitable_event.h"
#include "flutter/fml/task_runner.h"
#include "flutter/fml/time/time_delta.h"
#include "flutter/fml/time/time_point.h"
#include "flutter/shell/common/thread_host.h"
#include "flutter/shell/platform/fuchsia/flutter/vsync_waiter.h"

namespace flutter_runner {

TEST(VSyncWaiterFuchsia, FrameScheduledForStartTime) {
  using flutter::ThreadHost;
  std::string prefix = "vsync_waiter_test";

  fml::MessageLoop::EnsureInitializedForCurrentThread();
  auto platform_task_runner = fml::MessageLoop::GetCurrent().GetTaskRunner();

  ThreadHost thread_host =
      ThreadHost(prefix, flutter::ThreadHost::Type::kRaster |
                             flutter::ThreadHost::Type::kUi |
                             flutter::ThreadHost::Type::kIo);
  const flutter::TaskRunners task_runners(
      prefix,                                      // Dart thread labels
      platform_task_runner,                        // platform
      thread_host.raster_thread->GetTaskRunner(),  // raster
      thread_host.ui_thread->GetTaskRunner(),      // ui
      thread_host.io_thread->GetTaskRunner()       // io
  );

  // await vsync will invoke the callback right away, but vsync waiter will post
  // the task for frame_start time.
  VsyncWaiter vsync_waiter(
      [](FireCallbackCallback callback) {
        const auto now = fml::TimePoint::Now();
        const auto frame_start = now + fml::TimeDelta::FromMilliseconds(20);
        const auto frame_end = now + fml::TimeDelta::FromMilliseconds(36);
        callback(frame_start, frame_end);
      },
      task_runners);

  fml::AutoResetWaitableEvent latch;
  task_runners.GetUITaskRunner()->PostTask([&]() {
    vsync_waiter.AsyncWaitForVsync(
        [&](std::unique_ptr<flutter::FrameTimingsRecorder> recorder) {
          const auto now = fml::TimePoint::Now();
          EXPECT_GT(now, recorder->GetVsyncStartTime());
          latch.Signal();
        });
  });

  latch.Wait();
}

TEST(VSyncWaiterFuchsia, CallbackOutlivesVsyncWaiter) {
  using flutter::ThreadHost;
  std::string prefix = "vsync_waiter_outlive_test";

  fml::MessageLoop::EnsureInitializedForCurrentThread();
  auto platform_task_runner = fml::MessageLoop::GetCurrent().GetTaskRunner();

  ThreadHost thread_host =
      ThreadHost(prefix, flutter::ThreadHost::Type::kRaster |
                             flutter::ThreadHost::Type::kUi |
                             flutter::ThreadHost::Type::kIo);
  const flutter::TaskRunners task_runners(
      prefix,                                      // Dart thread labels
      platform_task_runner,                        // platform
      thread_host.raster_thread->GetTaskRunner(),  // raster
      thread_host.ui_thread->GetTaskRunner(),      // ui
      thread_host.io_thread->GetTaskRunner()       // io
  );

  FireCallbackCallback pending_callback;
  auto vsync_waiter = std::make_unique<VsyncWaiter>(
      [&pending_callback](FireCallbackCallback callback) {
        pending_callback = std::move(callback);
      },
      task_runners);

  bool frame_callback_invoked = false;
  fml::AutoResetWaitableEvent destroyed_latch;
  task_runners.GetUITaskRunner()->PostTask([&]() {
    vsync_waiter->AsyncWaitForVsync(
        [&](std::unique_ptr<flutter::FrameTimingsRecorder> recorder) {
          frame_callback_invoked = true;
        });
    EXPECT_TRUE(pending_callback);

    // Destroy VsyncWaiter on the UI thread while the throttled callback is
    // still held (mirroring Shell::~Shell running before FlatlandConnection
    // teardown).
    vsync_waiter.reset();
    destroyed_latch.Signal();
  });
  destroyed_latch.Wait();
  ASSERT_TRUE(pending_callback);

  // Invoke the saved callback from the raster thread after VsyncWaiter has
  // been destroyed, simulating FlatlandConnection::OnNextFrameBegin.
  fml::AutoResetWaitableEvent raster_latch;
  task_runners.GetRasterTaskRunner()->PostTask([&]() {
    const auto now = fml::TimePoint::Now();
    pending_callback(now, now + fml::TimeDelta::FromMilliseconds(16));
    pending_callback = nullptr;
    raster_latch.Signal();
  });
  raster_latch.Wait();

  // Drain the UI task runner so the posted no-op callback executes and releases
  // its WeakPtr before the test tears down.
  fml::AutoResetWaitableEvent ui_flush_latch;
  task_runners.GetUITaskRunner()->PostTask(
      [&ui_flush_latch]() { ui_flush_latch.Signal(); });
  ui_flush_latch.Wait();

  EXPECT_FALSE(frame_callback_invoked);
}

}  // namespace flutter_runner
