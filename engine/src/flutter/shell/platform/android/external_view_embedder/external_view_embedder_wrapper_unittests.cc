// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#define FML_USED_ON_EMBEDDER

#include "flutter/shell/platform/android/external_view_embedder/external_view_embedder_wrapper.h"

#include <atomic>
#include <memory>
#include <thread>
#include <vector>

#include "flutter/fml/message_loop.h"
#include "flutter/impeller/renderer/backend/vulkan/test/mock_vulkan.h"
#include "flutter/shell/platform/android/jni/jni_mock.h"
#include "gtest/gtest.h"

namespace flutter {
namespace testing {
namespace {

class CountingAndroidContext final : public AndroidContext {
 public:
  explicit CountingAndroidContext(
      AndroidRenderingAPI rendering_api,
      const std::shared_ptr<impeller::Context>& impeller_context = nullptr)
      : AndroidContext(rendering_api) {
    if (impeller_context) {
      SetImpellerContext(impeller_context);
    }
  }

  AndroidRenderingAPI RenderingApi() const override {
    rendering_api_calls_.fetch_add(1, std::memory_order_relaxed);
    return AndroidContext::RenderingApi();
  }

  int rendering_api_calls() const {
    return rendering_api_calls_.load(std::memory_order_relaxed);
  }

 private:
  mutable std::atomic<int> rendering_api_calls_{0};
};

TaskRunners CurrentThreadTaskRunners() {
  fml::MessageLoop::EnsureInitializedForCurrentThread();
  fml::RefPtr<fml::TaskRunner> runner =
      fml::MessageLoop::GetCurrent().GetTaskRunner();
  return TaskRunners("test", runner, runner, runner, runner);
}

std::unique_ptr<AndroidExternalViewEmbedderWrapper> MakeWrapper(
    bool meets_hcpp_criteria,
    const AndroidContext& android_context,
    const TaskRunners& task_runners) {
  return std::make_unique<AndroidExternalViewEmbedderWrapper>(
      meets_hcpp_criteria, android_context, std::make_shared<JNIMock>(),
      /*surface_factory=*/nullptr, task_runners);
}

}  // namespace

TEST(AndroidExternalViewEmbedderWrapper,
     SelectsClassicEmbedderWhenCriteriaNotMet) {
  CountingAndroidContext android_context(AndroidRenderingAPI::kImpellerVulkan);
  TaskRunners task_runners = CurrentThreadTaskRunners();
  auto wrapper = MakeWrapper(/*meets_hcpp_criteria=*/false, android_context,
                             task_runners);

  EXPECT_EQ(android_context.rendering_api_calls(), 0);
  EXPECT_TRUE(wrapper->SupportsDynamicThreadMerging());
}

TEST(AndroidExternalViewEmbedderWrapper,
     SelectsClassicEmbedderWhenRenderingApiIsNotVulkan) {
  CountingAndroidContext android_context(
      AndroidRenderingAPI::kImpellerOpenGLES);
  TaskRunners task_runners = CurrentThreadTaskRunners();
  auto wrapper =
      MakeWrapper(/*meets_hcpp_criteria=*/true, android_context, task_runners);

  EXPECT_EQ(android_context.rendering_api_calls(), 0);
  EXPECT_TRUE(wrapper->SupportsDynamicThreadMerging());
  EXPECT_EQ(android_context.rendering_api_calls(), 1);
}

TEST(AndroidExternalViewEmbedderWrapper,
     FallsBackToClassicEmbedderWhenImpellerContextIsNull) {
  CountingAndroidContext android_context(AndroidRenderingAPI::kImpellerVulkan,
                                         /*impeller_context=*/nullptr);
  TaskRunners task_runners = CurrentThreadTaskRunners();
  auto wrapper =
      MakeWrapper(/*meets_hcpp_criteria=*/true, android_context, task_runners);

  EXPECT_TRUE(wrapper->SupportsDynamicThreadMerging());
  EXPECT_EQ(wrapper->GetRootCanvas(), nullptr);
}

TEST(AndroidExternalViewEmbedderWrapper,
     FallsBackToClassicEmbedderWhenSurfaceControlSwapchainDisabled) {
  std::shared_ptr<impeller::ContextVK> vk_context =
      impeller::testing::MockVulkanContextBuilder()
          .SetSettingsCallback([](impeller::ContextVK::Settings& settings) {
            settings.enable_surface_control = false;
          })
          .Build();
  ASSERT_NE(vk_context, nullptr);
  ASSERT_FALSE(vk_context->GetShouldEnableSurfaceControlSwapchain());

  CountingAndroidContext android_context(AndroidRenderingAPI::kImpellerVulkan,
                                         vk_context);
  TaskRunners task_runners = CurrentThreadTaskRunners();
  auto wrapper =
      MakeWrapper(/*meets_hcpp_criteria=*/true, android_context, task_runners);

  EXPECT_TRUE(wrapper->SupportsDynamicThreadMerging());
  EXPECT_EQ(android_context.rendering_api_calls(), 1);
}

TEST(AndroidExternalViewEmbedderWrapper,
     LazilyInitializesOnceAcrossRepeatedAndConcurrentCalls) {
  CountingAndroidContext android_context(
      AndroidRenderingAPI::kImpellerOpenGLES);
  TaskRunners task_runners = CurrentThreadTaskRunners();
  auto wrapper =
      MakeWrapper(/*meets_hcpp_criteria=*/true, android_context, task_runners);

  EXPECT_EQ(android_context.rendering_api_calls(), 0);

  // Query from multiple threads concurrently to verify single initialization.
  constexpr int kWorkerThreadCount = 4;
  std::vector<std::thread> workers;
  workers.reserve(kWorkerThreadCount);
  for (int i = 0; i < kWorkerThreadCount; ++i) {
    workers.emplace_back(
        [&wrapper]() { EXPECT_TRUE(wrapper->SupportsDynamicThreadMerging()); });
  }
  for (std::thread& worker : workers) {
    worker.join();
  }

  EXPECT_EQ(android_context.rendering_api_calls(), 1);
  wrapper->CancelFrame();
  wrapper->Teardown();
  EXPECT_EQ(android_context.rendering_api_calls(), 1);
}

}  // namespace testing
}  // namespace flutter
