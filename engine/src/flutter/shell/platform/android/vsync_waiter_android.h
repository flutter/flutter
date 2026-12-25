// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_ANDROID_VSYNC_WAITER_ANDROID_H_
#define FLUTTER_SHELL_PLATFORM_ANDROID_VSYNC_WAITER_ANDROID_H_

#include <jni.h>

#include <atomic>
#include <cstdint>
#include <memory>

#include "flutter/fml/macros.h"
#include "flutter/shell/common/vsync_waiter.h"

namespace flutter {

class AndroidChoreographer;
class AndroidPerformanceHintManager;

class VsyncWaiterAndroid final : public VsyncWaiter {
 public:
  static bool Register(JNIEnv* env);

  // Visible for testing. Invokes OnUpdateRefreshRate() with `refresh_rate`.
  static void UpdateRefreshRateForTesting(float refresh_rate);

  // Visible for testing. Resets cached display refresh-rate state to its
  // initial uninitialized state.
  static void ResetRefreshRateForTesting();

  explicit VsyncWaiterAndroid(const flutter::TaskRunners& task_runners,
                              std::weak_ptr<AndroidPerformanceHintManager>
                                  ui_performance_hint_manager = {},
                              std::weak_ptr<AndroidPerformanceHintManager>
                                  raster_performance_hint_manager = {});

  ~VsyncWaiterAndroid() override;

  // Visible for testing. Invokes the ADPF target-duration notification
  // performed in AwaitVSync() without touching Choreographer or JNI.
  void NotifyPerformanceHintManagersForTesting() {
    NotifyPerformanceHintManagers();
  }

 private:
  // |VsyncWaiter|
  void AwaitVSync() override;

  void NotifyPerformanceHintManagers();

  static void OnVsyncFromNDK(int64_t frame_nanos, void* data);

  static void OnVsyncFromJava(JNIEnv* env,
                              jclass jcaller,
                              jlong frameDelayNanos,
                              jlong refreshPeriodNanos,
                              jlong java_baton);

  static void ConsumePendingCallback(std::weak_ptr<VsyncWaiter>* weak_this,
                                     fml::TimePoint frame_start_time,
                                     fml::TimePoint frame_target_time);

  static void OnUpdateRefreshRate(JNIEnv* env,
                                  jclass jcaller,
                                  jfloat refresh_rate);

  std::weak_ptr<AndroidPerformanceHintManager> ui_performance_hint_manager_;
  std::weak_ptr<AndroidPerformanceHintManager> raster_performance_hint_manager_;
  std::atomic<uint64_t> last_notified_generation_{0};

  FML_DISALLOW_COPY_AND_ASSIGN(VsyncWaiterAndroid);
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_ANDROID_VSYNC_WAITER_ANDROID_H_
