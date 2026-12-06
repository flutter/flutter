// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/fuchsia/flutter/vsync_waiter.h"

#include <cstdint>
#include <utility>

#include <lib/async/default.h>

#include "flutter/fml/logging.h"
#include "flutter/fml/synchronization/waitable_event.h"
#include "flutter/fml/time/time_delta.h"
#include "flutter/fml/trace_event.h"

#include "flutter/shell/platform/fuchsia/flutter/flutter_runner_product_configuration.h"

namespace flutter_runner {

VsyncWaiter::VsyncWaiter(AwaitVsyncCallback await_vsync_callback,
                         flutter::TaskRunners task_runners)
    : flutter::VsyncWaiter(task_runners),
      await_vsync_callback_(std::move(await_vsync_callback)) {}

VsyncWaiter::~VsyncWaiter() {
  fml::AutoResetWaitableEvent ui_latch;
  fml::TaskRunner::RunNowOrPostTask(task_runners_.GetUITaskRunner(),
                                    [this, &ui_latch]() {
                                      weak_factory_ui_.reset();
                                      ui_latch.Signal();
                                    });
  ui_latch.Wait();
}

void VsyncWaiter::AwaitVSync() {
  FML_DCHECK(task_runners_.GetUITaskRunner()->RunsTasksOnCurrentThread());
  if (!weak_factory_ui_) {
    weak_factory_ui_ = std::make_unique<fml::WeakPtrFactory<VsyncWaiter>>(this);
  }

  // Capture the UI task runner and weak pointer by value so the callback can
  // safely outlive |VsyncWaiter| (for example when FlatlandConnection queues it
  // while throttled and invokes it from the raster thread during teardown).
  await_vsync_callback_(
      [ui_task_runner = task_runners_.GetUITaskRunner(),
       weak_ui = weak_factory_ui_->GetWeakPtr()](fml::TimePoint frame_start,
                                                 fml::TimePoint frame_end) {
        ui_task_runner->PostTaskForTime(
            [frame_start, frame_end, weak_this = weak_ui]() {
              if (weak_this) {
                weak_this->FireCallback(frame_start, frame_end);
              }
            },
            frame_start);
      });
}

}  // namespace flutter_runner
