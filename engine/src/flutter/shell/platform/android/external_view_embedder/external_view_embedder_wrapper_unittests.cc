// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#define FML_USED_ON_EMBEDDER

#include "flutter/shell/platform/android/external_view_embedder/external_view_embedder_wrapper.h"

#include <memory>

#include "flutter/fml/message_loop.h"
#include "flutter/shell/platform/android/jni/jni_mock.h"
#include "gtest/gtest.h"

namespace flutter {
namespace testing {
namespace {

TaskRunners CurrentThreadTaskRunners() {
  fml::MessageLoop::EnsureInitializedForCurrentThread();
  fml::RefPtr<fml::TaskRunner> runner =
      fml::MessageLoop::GetCurrent().GetTaskRunner();
  return TaskRunners("test", runner, runner, runner, runner);
}

std::unique_ptr<AndroidExternalViewEmbedderWrapper> MakeWrapper(
    const AndroidContext& android_context,
    const TaskRunners& task_runners,
    bool hybrid_composition_thread_merging) {
  return std::make_unique<AndroidExternalViewEmbedderWrapper>(
      /*meets_hcpp_criteria=*/false, hybrid_composition_thread_merging,
      android_context, std::make_shared<JNIMock>(),
      /*surface_factory=*/nullptr, task_runners,
      std::make_shared<HybridCompositionState>(),
      std::make_shared<DeferredRootSurfaceSlot>(),
      /*schedule_frame_callback=*/nullptr);
}

}  // namespace

TEST(AndroidExternalViewEmbedderWrapper,
     HybridCompositionDoesNotMergeThreadsByDefault) {
  AndroidContext android_context(AndroidRenderingAPI::kSoftware);
  TaskRunners task_runners = CurrentThreadTaskRunners();
  auto wrapper = MakeWrapper(android_context, task_runners,
                             /*hybrid_composition_thread_merging=*/false);

  EXPECT_FALSE(wrapper->SupportsDynamicThreadMerging());
}

TEST(AndroidExternalViewEmbedderWrapper,
     ThreadMergingSwitchSelectsTheMergingEmbedder) {
  AndroidContext android_context(AndroidRenderingAPI::kSoftware);
  TaskRunners task_runners = CurrentThreadTaskRunners();
  auto wrapper = MakeWrapper(android_context, task_runners,
                             /*hybrid_composition_thread_merging=*/true);

  EXPECT_TRUE(wrapper->SupportsDynamicThreadMerging());
}

}  // namespace testing
}  // namespace flutter
